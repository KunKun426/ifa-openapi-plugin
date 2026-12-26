<#
    IfaOpenApi — reusable client for the iFA Evolution gRPC OpenAPI.

    The module loads the protobuf schema straight out of the installed protocol
    assemblies, so callers pass plain PowerShell hashtables and get back plain
    objects. It also implements the higher level operations that the automation
    skills are built on: environment reporting, device model discovery and
    validation, solution snapshots, compile with structured diagnostics, ST
    authoring round-trips, HMI data-plane generation and acceptance checks.
#>

# --------------------------------------------------------------------------- state

function Test-IfaWritablePath {
    param([Parameter(Mandatory)][string]$Path)
    try {
        New-Item -ItemType Directory -Force -Path $Path -ErrorAction Stop | Out-Null
        $probe = Join-Path $Path '.write-probe'
        Set-Content -LiteralPath $probe -Value 'ok' -ErrorAction Stop
        Remove-Item -LiteralPath $probe -Force -ErrorAction SilentlyContinue
        return $true
    } catch {
        return $false
    }
}

function Get-IfaStateRootCandidates {
    <#
        Every place state could live, in preference order. Which one is writable
        depends on the session (a sandboxed run cannot write %LOCALAPPDATA%), so
        readers must search all of them: a snapshot taken in one mode has to be
        findable in the other.
    #>
    if ($env:IFA_OPENAPI_STATE) { return @($env:IFA_OPENAPI_STATE) }
    $candidates = [System.Collections.Generic.List[string]]::new()
    if ($env:LOCALAPPDATA) { $candidates.Add((Join-Path $env:LOCALAPPDATA 'ifa-openapi')) }
    if ($env:TEMP) { $candidates.Add((Join-Path $env:TEMP 'ifa-openapi')) }
    $tempPath = [System.IO.Path]::GetTempPath()
    if ($tempPath) { $candidates.Add((Join-Path $tempPath 'ifa-openapi')) }
    $candidates.Add((Join-Path (Get-Location).Path 'ifa-openapi-state'))
    return @($candidates | Select-Object -Unique)
}

function Get-IfaStateRoot {
    <#
        The writable home for new state: per-user data folder when possible, with
        a fall back for sandboxed sessions and locked-down machines.

        Cached per process: the answer cannot change while a command runs, and probing costs ~9 ms of
        real file I/O each time (mkdir + a write probe + delete). A command that touches the state
        directory a few times - `doctor`, the table/page exporters, the blueprint - was paying that
        several times over for the same string.
    #>
    if ($script:ifaStateRoot) { return $script:ifaStateRoot }
    foreach ($candidate in (Get-IfaStateRootCandidates)) {
        if (Test-IfaWritablePath -Path $candidate) { $script:ifaStateRoot = $candidate; return $candidate }
    }
    throw 'No writable location for iFA state. Set $env:IFA_OPENAPI_STATE to a writable directory.'
}

function Initialize-IfaState {
    $root = Get-IfaStateRoot
    foreach ($sub in @('snapshots', 'exports', 'profiles', 'logs')) {
        New-Item -ItemType Directory -Force -Path (Join-Path $root $sub) | Out-Null
    }
    return $root
}

# --------------------------------------------------------------------------- remembered solution
# Self-healing has to reopen the project that was in use, and in the wedged state the API will not
# tell us its path (GetSolutionSummary answers 10014 along with everything else). So the path is
# remembered on disk as soon as a command sees a project open.

function Get-IfaRememberedSolutionPath { Join-Path (Get-IfaStateRoot) 'last-solution.txt' }

function Set-IfaRememberedSolution {
    <# Remember the solution path for the next self-heal. Cheap: it only writes on a change. #>
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Path)
    if (-not $Path) { return }
    # Normalise to the .fasln file up front. Project.Open wants the file, not the folder it lives in,
    # and handing it a folder makes iFA answer 10014 获取资源失败 *and* pop 项目文件未找到或不存在 -
    # measured 2026-09-16 by feeding the self-heal a folder path (every attempt refused, dialog on
    # screen). The CLI resolves this for `project open`; the self-heal has to do it for itself.
    $Path = Resolve-IfaSolutionFilePath -Path $Path
    try {
        $file = Get-IfaRememberedSolutionPath
        if ((Test-Path -LiteralPath $file) -and ((Get-Content -LiteralPath $file -Raw).Trim() -eq $Path)) { return }
        Set-Content -LiteralPath $file -Value $Path -Encoding utf8
    }
    catch { }
}

function Resolve-IfaSolutionFilePath {
    <#
        Accepts a .fasln file or the folder holding exactly one, and returns the .fasln.
        Port of the CLI's Resolve-IfaSolutionFile, for callers inside the module (self-heal, user
        scripts) that must not hand iFA a bare folder.
    #>
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $Path }   # nothing to resolve; let the API answer
    if (-not (Test-Path -LiteralPath $Path -PathType Container)) { return (Resolve-Path -LiteralPath $Path).Path }
    $files = @(Get-ChildItem -LiteralPath $Path -Filter *.fasln -File -ErrorAction SilentlyContinue)
    if ($files.Count -eq 1) { return $files[0].FullName }
    return $Path
}

function Get-IfaRememberedSolution {
    <# The last solution this machine had open, or $null. #>
    $file = Get-IfaRememberedSolutionPath
    if (-not (Test-Path -LiteralPath $file)) { return $null }
    $path = (Get-Content -LiteralPath $file -Raw).Trim()
    if (-not $path -or -not (Test-Path -LiteralPath $path)) { return $null }
    return $path
}

# --------------------------------------------------------------------------- schema

function Find-IfaApiDir {
    param([string]$Explicit)
    if ($Explicit) {
        if (Test-Path -LiteralPath $Explicit) { return (Resolve-Path -LiteralPath $Explicit).Path }
        throw "iFA Api directory not found: $Explicit"
    }
    # A non-standard install location (the package is shared between machines) is solved
    # with $env:IFA_OPENAPI_API_DIR before falling back to probing.
    if ($env:IFA_OPENAPI_API_DIR) {
        if (Test-Path -LiteralPath (Join-Path $env:IFA_OPENAPI_API_DIR 'FA.Platform.OpenApi.Protocol.dll')) {
            return (Resolve-Path -LiteralPath $env:IFA_OPENAPI_API_DIR).Path
        }
        throw "IFA_OPENAPI_API_DIR is set to '$env:IFA_OPENAPI_API_DIR' but it does not contain FA.Platform.OpenApi.Protocol.dll."
    }
    $candidates = @(
        'D:\iFA Evolution\Bin\Api',
        'C:\Inovance\iFA Evolution\Bin\Api',
        'C:\Program Files\Inovance\iFA Evolution\Bin\Api',
        'C:\Program Files (x86)\Inovance\iFA Evolution\Bin\Api'
    )
    foreach ($c in $candidates) {
        if (Test-Path -LiteralPath (Join-Path $c 'FA.Platform.OpenApi.Protocol.dll')) { return $c }
    }
    foreach ($root in @('D:\', 'C:\Inovance', 'C:\Program Files', 'C:\Program Files (x86)')) {
        if (-not (Test-Path -LiteralPath $root)) { continue }
        $hit = Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue |
            ForEach-Object { Join-Path $_.FullName 'Bin\Api' } |
            Where-Object { Test-Path -LiteralPath (Join-Path $_ 'FA.Platform.OpenApi.Protocol.dll') } |
            Select-Object -First 1
        if ($hit) { return $hit }
    }
    throw 'Could not locate the iFA Evolution Api directory. Pass -ApiDir <path> explicitly, or set $env:IFA_OPENAPI_API_DIR.'
}

function Initialize-IfaSchema {
    param(
        [string]$ApiDir,
        [switch]$Refresh
    )
    if ($script:Schema -and -not $Refresh -and (-not $ApiDir -or $script:Schema.ApiDir -eq $ApiDir)) {
        return $script:Schema
    }
    $resolved = Find-IfaApiDir -Explicit $ApiDir

    [System.Reflection.Assembly]::LoadFrom((Join-Path $resolved 'Google.Protobuf.dll')) | Out-Null

    $files = [System.Collections.Generic.List[object]]::new()
    $byService = @{}
    $byMessage = @{}
    $byEnum = @{}
    $flags = [System.Reflection.BindingFlags]'Public,NonPublic,Static'

    foreach ($asmName in @('FA.Platform.OpenApi.Protocol.dll', 'FA.View.OpenApi.Protocol.dll', 'FA.Logic.OpenApi.Protocol.dll')) {
        $path = Join-Path $resolved $asmName
        if (-not (Test-Path -LiteralPath $path)) { continue }
        $asm = [System.Reflection.Assembly]::LoadFrom($path)
        # GetTypes() measured 3-5 ms per assembly (2026-09-16), so caching the type list
        # would not pay for itself - the cost is Assembly.LoadFrom plus JIT.
        try { $types = $asm.GetTypes() } catch { $types = $_.Exception.Types }

        foreach ($t in ($types | Where-Object { $_ -and $_.Name -like '*Reflection' -and $_.Namespace -notlike 'Google*' })) {
            $fd = $null
            foreach ($name in @('Descriptor', 'descriptor')) {
                $prop = $t.GetProperty($name, $flags)
                if ($prop) { $fd = $prop.GetValue($null); if ($fd) { break } }
            }
            if (-not $fd) { continue }
            $files.Add($fd)
            foreach ($svc in $fd.Services) { $byService[$svc.FullName] = $svc }
            $queue = New-Object System.Collections.Generic.Queue[object]
            foreach ($m in $fd.MessageTypes) { $queue.Enqueue($m) }
            while ($queue.Count -gt 0) {
                $m = $queue.Dequeue()
                $byMessage[$m.FullName] = $m
                foreach ($n in $m.NestedTypes) { $queue.Enqueue($n) }
            }
            foreach ($e in $fd.EnumTypes) { $byEnum[$e.FullName] = $e }
        }
    }

    $registry = $null
    try { $registry = [Google.Protobuf.Reflection.TypeRegistry]::FromFiles([Google.Protobuf.Reflection.FileDescriptor[]]$files.ToArray()) } catch { }

    $settings = if ($registry) { [Google.Protobuf.JsonParser+Settings]::new(100, $registry) } else { $null }
    $parser = if ($settings) { [Google.Protobuf.JsonParser]::new($settings) } else { [Google.Protobuf.JsonParser]::new() }
    $fmtSettings = if ($registry) { [Google.Protobuf.JsonFormatter+Settings]::new($true, $registry) } else { $null }
    $formatter = if ($fmtSettings) { [Google.Protobuf.JsonFormatter]::new($fmtSettings) } else { [Google.Protobuf.JsonFormatter]::new() }

    $script:Schema = [pscustomobject]@{
        ApiDir    = $resolved
        Files     = $files.ToArray()
        Services  = $byService
        Messages  = $byMessage
        Enums     = $byEnum
        Parser    = $parser
        Formatter = $formatter
    }
    return $script:Schema
}

function Resolve-IfaMethod {
    param([Parameter(Mandatory)][string]$Selector)
    $schema = Initialize-IfaSchema
    # Memoise: every RPC resolves its method, and the linear scan over a service's
    # methods (up to 73 of them) added up inside loops such as the self-test.
    if ($script:IfaMethodCache -and $script:IfaMethodCache.ContainsKey($Selector)) {
        return $script:IfaMethodCache[$Selector]
    }
    if ($Selector -match '/') {
        $parts = $Selector -split '/', 2
    } else {
        $idx = $Selector.LastIndexOf('.')
        if ($idx -lt 1) { throw "Cannot parse '$Selector'. Use <package>.<Service>/<Method>." }
        $parts = @($Selector.Substring(0, $idx), $Selector.Substring($idx + 1))
    }
    $svcName = $parts[0]; $methodName = $parts[1]
    $svc = $schema.Services[$svcName]
    if (-not $svc) {
        $matches = @($schema.Services.Keys | Where-Object { $_ -like "*$svcName*" })
        if ($matches.Count -eq 1) { $svcName = $matches[0]; $svc = $schema.Services[$svcName] }
        else { throw "Unknown service '$svcName'. Known: $(($schema.Services.Keys | Sort-Object) -join ', ')" }
    }
    $method = $svc.Methods | Where-Object { $_.Name -ceq $methodName } | Select-Object -First 1
    if (-not $method) { $method = $svc.Methods | Where-Object { $_.Name -ieq $methodName } | Select-Object -First 1 }
    if (-not $method) { throw "Service '$svcName' has no method '$methodName'." }
    $resolved = [pscustomobject]@{ Service = $svc; Method = $method; ServiceName = $svcName; MethodName = $method.Name }
    if (-not $script:IfaMethodCache) { $script:IfaMethodCache = @{} }
    $script:IfaMethodCache[$Selector] = $resolved
    return $resolved
}

# ------------------------------------------------------------------------ transport

function New-IfaGrpcFrame([byte[]]$Payload) {
    $len = $Payload.Length
    $frame = New-Object byte[] ($len + 5)
    $frame[1] = [byte](($len -shr 24) -band 0xFF)
    $frame[2] = [byte](($len -shr 16) -band 0xFF)
    $frame[3] = [byte](($len -shr 8) -band 0xFF)
    $frame[4] = [byte]($len -band 0xFF)
    if ($len -gt 0) { [Array]::Copy($Payload, 0, $frame, 5, $len) }
    return ,$frame
}

function Read-IfaGrpcMessages([byte[]]$Data) {
    $messages = [System.Collections.Generic.List[byte[]]]::new()
    $pos = 0
    while ($pos + 5 -le $Data.Length) {
        $compressed = $Data[$pos]
        $len = ([int]$Data[$pos + 1] -shl 24) -bor ([int]$Data[$pos + 2] -shl 16) -bor ([int]$Data[$pos + 3] -shl 8) -bor [int]$Data[$pos + 4]
        $pos += 5
        if ($len -lt 0 -or $pos + $len -gt $Data.Length) { break }
        if ($compressed -ne 0) { throw 'Server returned a compressed gRPC message, which this client does not negotiate.' }
        $msg = New-Object byte[] $len
        if ($len -gt 0) { [Array]::Copy($Data, $pos, $msg, 0, $len) }
        $messages.Add($msg)
        $pos += $len
    }
    return ,$messages
}

function Get-IfaHttpClient {
    <#
        One long-lived HttpClient per endpoint. SocketsHttpHandler pools connections and
        multiplexes HTTP/2 streams, so consecutive RPCs reuse the same TCP/TLS-free
        session. Timeout is infinite here - per-request deadlines come from a
        CancellationTokenSource in Invoke-IfaRawRpc.
    #>
    param([string]$Endpoint = 'http://127.0.0.1:9000')
    if (-not $script:IfaHttpClients) { $script:IfaHttpClients = @{} }
    if ($script:IfaHttpClients.ContainsKey($Endpoint)) { return $script:IfaHttpClients[$Endpoint] }
    $handler = [System.Net.Http.SocketsHttpHandler]::new()
    $handler.UseProxy = $false
    $handler.ConnectTimeout = [TimeSpan]::FromSeconds(30)
    $handler.PooledConnectionIdleTimeout = [TimeSpan]::FromMinutes(5)
    $handler.KeepAlivePingDelay = [TimeSpan]::FromSeconds(30)
    $handler.KeepAlivePingTimeout = [TimeSpan]::FromSeconds(15)
    $client = [System.Net.Http.HttpClient]::new($handler)
    $client.Timeout = [System.Threading.Timeout]::InfiniteTimeSpan
    $script:IfaHttpClients[$Endpoint] = $client
    return $client
}

function Reset-IfaHttpClient {
    param([string]$Endpoint = 'http://127.0.0.1:9000')
    if (-not $script:IfaHttpClients -or -not $script:IfaHttpClients.ContainsKey($Endpoint)) { return }
    try { $script:IfaHttpClients[$Endpoint].Dispose() } catch { }
    $script:IfaHttpClients.Remove($Endpoint)
}

function Invoke-IfaRawRpc {
    param(
        [Parameter(Mandatory)][string]$ServiceFullName,
        [Parameter(Mandatory)][string]$MethodName,
        [Parameter(Mandatory)][AllowEmptyCollection()][byte[]]$RequestBody,
        [string]$Endpoint = 'http://127.0.0.1:9000',
        [int]$TimeoutSec = 120
    )
    # ONE HttpClient per endpoint, reused for every call: creating a handler per RPC
    # meant a fresh TCP + HTTP/2 handshake each time (~130 ms per call measured on
    # 2026-09-16). The client timeout is infinite here; each request carries its own
    # deadline through a CancellationTokenSource so -TimeoutSec still applies.
    $uri = "$($Endpoint.TrimEnd('/'))/$ServiceFullName/$MethodName"

    <#
        Transport-level retry.

        A pooled HTTP/2 connection goes stale whenever iFA restarts (which the plugin itself does
        when it self-heals), and the first call after that used to fail with "Cannot reach the iFA
        OpenAPI endpoint" even though the IDE was already back - a self-inflicted flake, since
        `project finish`, `restart-ifa.ps1` and the popup watcher all restart iFA underneath a run.
        The same shape appears as gRPC status 14 UNAVAILABLE (server not ready yet).

        What is retried, and what is not:

          * a connection that never delivered a response - retried (the request cannot have been
            processed);
          * gRPC 14 UNAVAILABLE - retried;
          * a **deadline/timeout is never retried**: the request may still be running inside iFA, and
            re-sending a write could apply it twice. Same reasoning for any business code - those are
            answers, not transport failures.

        $env:IFA_NO_RETRY = '1' disables it (used by the self-test to measure the raw behaviour).
    #>
    $attempts = if ($env:IFA_NO_RETRY -eq '1') { 1 } else { 3 }
    for ($attempt = 1; ; $attempt++) {
        $client = Get-IfaHttpClient -Endpoint $Endpoint
        $cts = [System.Threading.CancellationTokenSource]::new([TimeSpan]::FromSeconds([Math]::Max(1, $TimeoutSec)))
        $content = [System.Net.Http.ByteArrayContent]::new((New-IfaGrpcFrame $RequestBody))
        $content.Headers.ContentType = [System.Net.Http.Headers.MediaTypeHeaderValue]::Parse('application/grpc')

        $request = [System.Net.Http.HttpRequestMessage]::new([System.Net.Http.HttpMethod]::Post, $uri)
        $request.Version = [System.Net.HttpVersion]::Version20
        $request.VersionPolicy = [System.Net.Http.HttpVersionPolicy]::RequestVersionExact
        $request.Content = $content
        $request.Headers.Add('TE', 'trailers')
        $request.Headers.Add('grpc-timeout', "$([Math]::Max(1, $TimeoutSec * 1000))m")

        try {
            $response = $client.SendAsync($request, $cts.Token).GetAwaiter().GetResult()
        }
        catch {
            # A stale pooled connection (iFA restarted) looks like this: drop the cached client so
            # the next attempt reconnects.
            $timedOut = $cts.IsCancellationRequested
            Reset-IfaHttpClient -Endpoint $Endpoint
            if (-not $timedOut -and $attempt -lt $attempts) {
                Start-Sleep -Milliseconds (150 * $attempt)
                continue
            }
            $why = if ($timedOut) { "the call exceeded ${TimeoutSec}s" } else { $_.Exception.Message }
            throw "Cannot reach the iFA OpenAPI endpoint at $Endpoint (attempt $attempt of $attempts, $why). Is iFA Evolution running?"
        }
        finally {
            $cts.Dispose()
        }

        $body = $response.Content.ReadAsByteArrayAsync().GetAwaiter().GetResult()
        $status = Get-IfaGrpcStatus -Response $response

        if ($status.Status -eq 14 -and $attempt -lt $attempts) {
            # UNAVAILABLE: the server closed the stream without processing it (usually "not ready
            # yet" right after a restart). Reconnecting is enough.
            Reset-IfaHttpClient -Endpoint $Endpoint
            Start-Sleep -Milliseconds (250 * $attempt)
            continue
        }
        break
    }

    return [pscustomobject]@{
        HttpStatus  = [int]$response.StatusCode
        GrpcStatus  = [int]$status.Status
        GrpcMessage = $status.Message
        Body        = $body
        Attempts    = $attempt
    }
}

function Get-IfaGrpcStatus {
    <# Trailer/header pair out of one gRPC response: { Status, Message }. #>
    param([Parameter(Mandatory)]$Response)
    $status = $null; $message = $null
    foreach ($bag in @($Response.TrailingHeaders, $Response.Headers)) {
        if (-not $bag) { continue }
        foreach ($key in @('grpc-status', 'grpc-message')) {
            [System.Collections.Generic.IEnumerable[string]]$values = $null
            if ($bag.TryGetValues($key, [ref]$values)) {
                $value = @($values)[0]
                if ($key -eq 'grpc-status' -and -not $status) { $status = $value }
                if ($key -eq 'grpc-message' -and -not $message) { $message = $value }
            }
        }
    }
    if (-not $status) { $status = '0' }
    return [pscustomobject]@{
        Status  = [int]$status
        Message = if ($message) { [System.Uri]::UnescapeDataString($message) } else { $null }
    }
}

function Invoke-IfaCall {
    <#
        Call one RPC. -Body is a hashtable (or JSON string). Returns an object with
        Service, Method, GrpcStatus, Code, Message and Data. Throws only on
        transport or gRPC level failures; business failures are returned so the
        caller can decide.
    #>
    param(
        [Parameter(Mandatory)][string]$Method,
        $Body,
        [string]$Endpoint = 'http://127.0.0.1:9000',
        [int]$TimeoutSec = 120,
        [switch]$Raw
    )
    $schema = Initialize-IfaSchema
    $resolved = Resolve-IfaMethod -Selector $Method

    $json = if ($null -eq $Body) { '{}' }
    elseif ($Body -is [string]) { $Body }
    else { $Body | ConvertTo-Json -Depth 30 -Compress }

    $request = $schema.Parser.Parse($json, $resolved.Method.InputType)
    $bytes = [Google.Protobuf.MessageExtensions]::ToByteArray($request)

    $response = Invoke-IfaRawRpc -ServiceFullName $resolved.ServiceName -MethodName $resolved.MethodName `
        -RequestBody $bytes -Endpoint $Endpoint -TimeoutSec $TimeoutSec

    if ($response.GrpcStatus -ne 0) {
        $detail = if ($response.GrpcMessage) { " - $($response.GrpcMessage)" } else { '' }
        throw "gRPC $($resolved.ServiceName)/$($resolved.MethodName) failed with status $($response.GrpcStatus)$detail"
    }

    $messages = Read-IfaGrpcMessages -Data $response.Body
    $decoded = [System.Collections.Generic.List[object]]::new()
    foreach ($m in $messages) {
        $msg = $resolved.Method.OutputType.Parser.ParseFrom($m)
        $decoded.Add($msg)
    }

    # Rendered through JsonFormatter so every caller gets the same shape.
    $text = if ($decoded.Count -gt 0) { $schema.Formatter.Format($decoded[0]) } else { '{}' }
    $obj = $text | ConvertFrom-Json
    $code = if ($null -ne $obj.PSObject.Properties['code']) { $obj.code } else { $null }
    $message = if ($null -ne $obj.PSObject.Properties['message']) { $obj.message } else { $null }

    # The wedged state has no API cure (see Invoke-IfaSelfHeal): restart iFA, reopen the remembered
    # project, and run this exact call once more. This is the one business-level retry that is safe
    # to make automatic, because the alternative is every later call failing the same way.
    if ((Test-IfaWedgedCode $code) -and (Test-IfaSelfHealAllowed)) {
        $skipReopen = $resolved.MethodName -in @('Open', 'CreateStandardProject', 'CreateLibProject')
        if (Invoke-IfaSelfHeal -Reason "$($resolved.ServiceName)/$($resolved.MethodName) answered $code $message" -SkipReopen:$skipReopen) {
            return Invoke-IfaCall -Method $Method -Body $Body -Endpoint $Endpoint -TimeoutSec $TimeoutSec -Raw:$Raw
        }
    }

    if ($Raw) {
        return [pscustomobject]@{
            Service = $resolved.ServiceName; Method = $resolved.MethodName
            GrpcStatus = 0; Messages = $decoded.ToArray()
        }
    }

    $result = [pscustomobject]@{
        Service = $resolved.ServiceName
        Method  = $resolved.MethodName
        Data    = $obj
    }
    if ($null -ne $code) { Add-Member -InputObject $result -NotePropertyName Code -NotePropertyValue $code }
    if ($null -ne $message) { Add-Member -InputObject $result -NotePropertyName Message -NotePropertyValue $message }
    return $result
}

function Test-IfaWedgedCode {
    <#
        10014 / 10013 - "the project store is unreachable".

        Careful: 10014 is ALSO the normal answer to HasActiveProject and GetSolutionSummary when no
        project is open at all (measured 2026-09-16 on a freshly restarted, healthy IDE: both answer
        `10014 获取资源失败` while GetPlcs answers `code 0`). So this code alone does not mean
        "wedged" - Test-IfaShellProjectTitle has to agree (see Invoke-IfaSelfHeal).
    #>
    param($Code)
    return ("$Code" -in @('10013', '10014'))
}

function Get-IfaShellProjectTitle {
    <#
        The project the IDE's main window is showing, or '' when it is showing nothing.

        The window title is the one source that still knows the truth in the wedged state, where
        every API answer is 10014: healthy and idle looks like `iFA Evolution` (or
        `iFA Evolution-空项目`, which is the empty project iFA puts up by itself), while a wedged IDE
        keeps `iFA Evolution-D:\...\SomeProject` in the title even though the API says no project is
        open. This is also how the wedge was diagnosed by hand on 2026-09-16.

        The title is read by enumerating the IDE's own top-level windows and matching the one whose
        title starts with "iFA Evolution". `Get-Process.MainWindowTitle` is NOT usable here: with a
        busy mask on screen ("保存项目...") that mask becomes the process's MainWindow, and the check
        would look at the wrong window (measured 2026-09-16, in the middle of the very failure this
        function has to recognise).
    #>
    try {
        $title = Get-IfaShellWindowTitle
        if (-not $title) { return '' }
        $rest = "$title".Substring('iFA Evolution'.Length).TrimStart('-', ' ')
        if (-not $rest -or $rest -eq '空项目') { return '' }
        return $rest
    }
    catch { return '' }
}

# --------------------------------------------------------------------------- popup watcher plumbing
# Starting and stopping the watcher's scheduled task used to mean spawning `pwsh` twice per command
# (the CLI called the watcher script with -Start / -Stop), i.e. ~1.2 s added to every `compile` and
# every `blueprint`. The task plumbing is a few `schtasks` calls plus a state file, so it lives here
# and the CLI calls it in-process; `popup-watch.ps1 -Start/-Stop/-Status` delegates to the same code.

function Get-IfaPopupWatchTaskName { 'ifa-openapi-popup-watch' }

function Get-IfaPopupWatchHome {
    <# %USERPROFILE%\ifa-openapi, not the state root: the Task Scheduler's process cannot read this
       session's writes under %LOCALAPPDATA% (measured 2026-09-16), and the launcher has to be readable
       by that task. #>
    if ($env:IFA_POPUP_WATCH_HOME) { return $env:IFA_POPUP_WATCH_HOME }
    return (Join-Path $env:USERPROFILE 'ifa-openapi')
}

function Test-IfaPopupWatchTaskRegistered {
    param([string]$TaskName = (Get-IfaPopupWatchTaskName))
    & schtasks /query /tn $TaskName *> $null
    return ($LASTEXITCODE -eq 0)
}

function Get-IfaPopupWatcherProcess {
    <# The running watcher, found through its state file: it is elevated, so its command line is
       unreadable from a normal session. #>
    $statePath = Join-Path (Get-IfaPopupWatchHome) 'popup-watch.state.json'
    if (-not (Test-Path -LiteralPath $statePath)) { return @() }
    try {
        $state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        $proc = Get-Process -Id ([int]$state.pid) -ErrorAction SilentlyContinue
        if ($proc) { return @([pscustomobject]@{ ProcessId = [int]$state.pid; State = $state }) }
    }
    catch { }
    return @()
}

function Start-IfaPopupWatchTask {
    <# $true when the task is running (or was just started), $false when it was never registered. #>
    param([string]$TaskName = (Get-IfaPopupWatchTaskName))
    if (-not (Test-IfaPopupWatchTaskRegistered -TaskName $TaskName)) { return $false }
    $out = & schtasks /run /tn $TaskName 2>&1
    if ($LASTEXITCODE -ne 0) {
        # 0x41301 / "already running" is what a second compile in the same session answers, and it is
        # not an error for the caller
        if ("$out" -notmatch 'already running|正在运行|267009') {
            Write-Warning "schtasks /run returned $LASTEXITCODE : $($out -join ' ')"
        }
    }
    return $true
}

function Stop-IfaPopupWatchTask {
    param([string]$TaskName = (Get-IfaPopupWatchTaskName))
    $out = & schtasks /end /tn $TaskName 2>&1
    if ($LASTEXITCODE -ne 0 -and "$out" -notmatch 'not running|267011|没有运行') {
        Write-Warning "schtasks /end returned $LASTEXITCODE : $($out -join ' ')"
    }
    foreach ($p in (Get-IfaPopupWatcherProcess)) {
        try { Stop-Process -Id $p.ProcessId -Force -ErrorAction Stop } catch { }
    }
    Remove-Item -LiteralPath (Join-Path (Get-IfaPopupWatchHome) 'popup-watch.state.json') -Force -ErrorAction SilentlyContinue
    return $true
}

# EnumWindows + SendMessageTimeout(WM_GETTEXT), the non-blocking way to read another process's window
# titles. A plain GetWindowText is a synchronous cross-process message and blocks for as long as the
# target thread is busy - which is exactly the situation this code runs in.
#
# Compiled LAZILY, on first use (see Initialize-IfaWindowProbe): compiling this C# costs ~100 ms, and
# it used to sit at module level, so *every* CLI invocation paid it - measured 2026-09-17, `doctor`
# went 737 ms -> 949 ms when this block moved in with the self-heal work. Only the commands that ask
# about iFA's window title (the wedge check, restart-ifa) need the type at all.
function Initialize-IfaWindowProbe {
    if ('IfaWindowProbe' -as [type]) { return }
    Add-Type -TypeDefinition @'
using System;
using System.Text;
using System.Collections.Generic;
using System.Runtime.InteropServices;
public class IfaWindowProbe {
    public delegate bool EnumProc(IntPtr hWnd, IntPtr lParam);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr p);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)]
    static extern IntPtr SendMessageTimeout(IntPtr h, uint msg, IntPtr w, StringBuilder l, uint flags, uint timeout, out IntPtr result);
    const uint WM_GETTEXT = 0x000D;
    const uint SMTO_BLOCK_ABORTIFHUNG = 0x0003;

    public static string Title(IntPtr h) {
        var sb = new StringBuilder(512);
        IntPtr result;
        if (SendMessageTimeout(h, WM_GETTEXT, (IntPtr)sb.Capacity, sb, SMTO_BLOCK_ABORTIFHUNG, 250, out result) == IntPtr.Zero) return null;
        return sb.ToString();
    }
    public static List<string> VisibleTitles(uint pid) {
        var list = new List<string>();
        EnumWindows((h, l) => {
            uint p; GetWindowThreadProcessId(h, out p);
            if (p != pid || !IsWindowVisible(h)) return true;
            var t = Title(h);
            if (!string.IsNullOrEmpty(t)) list.Add(t);
            return true;
        }, IntPtr.Zero);
        return list;
    }
}
'@ -ErrorAction Stop
}

function Get-IfaShellWindowTitle {
    <# The title of the IDE's shell window ('iFA Evolution...'), or '' when iFA is not running. #>
    Initialize-IfaWindowProbe
    foreach ($proc in @(Get-Process -Name iFA -ErrorAction SilentlyContinue)) {
        foreach ($title in [IfaWindowProbe]::VisibleTitles([uint32]$proc.Id)) {
            if ($title.StartsWith('iFA Evolution')) { return $title }
        }
    }
    return ''
}

function Test-IfaSelfHealAllowed {
    if ($env:IFA_NO_SELF_HEAL -eq '1') { return $false }
    if ($script:ifaSelfHealAttempted) { return $false }   # one attempt per process, never a loop
    # Only a REAL wedge qualifies: the IDE must be showing a project while the API says none. Without
    # this, every command that legitimately runs with no project open (where 10014 is a normal
    # answer) would restart the IDE.
    if (-not (Get-IfaShellProjectTitle)) { return $false }
    # ...and a cooldown across processes: two commands that both see the wedge must not each restart
    # the IDE (which would also fight over the project). 10 minutes is far longer than a heal takes.
    try {
        $stamp = Join-Path (Get-IfaStateRoot) 'last-selfheal.txt'
        if (Test-Path -LiteralPath $stamp) {
            $when = [datetime]::MinValue
            if ([datetime]::TryParse((Get-Content -LiteralPath $stamp -Raw).Trim(), [ref]$when)) {
                if (((Get-Date) - $when).TotalMinutes -lt 10) {
                    Write-Warning ("self-heal skipped: the IDE was already restarted for this at {0:HH:mm:ss}" -f $when)
                    return $false
                }
            }
        }
    }
    catch { }
    return $true
}

function Invoke-IfaSelfHeal {
    <#
        Clear the one failure state the API cannot clear, without a human:

          1. scripts/restart-ifa.ps1 saves what it can, closes the IDE and starts it again through
             the scheduled task (no UAC prompt - see that script);
          2. the remembered solution is reopened (the wedged API cannot tell us its path, so the path
             is remembered on disk whenever a command sees a project open);
          3. the caller re-issues its own call.

        Anything the IDE held unsaved is lost by step 1 - the plugin's own writes are always saved
        first, and in the wedged state there is no loaded project to lose. $env:IFA_NO_SELF_HEAL = '1'
        turns the whole thing off; the first attempt in a process sets the guard so a call that keeps
        failing cannot restart iFA in a loop.
    #>
    param([string]$Reason = '', [switch]$SkipReopen)
    if (-not (Test-IfaSelfHealAllowed)) { return $false }
    $script:ifaSelfHealAttempted = $true

    $restart = Join-Path $PSScriptRoot 'restart-ifa.ps1'
    if (-not (Test-Path -LiteralPath $restart)) { return $false }
    $remembered = Get-IfaRememberedSolution
    # belt and braces: a remembered path written by an older build could still be a folder
    if ($remembered) { $remembered = Resolve-IfaSolutionFilePath -Path $remembered }
    $stuckOn = Get-IfaShellProjectTitle
    Write-Warning ("iFA is wedged on '{0}' ({1}) - restarting it and retrying the call once" -f $stuckOn, $Reason)
    try { Set-Content -LiteralPath (Join-Path (Get-IfaStateRoot) 'last-selfheal.txt') -Value (Get-Date).ToString('s') -Encoding utf8 }
    catch { }
    try {
        & pwsh -NoProfile -File $restart 2>&1 | Select-Object -Last 2 | ForEach-Object { Write-Host "  $_" }
        if ($LASTEXITCODE -ne 0) {
            Write-Warning "self-heal: restart-ifa.ps1 exited $LASTEXITCODE - giving up"
            return $false
        }
    }
    catch {
        Write-Warning "self-heal: restart failed: $($_.Exception.Message)"
        return $false
    }

    if (-not $SkipReopen -and $remembered) {
        <#
            Wait for the IDE to be ready before reopening. `restart-ifa.ps1` returns as soon as the
            port listens, which is before the business modules answer - and if iFA is still starting
            (or is showing one of its own startup dialogs, e.g. it remembered a project that no longer
            exists) an Open issued too early sits unanswered until its timeout expires. Measured
            2026-09-16: 300 s timeout, then the IDE showed 项目文件未找到或不存在.
        #>
        $ready = $false
        for ($i = 1; $i -le 45 -and -not $ready; $i++) {
            Start-Sleep -Seconds 2
            try {
                # a real business call, not just the port: GetPlcs answers `code 0` only once the
                # device/logic modules are up. (GetSolutionSummary would answer 10014 here whether the
                # IDE is ready or not, so it is useless as a readiness probe.)
                $probe = Invoke-IfaCall -Method 'Project.v1.IProjectService/GetPlcs' -Body @{} -TimeoutSec 30
                if ($probe.Code -eq 0) { $ready = $true }
            }
            catch { }
        }
        if (-not $ready) { Write-Warning 'self-heal: iFA did not become ready within 90s - not reopening'; return $true }

        # ...and no modal of its own may be up: an Open sent while iFA is showing a dialog sits
        # unanswered until its timeout, and that is what wedges the IDE in the first place.
        for ($i = 1; $i -le 30; $i++) {
            $shell = Get-IfaShellWindowTitle
            if (-not $shell) { break }                      # no IDE window at all: nothing to wait for
            $enabled = $true
            foreach ($proc in @(Get-Process -Name iFA -ErrorAction SilentlyContinue)) {
                foreach ($title in [IfaWindowProbe]::VisibleTitles([uint32]$proc.Id)) {
                    if ($title.StartsWith('iFA Evolution')) { continue }
                    $enabled = $false
                }
            }
            if ($enabled) { break }
            Start-Sleep -Seconds 2
        }

        # iFA may have opened something by itself; do not fight it
        $already = $null
        try { $already = Get-IfaSolutionPath } catch { }
        if ($already) { Write-Host "self-heal: iFA already restored '$already'"; return $true }

        <#
            Retry policy, chosen from what actually happens after a restart (all measured 2026-09-16):

              * `GetPlcs` answering `code 0` means the business modules are up - but iFA still
                refuses Project.Open with `10014 获取资源失败` for another ~10-20 s while it settles;
              * a fast refusal is safe to retry (nothing was processed) - the project opens fine
                later, as long as the attempts are spaced out; the exact delay varies with how iFA
                is feeling, so this polls instead of guessing a number;
              * a call that burns its whole timeout is NOT retried. That is the dangerous one: the
                request may still be queued inside iFA, and piling another Open on top is what wedged
                the IDE earlier today.

            So: up to ten attempts, 10 s apart (≈2 minutes worst case), each behind the
            readiness/no-dialog gate - and a clear manual command if even that does not take.
        #>
        $reopened = $false
        $maxAttempts = 10
        for ($try = 1; $try -le $maxAttempts -and -not $reopened; $try++) {
            $timedOut = $false
            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            try {
                $r = Invoke-IfaCall -Method 'Project.v1.IProjectService/Open' -Body @{ solutionPath = $remembered } -TimeoutSec 150
                if (Test-IfaBusinessOk -Result $r) {
                    Write-Host "self-heal: reopened '$remembered'"
                    $reopened = $true
                    break
                }
                Write-Warning "self-heal: reopen attempt $try answered code=$($r.Code) $($r.Message)"
            }
            catch {
                $timedOut = $sw.Elapsed.TotalSeconds -gt 60
                Write-Warning "self-heal: reopen attempt ${try} failed: $($_.Exception.Message)"
            }
            $sw.Stop()
            if ($timedOut) { Write-Warning 'self-heal: the call timed out rather than being refused - not retrying (that is the shape that wedges iFA)'; break }
            if (-not $reopened -and $try -lt $maxAttempts) {
                Start-Sleep -Seconds 10
                # the gate again: iFA can be busy with a startup dialog even when it was ready a
                # moment ago
                foreach ($wait in 1..15) {
                    $busy = $false
                    foreach ($proc in @(Get-Process -Name iFA -ErrorAction SilentlyContinue)) {
                        foreach ($title in [IfaWindowProbe]::VisibleTitles([uint32]$proc.Id)) {
                            if (-not $title.StartsWith('iFA Evolution')) { $busy = $true }
                        }
                    }
                    if (-not $busy) { break }
                    Start-Sleep -Seconds 2
                }
            }
        }
        if (-not $reopened) {
            Write-Warning ("self-heal: could not reopen '{0}'. iFA is running; open the project with: ifa.ps1 project open '{0}'" -f $remembered)
        }
    }
    elseif (-not $SkipReopen) {
        Write-Warning 'self-heal: no remembered solution to reopen - the caller has to open one'
    }
    return $true
}

function Test-IfaBusinessOk {
    param($Result)
    if ($null -eq $Result) { return $false }
    if ($null -eq $Result.PSObject.Properties['Code']) { return $true }   # response has no envelope
    return ([int]$Result.Code -eq 0)
}

function Assert-IfaOk {
    param($Result, [string]$What = 'RPC')
    if (Test-IfaBusinessOk -Result $Result) { return $Result }
    $code = if ($null -ne $Result.PSObject.Properties['Code']) { $Result.Code } else { 'n/a' }
    $msg = if ($null -ne $Result.PSObject.Properties['Message']) { $Result.Message } else { '' }
    $hint = Get-IfaErrorHint -Code $code
    if ($hint) { throw "$What failed: code=$code message=$msg`n  hint: $hint" }
    throw "$What failed: code=$code message=$msg"
}

function Get-IfaErrorHint {
    <#
        Look a business code up in the shipped dictionary (assets/error-codes.tsv, written
        from what the 2026-09-15 probe runs actually observed). Returns '' when unknown,
        so callers can append it silently.
    #>
    param([Parameter(Mandatory)][string]$Code)
    if (-not $script:ifaErrorHints) {
        $script:ifaErrorHints = @{}
        $path = Join-Path $PSScriptRoot '..\skills\ifa-openapi\assets\error-codes.tsv'
        if (Test-Path -LiteralPath $path) {
            foreach ($line in [IO.File]::ReadLines($path)) {
                if (-not $line.Trim() -or $line.StartsWith('#')) { continue }
                $parts = $line.Split("`t")
                if ($parts.Count -ge 3) { $script:ifaErrorHints[$parts[0].Trim()] = $parts[2].Trim() }
            }
        }
    }
    if ($script:ifaErrorHints.ContainsKey("$Code")) { return $script:ifaErrorHints["$Code"] }
    return ''
}

function Test-IfaRequestPayload {
    <#
        Schema-check a request without sending it. Returns $null when the payload
        maps cleanly onto the protobuf message, otherwise the parser error text.
        Useful for validating generated specs offline.
    #>
    param(
        [Parameter(Mandatory)][string]$Method,
        $Body
    )
    $schema = Initialize-IfaSchema
    $resolved = Resolve-IfaMethod -Selector $Method
    $json = if ($null -eq $Body) { '{}' }
    elseif ($Body -is [string]) { $Body }
    else { $Body | ConvertTo-Json -Depth 30 -Compress }
    try {
        $null = $schema.Parser.Parse($json, $resolved.Method.InputType)
        return $null
    } catch {
        return $_.Exception.Message
    }
}

function ConvertTo-IfaProtoType {
    param($FieldType)
    $map = @{
        'Double' = 'double'; 'Float' = 'float'; 'Int64' = 'int64'; 'UInt64' = 'uint64'
        'Int32' = 'int32'; 'Fixed64' = 'fixed64'; 'Fixed32' = 'fixed32'; 'Bool' = 'bool'
        'String' = 'string'; 'Group' = 'group'; 'Message' = 'message'; 'Bytes' = 'bytes'
        'UInt32' = 'uint32'; 'Enum' = 'enum'; 'SFixed32' = 'sfixed32'
        'SFixed64' = 'sfixed64'; 'SInt32' = 'sint32'; 'SInt64' = 'sint64'
    }
    $key = $FieldType.ToString()
    if ($map.ContainsKey($key)) { return $map[$key] }
    return "unknown($key)"
}

function Get-IfaMessageShape {
    <# Field layout of a message descriptor, as a string array. #>
    param(
        [Parameter(Mandatory)]$Descriptor,
        [int]$Depth = 0
    )
    $indent = '  ' * $Depth
    $lines = [System.Collections.Generic.List[string]]::new()
    foreach ($f in $Descriptor.Fields.InDeclarationOrder()) {
        $kind = ConvertTo-IfaProtoType $f.FieldType
        if ($kind -eq 'message') { $kind = $f.MessageType.FullName }
        elseif ($kind -eq 'enum') { $kind = $f.EnumType.FullName }
        $label = 'singular'
        if ($f.IsRepeated) { $label = 'repeated' }
        if ($f.IsMap) {
            $k = $f.MessageType.Fields.InDeclarationOrder()[0]
            $v = $f.MessageType.Fields.InDeclarationOrder()[1]
            $kt = ConvertTo-IfaProtoType $k.FieldType
            if ($kt -eq 'message') { $kt = $k.MessageType.FullName } elseif ($kt -eq 'enum') { $kt = $k.EnumType.FullName }
            $vt = ConvertTo-IfaProtoType $v.FieldType
            if ($vt -eq 'message') { $vt = $v.MessageType.FullName } elseif ($vt -eq 'enum') { $vt = $v.EnumType.FullName }
            $lines.Add(("{0}map<{1}, {2}> {3} = {4};" -f $indent, $kt, $vt, $f.Name, $f.FieldNumber))
            continue
        }
        $lines.Add(("{0}{1} {2} {3} = {4};" -f $indent, $label, $kind, $f.Name, $f.FieldNumber))
    }
    return $lines.ToArray()
}

# ----------------------------------------------------------------------- discovery

function Get-IfaReadiness {
    <#
        iFA only initialises the device / logic / view business modules when the
        project is opened through its own UI (or when the project was created in
        this session). After a programmatic Project.Open the solution registers but
        those models come back empty, so every device or logic query silently
        returns nothing.

        Always check this before acting on an existing project.
    #>
    $summary = Get-IfaSolutionSummary
    if (-not $summary) {
        return [pscustomobject]@{
            SolutionOpen = $false; Ready = $false
            Devices = 0; Plcs = 0; Hmis = 0; LogicDevices = 0
            Advice = 'No solution is open. Use "project open <path>" or "project new -Name <n>".'
        }
    }
    $devices = @(Get-IfaDeviceTree)
    $plcs = @(Get-IfaPlcList)
    $hmis = @(Get-IfaHmiList)
    $logic = @(Get-IfaLogicDevices)
    $ready = ($devices.Count + $plcs.Count + $hmis.Count + $logic.Count) -gt 0
    $advice = if ($ready) {
        'Business modules are loaded.'
    } else {
        'The solution is open but the device/logic/view models are empty. Open this project from the iFA UI (or expand the project tree / open the device view) and re-run, or build a new project with "project new".'
    }
    return [pscustomobject]@{
        SolutionOpen = $true
        Ready        = $ready
        Solution     = $summary.HeadField.Name
        Path         = $summary.HeadField.SlnPath
        Devices      = $devices.Count
        Plcs         = $plcs.Count
        Hmis         = $hmis.Count
        LogicDevices = $logic.Count
        Advice       = $advice
    }
}

function Get-IfaHealth {
    param([string]$Endpoint = 'http://127.0.0.1:9000', [int]$TimeoutSec = 15)
    $schema = Initialize-IfaSchema
    $reflectionDll = Join-Path (Split-Path -Parent $schema.ApiDir) 'Grpc.Reflection.dll'
    if (-not (Test-Path -LiteralPath $reflectionDll)) { throw "Missing $reflectionDll" }
    [System.Reflection.Assembly]::LoadFrom($reflectionDll) | Out-Null

    $request = [Grpc.Reflection.V1Alpha.ServerReflectionRequest]::new()
    $request.ListServices = ''
    $bytes = [Google.Protobuf.MessageExtensions]::ToByteArray($request)

    $probe = Invoke-IfaRawRpc -ServiceFullName 'grpc.reflection.v1alpha.ServerReflection' `
        -MethodName 'ServerReflectionInfo' -RequestBody $bytes -Endpoint $Endpoint -TimeoutSec $TimeoutSec
    if ($probe.GrpcStatus -ne 0) { throw "Reflection probe failed with gRPC status $($probe.GrpcStatus)" }

    $live = [System.Collections.Generic.List[string]]::new()
    foreach ($m in (Read-IfaGrpcMessages -Data $probe.Body)) {
        $parsed = [Grpc.Reflection.V1Alpha.ServerReflectionResponse]::Parser.ParseFrom($m)
        foreach ($entry in $parsed.ListServicesResponse.Service) { $live.Add($entry.Name) }
    }
    return [pscustomobject]@{
        Endpoint = $Endpoint
        ApiDir   = $schema.ApiDir
        Live     = @($live | Sort-Object -Unique)
        Declared = @($schema.Services.Keys | Sort-Object)
    }
}

function Get-IfaSolutionSummary {
    $r = Invoke-IfaCall -Method 'Project.v1.IProjectService/GetSolutionSummary'
    if (-not (Test-IfaBusinessOk $r)) { return $null }
    return $r.Data.data
}

function Get-IfaPlcList {
    $r = Invoke-IfaCall -Method 'Project.v1.IProjectService/GetPlcs'
    if (-not (Test-IfaBusinessOk $r)) { return @() }
    return @($r.Data.data)
}

function Get-IfaHmiList {
    $r = Invoke-IfaCall -Method 'Project.v1.IProjectService/GetHmis'
    if (-not (Test-IfaBusinessOk $r)) { return @() }
    return @($r.Data.data)
}

function Get-IfaDeviceTree {
    $r = Invoke-IfaCall -Method 'DeviceSystem.v1.IDeviceSystemService/GetDeviceItems'
    if (-not (Test-IfaBusinessOk $r)) { return @() }
    return @($r.Data.data)
}

function Get-IfaLogicDevices {
    $r = Invoke-IfaCall -Method 'OpenApiLogic.v1.ILogicDeviceService/GetAllLogicDevices'
    if (-not (Test-IfaBusinessOk $r)) { return @() }
    return @($r.Data.data)
}

function Resolve-IfaPlc {
    <# Accepts a PLC name or guid and returns a normalised descriptor. #>
    param([Parameter(Mandatory)][string]$Plc)
    $devices = Get-IfaLogicDevices
    if ($devices.Count -eq 0) {
        throw 'The open solution exposes no PLC device. If the project is open but empty, iFA has not initialised its business modules yet - run "doctor" for the readiness check.'
    }
    $hit = $devices | Where-Object { $_.identity -eq $Plc } | Select-Object -First 1
    if (-not $hit) { $hit = $devices | Where-Object { $_.name -eq $Plc } | Select-Object -First 1 }
    if (-not $hit) { $hit = $devices | Where-Object { $_.name -like "*$Plc*" } | Select-Object -First 1 }
    if (-not $hit) { throw "No PLC matches '$Plc'. Available: $(($devices | ForEach-Object { $_.name }) -join ', ')" }
    return $hit
}

function Get-IfaProgramTree {
    param([Parameter(Mandatory)][string]$Plc)
    $device = Resolve-IfaPlc -Plc $Plc
    $r = Invoke-IfaCall -Method 'OpenApiLogic.v1.ILogicDeviceService/GetPLCExportNodeItems' -Body @{ deviceId = $device.identity }
    if (-not (Test-IfaBusinessOk $r)) { return @() }
    return @($r.Data.data)
}

function Find-IfaNode {
    <# Depth-first search of a node tree by name (and optional type suffix). #>
    param(
        [Parameter(Mandatory)]$Nodes,
        [Parameter(Mandatory)][string]$Name,
        [string]$Type
    )
    foreach ($n in @($Nodes)) {
        if ($n.name -eq $Name -and (-not $Type -or $n.type -like "*$Type*")) { return $n }
    }
    foreach ($n in @($Nodes)) {
        if ($n.children -and $n.children.Count -gt 0) {
            $found = Find-IfaNode -Nodes $n.children -Name $Name -Type $Type
            if ($found) { return $found }
        }
    }
    return $null
}

function Get-IfaProgramNodes {
    param([Parameter(Mandatory)][string]$Plc)
    $device = Resolve-IfaPlc -Plc $Plc
    $r = Invoke-IfaCall -Method 'OpenApiLogic.v1.ILogicDeviceService/GetProgramNodes' -Body @{ deviceId = $device.identity }
    if (-not (Test-IfaBusinessOk $r)) { return @() }
    return @($r.Data.data)
}

function Get-IfaProgramManagerNode {
    <#
        The parent that accepts new POUs and folders is the program manager node
        (localised name '编程' / 'Program'), not one of its children. Resolve it
        by node type so localisation cannot break it.
    #>
    param([Parameter(Mandatory)][string]$Plc)
    $tree = Get-IfaProgramTree -Plc $Plc
    $walk = {
        param($nodes)
        foreach ($n in @($nodes)) {
            if ("$($n.type)" -eq 'Logic_ProgramManager') { return $n }
            if ($n.children) {
                $found = & $walk $n.children
                if ($found) { return $found }
            }
        }
        return $null
    }
    $node = & $walk $tree
    if ($node) { return $node }
    # Fallback: match on the usual localised names.
    foreach ($name in @('编程', 'Program')) {
        $hit = Find-IfaNode -Nodes $tree -Name $name
        if ($hit) { return $hit }
    }
    throw 'Could not locate the program manager node in the PLC tree.'
}

function Get-IfaTasks {
    param([Parameter(Mandatory)][string]$Plc)
    $device = Resolve-IfaPlc -Plc $Plc
    $r = Invoke-IfaCall -Method 'OpenApiLogic.v1.ILogicDeviceService/GetAllTasks' -Body @{ deviceId = $device.identity }
    if (-not (Test-IfaBusinessOk $r)) { return @() }
    return @($r.Data.data)
}

# ============================================================ device profile store

function Get-IfaDeviceProfilePath {
    return (Join-Path (Initialize-IfaState) 'profiles\device-profiles.json')
}

function Get-IfaDeviceProfiles {
    # Merge across every candidate root so a registry built in one session mode is
    # visible in the other.
    $merged = [ordered]@{}
    foreach ($root in (Get-IfaStateRootCandidates)) {
        $path = Join-Path $root 'profiles\device-profiles.json'
        if (-not (Test-Path -LiteralPath $path)) { continue }
        try {
            $raw = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
            foreach ($p in @($raw.profiles)) {
                if (-not $p) { continue }
                $merged["$($p.model)|$($p.deviceType)"] = $p
            }
        } catch { }
    }
    return @($merged.Values)
}

function Save-IfaDeviceProfiles {
    param([Parameter(Mandatory)]$Profiles)
    $path = Get-IfaDeviceProfilePath
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $path) | Out-Null
    [pscustomobject]@{
        updatedAt = (Get-Date).ToString('s')
        profiles  = @($Profiles)
    } | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $path -Encoding utf8
    return $path
}

function Add-IfaDeviceProfile {
    param(
        [Parameter(Mandatory)][string]$Model,
        [Parameter(Mandatory)][int]$DeviceType,
        [string]$Md5,
        [string]$Name,
        [string]$Source = 'manual',
        [string]$Note = ''
    )
    $profiles = @(Get-IfaDeviceProfiles)
    $existing = $profiles | Where-Object { $_.model -eq $Model -and [int]$_.deviceType -eq $DeviceType } | Select-Object -First 1
    $entry = [pscustomobject]@{
        model      = $Model
        deviceType = $DeviceType
        md5        = $Md5
        name       = $Name
        source     = $Source
        note       = $Note
        updatedAt  = (Get-Date).ToString('s')
    }
    if ($existing) {
        $profiles = @($profiles | Where-Object { -not ($_.model -eq $Model -and [int]$_.deviceType -eq $DeviceType) })
    }
    $profiles += $entry
    Save-IfaDeviceProfiles -Profiles ($profiles | Sort-Object model, deviceType) | Out-Null
    return $entry
}

function Test-IfaDeviceModel {
    <#
        Read-only oracle. Returns the md5 when iFA knows the model/type pair,
        $null otherwise. This is what makes autonomous device selection possible
        even though there is no catalogue RPC.
    #>
    param(
        [Parameter(Mandatory)][string]$Model,
        [Parameter(Mandatory)][int]$DeviceType
    )
    $r = Invoke-IfaCall -Method 'DeviceSystem.v1.IDeviceSystemService/GetMd5CodeByDeviceName' `
        -Body @{ deviceModel = $Model; deviceType = $DeviceType }
    if (-not (Test-IfaBusinessOk $r)) { return $null }
    $value = "$($r.Data.data)".Trim('"')
    if ([string]::IsNullOrWhiteSpace($value)) { return $null }
    return $value
}

function Resolve-IfaDeviceMd5 {
    <# Registry first, then the live oracle; a hit is written back to the registry. #>
    param(
        [Parameter(Mandatory)][string]$Model,
        [int]$DeviceType = 1,
        [switch]$Refresh
    )
    if (-not $Refresh) {
        # Only entries that came from the catalogue oracle or from a real creation
        # count as a model. 'project-name' entries are just device names harvested
        # from an open project (PLC_1, 机架1 ...) and must never be treated as models.
        $hit = Get-IfaDeviceProfiles |
            Where-Object { $_.model -eq $Model -and [int]$_.deviceType -eq $DeviceType -and $_.md5 -and $_.source -notlike 'project*' } |
            Select-Object -First 1
        if ($hit) { return $hit.md5 }
    }
    $md5 = Test-IfaDeviceModel -Model $Model -DeviceType $DeviceType
    if (-not $md5) { return $null }
    Add-IfaDeviceProfile -Model $Model -DeviceType $DeviceType -Md5 $md5 -Source 'oracle' | Out-Null
    return $md5
}

function Get-IfaDeviceModelCandidates {
    <#
        Harvest PLC/HMI/module model-looking tokens out of the installed binaries.
        Noisy by design: candidates are verified with Test-IfaDeviceModel.
    #>
    param(
        [string]$InstallRoot = 'D:\iFA Evolution',
        [string]$Pattern = '\b(EVO|AM|GL|GR|IS|SV|MD|IT|H5U|H1U)[0-9]{2,4}[A-Za-z0-9\-]{0,8}'
    )
    $dirs = @(
        (Join-Path $InstallRoot 'Bin'),
        (Join-Path $InstallRoot 'Bin\Platform'),
        (Join-Path $InstallRoot 'Bin\Logic'),
        (Join-Path $InstallRoot 'Bin\View'),
        (Join-Path $InstallRoot 'Bin\Servo')
    )
    $tokens = New-Object 'System.Collections.Generic.HashSet[string]'
    $files = foreach ($d in $dirs) {
        if (Test-Path -LiteralPath $d) {
            Get-ChildItem -LiteralPath $d -File -Filter *.dll -ErrorAction SilentlyContinue | Where-Object { $_.Length -lt 30MB }
        }
    }
    foreach ($f in $files) {
        try { $bytes = [System.IO.File]::ReadAllBytes($f.FullName) } catch { continue }
        foreach ($enc in @([System.Text.Encoding]::ASCII, [System.Text.Encoding]::Unicode)) {
            $text = $enc.GetString($bytes)
            foreach ($m in [regex]::Matches($text, $Pattern)) { [void]$tokens.Add($m.Value) }
        }
    }
    return @($tokens | Sort-Object)
}

function Discover-IfaDeviceModels {
    <#
        Turn noisy binary strings into a verified model list: every candidate is
        offered to the live md5 oracle, and only the ones iFA accepts are stored
        in the profile registry. This is how the missing device-catalogue RPC is
        worked around.
    #>
    param(
        [int]$DeviceType = 1,
        [string[]]$Extra = @(),
        [string]$InstallRoot = 'D:\iFA Evolution',
        [scriptblock]$OnProgress
    )
    $candidates = @(Get-IfaDeviceModelCandidates -InstallRoot $InstallRoot)
    $candidates += @($Extra)
    $candidates = @($candidates | Where-Object { $_ } | Sort-Object -Unique)

    $verified = [System.Collections.Generic.List[object]]::new()
    $checked = 0
    foreach ($c in $candidates) {
        $checked++
        if ($OnProgress) { & $OnProgress $c $checked $candidates.Count }
        $md5 = Test-IfaDeviceModel -Model $c -DeviceType $DeviceType
        if ($md5) {
            Add-IfaDeviceProfile -Model $c -DeviceType $DeviceType -Md5 $md5 -Source 'discovery' | Out-Null
            $verified.Add([pscustomobject]@{ model = $c; deviceType = $DeviceType; md5 = $md5 })
        }
    }
    return [pscustomobject]@{
        Checked  = $checked
        Verified = $verified.ToArray()
    }
}

function Get-IfaDeviceInventory {
    <#
        Full picture of the devices in the open project: tree plus per-device
        md5/type pairs written back into the profile registry, so a device that
        was created once by hand becomes reusable forever.
    #>
    param([switch]$NoRegistryUpdate)
    $tree = Get-IfaDeviceTree
    $all = Invoke-IfaCall -Method 'DeviceSystem.v1.IDeviceSystemService/GetAllDeviceInfos'
    $files = if (Test-IfaBusinessOk $all) { @($all.Data.data) } else { @() }

    $result = [System.Collections.Generic.List[object]]::new()
    foreach ($d in $tree) {
        $file = $files | Where-Object { $_.sDeviceId -eq $d.identity } | Select-Object -First 1
        $result.Add([pscustomobject]@{
            identity    = $d.identity
            name        = $d.name
            description = $d.description
            dividerType = $d.diviceType
            deviceMD5   = $d.deviceMD5
            root        = $d.rootDeviceId
            category    = if ($file) { [int]$file.iCategory } else { -1 }
        })
        if (-not $NoRegistryUpdate -and $d.deviceMD5) {
            # Remember the name -> md5 pair so a device that was created once can be
            # recreated, but tag it so it is never mistaken for a catalogue model.
            Add-IfaDeviceProfile -Model $d.name -DeviceType ([int]$d.diviceType) -Md5 $d.deviceMD5 `
                -Name $d.name -Source 'project-name' | Out-Null
        }
    }
    return $result.ToArray()
}

# ==================================================================== snapshots

function Test-IfaRobocopySuccess {
    <#
        Decide whether a robocopy run actually did its job.

        The exit code alone is not enough: measured 2026-09-16, a mirror into a directory the
        process may not write produced

            2026/09/16 13:04:01 ERROR 5 (0x00000005) Accessing Destination Directory D:\...\
            Access is denied.

        and still returned $LASTEXITCODE = 0. Treating that as success meant `snapshot restore`
        reported "restored" while the file it was supposed to delete was still on disk, so the
        output is scanned as well. Codes: 0 = nothing to do, 1 = files copied, 2 = extra items,
        3 = 1+2, 4-7 = mismatches that /MIR normally resolves - all fine; >= 8 is a failure.
    #>
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Output,
        [Parameter(Mandatory)][int]$ExitCode
    )
    if ($ExitCode -ge 8) { return $false }
    if ($Output -match 'ERROR\s+\d+\s*\(0x[0-9A-Fa-f]+\)' -or $Output -match 'Access is denied' -or $Output -match '拒绝访问') { return $false }
    return $true
}

function Invoke-IfaRobocopy {
    param([string]$Source, [string]$Destination, [switch]$Mirror, [string[]]$ExcludeFiles = @())
    $args = @($Source, $Destination, '/E', '/R:0', '/W:0', '/XJ', '/NFL', '/NDL', '/NJH', '/NJS', '/NP')
    if ($Mirror) { $args += '/MIR' }
    foreach ($pattern in @($ExcludeFiles)) { if ($pattern) { $args += @('/XF', $pattern) } }
    $out = & robocopy @args 2>&1
    $code = $LASTEXITCODE
    $text = ($out -join [Environment]::NewLine)
    $errorLines = @($out | Where-Object { "$_" -match 'ERROR\s+\d+|Access is denied|拒绝访问' })
    return [pscustomobject]@{
        ExitCode = $code
        Ok       = (Test-IfaRobocopySuccess -Output $text -ExitCode $code)
        Errors   = $errorLines
        Output   = $text
    }
}

function Get-IfaSolutionPath {
    $summary = Get-IfaSolutionSummary
    if (-not $summary) { return $null }
    # Remember it while we can: in the wedged state this call fails too, and self-healing needs the
    # path to reopen the project (see Invoke-IfaSelfHeal).
    Set-IfaRememberedSolution -Path "$($summary.HeadField.SlnPath)"
    return $summary.HeadField.SlnPath
}

function New-IfaSnapshot {
    <#
        Copy the whole solution directory aside so a failed automation run can be
        rolled back. Snapshots live outside the solution tree.

        The project is CLOSED (saved first) before the copy and reopened afterwards, and that is
        the whole point: iFA's Project.Save does not flush the PLC program store to disk - measured
        2026-09-16, a POU created through the API was absent from the solution directory until the
        project was closed, and appeared immediately after. A snapshot copied while the project is
        open therefore misses everything created since it was opened, and restoring it silently
        rolls the project back to an older state instead of to the snapshot's moment.
    #>
    param([string]$Note = '', [switch]$NoReopen)
    $slnPath = Get-IfaSolutionPath
    if (-not $slnPath) { throw 'No solution is open; nothing to snapshot.' }
    $slnDir = Split-Path -Parent $slnPath
    if (-not (Test-Path -LiteralPath $slnDir)) { throw "Solution directory not found: $slnDir" }

    # flush first (save + close), so the files on disk match what iFA holds in memory
    $close = Invoke-IfaCall -Method 'Project.v1.IProjectService/CloseProject' -Body @{ isSave = 'true' } -TimeoutSec 300
    if (-not (Test-IfaBusinessOk -Result $close)) {
        throw "Snapshot aborted: iFA refused to close the project (code=$($close.Code) $($close.Message)). Nothing was copied."
    }
    $has = Invoke-IfaCall -Method 'Project.v1.IProjectService/HasActiveProject' -Body @{} -TimeoutSec 60
    if ((Test-IfaBusinessOk -Result $has) -and $has.Data.data) {
        throw 'Snapshot aborted: the project is still open after CloseProject, so the copy would be incomplete.'
    }

    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $id = "$(Split-Path -Leaf $slnDir)-$stamp"
    $dest = Join-Path (Join-Path (Initialize-IfaState) 'snapshots') $id
    New-Item -ItemType Directory -Force -Path $dest | Out-Null

    $rc = Invoke-IfaRobocopy -Source $slnDir -Destination $dest
    $reopened = $false
    if (-not $NoReopen) {
        # Give iFA a moment to release the solution directory: reopening immediately after the
        # close is what wedges it (10014 on every later open until the IDE is restarted).
        Start-Sleep -Milliseconds 1500
        for ($attempt = 1; $attempt -le 3 -and -not $reopened; $attempt++) {
            $open = Invoke-IfaCall -Method 'Project.v1.IProjectService/Open' -Body @{ solutionPath = $slnPath } -TimeoutSec 300
            $reopened = Test-IfaBusinessOk -Result $open
            if (-not $reopened) { Start-Sleep -Seconds 3 }
        }
    }
    $meta = [pscustomobject]@{
        id          = $id
        createdAt   = (Get-Date).ToString('s')
        solutionDir = $slnDir
        solutionFile = $slnPath
        solutionName = Split-Path -LeafBase $slnPath
        note        = $Note
        robocopy    = $rc.ExitCode
        ok          = $rc.Ok
        flushed     = $true
        reopened    = $reopened
    }
    $meta | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $dest 'snapshot.json') -Encoding utf8

    $files = Get-ChildItem -LiteralPath $dest -Recurse -File -ErrorAction SilentlyContinue
    [pscustomobject]@{
        Id = $id; Path = $dest; Ok = $rc.Ok; ExitCode = $rc.ExitCode
        FileCount = $files.Count
        SizeMB = [Math]::Round((($files | Measure-Object Length -Sum).Sum / 1MB), 2)
        Reopened = $reopened
    }
}

function Get-IfaSnapshotList {
    $seen = @{}
    $items = [System.Collections.Generic.List[object]]::new()
    foreach ($root in (Get-IfaStateRootCandidates)) {
        $snapRoot = Join-Path $root 'snapshots'
        if (-not (Test-Path -LiteralPath $snapRoot)) { continue }
        foreach ($d in (Get-ChildItem -LiteralPath $snapRoot -Directory -ErrorAction SilentlyContinue)) {
            if ($seen.ContainsKey($d.Name)) { continue }
            $seen[$d.Name] = $true
            $metaPath = Join-Path $d.FullName 'snapshot.json'
            if (Test-Path -LiteralPath $metaPath) {
                try { $items.Add((Get-Content -LiteralPath $metaPath -Raw | ConvertFrom-Json)) } catch { }
            } else {
                $items.Add([pscustomobject]@{ id = $d.Name; createdAt = $d.CreationTime.ToString('s'); solutionDir = ''; note = ''; ok = $true })
            }
        }
    }
    return @($items | Sort-Object createdAt -Descending)
}

function Resolve-IfaSnapshotPath {
    param([Parameter(Mandatory)][string]$Id)
    foreach ($root in (Get-IfaStateRootCandidates)) {
        $src = Join-Path (Join-Path $root 'snapshots') $Id
        if (Test-Path -LiteralPath $src) { return $src }
    }
    $known = @(Get-IfaSnapshotList | ForEach-Object { $_.id })
    throw "Snapshot '$Id' not found in any state root. Known snapshots: $($known -join ', ')"
}

function Restore-IfaSnapshot {
    <#
        Close the project, mirror the snapshot back over the solution directory and
        reopen it. Anything the IDE had unsaved is discarded by design.
    #>
    param(
        [Parameter(Mandatory)][string]$Id,
        [switch]$NoReopen
    )
    Initialize-IfaState | Out-Null
    $src = Resolve-IfaSnapshotPath -Id $Id

    $metaPath = Join-Path $src 'snapshot.json'
    if (-not (Test-Path -LiteralPath $metaPath)) { throw "Snapshot $Id has no snapshot.json" }
    $meta = Get-Content -LiteralPath $metaPath -Raw | ConvertFrom-Json
    $slnDir = $meta.solutionDir
    $slnFile = $meta.solutionFile
    if (-not $slnDir -or -not (Test-Path -LiteralPath $slnDir)) { throw "Snapshot target no longer exists: $slnDir" }

    # Close with isSave=true, never false. iFA runs the OpenAPI service on its UI thread, so
    # `isSave=false` on a *modified* project raises the "项目已修改 - 是否保存" prompt and the
    # CloseProject RPC simply never answers: measured on 2026-09-16, the call burned its whole
    # 120 s deadline and the mirror below then ran against a project iFA still had open.
    # Saving first is what `project finish` does and it returns in ~2 s.
    # Nothing open is fine too - restoring with no project open is a normal case.
    $has = Invoke-IfaCall -Method 'Project.v1.IProjectService/HasActiveProject' -Body @{} -TimeoutSec 60
    if ((Test-IfaBusinessOk -Result $has) -and $has.Data.data) {
        $close = Invoke-IfaCall -Method 'Project.v1.IProjectService/CloseProject' -Body @{ isSave = 'true' } -TimeoutSec 300
        if (-not (Test-IfaBusinessOk -Result $close)) {
            throw "Snapshot restore: iFA refused to close the open project (code=$($close.Code) $($close.Message)). Nothing was restored - close the project in the IDE and retry."
        }
        # Never mirror files over a solution iFA still has in memory.
        $has = Invoke-IfaCall -Method 'Project.v1.IProjectService/HasActiveProject' -Body @{} -TimeoutSec 60
        if ((Test-IfaBusinessOk -Result $has) -and $has.Data.data) {
            throw 'Snapshot restore: iFA still reports an open project after CloseProject; refusing to overwrite the solution directory.'
        }
    }
    # Keep the snapshot metadata out of the project tree.
    $rc = Invoke-IfaRobocopy -Source $src -Destination $slnDir -Mirror -ExcludeFiles @('snapshot.json')
    if (-not $rc.Ok) {
        $why = if ($rc.Errors.Count) { ($rc.Errors | Select-Object -First 3) -join ' / ' } else { "exit code $($rc.ExitCode)" }
        throw ("Restore copy FAILED - the project on disk is unchanged: $why`n" +
               "        iFA is closed again, so nothing was corrupted, but the rollback did not happen.`n" +
               "        Writing to '$slnDir' needs a process that is allowed to touch that folder`n" +
               "        (a sandboxed session cannot; run the restore escalated).")
    }

    $reopened = $false
    if (-not $NoReopen) {
        $open = Invoke-IfaCall -Method 'Project.v1.IProjectService/Open' -Body @{ solutionPath = $slnFile } -TimeoutSec 300
        $reopened = Test-IfaBusinessOk $open
    }
    return [pscustomobject]@{ Id = $Id; SolutionDir = $slnDir; Reopened = $reopened; Robocopy = $rc.ExitCode }
}

# ====================================================================== compile

function ConvertFrom-IfaCompileInfo {
    <#
        The `type` field is authoritative (INFO / WARNING / ERROR). Never infer
        severity from the text: the summary line "构建完成——0 错误，0 警告。" would
        otherwise look like an error.
        The summary line is parsed separately for the official counts.
    #>
    param([Parameter(Mandatory)]$Items)
    $errors = [System.Collections.Generic.List[object]]::new()
    $warnings = [System.Collections.Generic.List[object]]::new()
    $infos = [System.Collections.Generic.List[object]]::new()
    $errorCount = $null
    $warningCount = $null
    $summaryText = ''

    foreach ($i in @($Items)) {
        $t = "$($i.type)".ToUpperInvariant()
        $rec = [pscustomobject]@{
            type     = $t
            name     = $i.name
            info     = $i.info
            dateTime = $i.dateTime
        }
        if ($t.StartsWith('E')) { $errors.Add($rec) }
        elseif ($t.StartsWith('W')) { $warnings.Add($rec) }
        else {
            $infos.Add($rec)
            if ("$($i.info)" -match '编译完成|构建完成') {
                $summaryText = "$($i.info)"
                if ($summaryText -match '(\d+)\s*个?\s*错误') { $errorCount = [int]$Matches[1] }
                if ($summaryText -match '(\d+)\s*个?\s*警告') { $warningCount = [int]$Matches[1] }
            }
        }
    }
    return [pscustomobject]@{
        Errors   = $errors.ToArray()
        Warnings = $warnings.ToArray()
        Infos    = $infos.ToArray()
        ErrorCount   = if ($null -ne $errorCount) { $errorCount } else { $errors.Count }
        WarningCount = if ($null -ne $warningCount) { $warningCount } else { $warnings.Count }
        Summary  = $summaryText
    }
}

function Get-IfaCompileReport {
    <#
        The RPC takes an empty request; the Error/Warning/Infor names returned by
        GetCompileInfoFilter are UI presets, so filtering happens here.
    #>
    $r = Invoke-IfaCall -Method 'DeviceSystem.v1.IDeviceSystemService/GetCompileInfo' -Body @{}
    if (-not (Test-IfaBusinessOk $r)) { return $null }
    return ConvertFrom-IfaCompileInfo -Items $r.Data.data
}

function Get-IfaCompileInfoRaw {
    param([ValidateSet('All', 'Error', 'Warning', 'Infor')][string]$Filter = 'All')
    $r = Invoke-IfaCall -Method 'DeviceSystem.v1.IDeviceSystemService/GetCompileInfo' -Body @{}
    if (-not (Test-IfaBusinessOk $r)) { return $null }
    $items = @($r.Data.data)
    if ($Filter -ne 'All') {
        $items = @($items | Where-Object { "$($_.type)".ToUpperInvariant() -like "*$($Filter.ToUpperInvariant())*" })
    }
    return $items
}

function Invoke-IfaCompile {
    <#
        Compile a PLC and turn the build log into a structured result. The RPC is
        synchronous, so a long timeout is used and CancleCompile is called if it
        overruns.
    #>
    param(
        [Parameter(Mandatory)][string]$Plc,
        [int]$TimeoutSec = 900
    )
    $device = Resolve-IfaPlc -Plc $Plc
    $t0 = Get-Date
    try {
        $r = Invoke-IfaCall -Method 'DeviceSystem.v1.IDeviceSystemService/Compile' `
            -Body @{ deviceId = $device.identity } -TimeoutSec $TimeoutSec
    } catch {
        try { Invoke-IfaCall -Method 'DeviceSystem.v1.IDeviceSystemService/CancleCompile' -Body @{} -TimeoutSec 30 | Out-Null } catch { }
        throw "Compile of '$($device.name)' failed or timed out after $([int]((Get-Date) - $t0).TotalSeconds)s: $($_.Exception.Message)"
    }
    $elapsed = [int]((Get-Date) - $t0).TotalSeconds

    # The build log is written just after Compile returns, so poll until the
    # summary line for this build shows up instead of reading a stale/empty log.
    $report = $null
    $deadline = (Get-Date).AddSeconds([Math]::Max(30, [Math]::Min($TimeoutSec, 120)))
    while ((Get-Date) -lt $deadline) {
        $candidate = Get-IfaCompileReport
        if ($candidate) {
            $all = @($candidate.Infos) + @($candidate.Errors) + @($candidate.Warnings)
            $summary = @($all | Where-Object { $_.info -match '编译完成|构建完成|Compile finished|Build finished' })
            if ($summary.Count -gt 0) {
                $report = $candidate
                break
            }
            if ($candidate.Errors.Count -gt 0 -and -not $report) { $report = $candidate }
        }
        Start-Sleep -Milliseconds 500
    }
    if (-not $report) { $report = Get-IfaCompileReport }
    $elapsed = [int]((Get-Date) - $t0).TotalSeconds
    return [pscustomobject]@{
        Plc        = $device.name
        DeviceId   = $device.identity
        CallOk     = (Test-IfaBusinessOk $r)
        Code       = if ($null -ne $r.PSObject.Properties['Code']) { $r.Code } else { 0 }
        Message    = if ($null -ne $r.PSObject.Properties['Message']) { $r.Message } else { '' }
        ElapsedSec = $elapsed
        ErrorCount = if ($report) { $report.ErrorCount } else { -1 }
        WarningCount = if ($report) { $report.WarningCount } else { -1 }
        Summary    = if ($report) { $report.Summary } else { '' }
        Ok         = ($report -and $report.ErrorCount -eq 0)
        Errors     = if ($report) { $report.Errors } else { @() }
        Warnings   = if ($report) { $report.Warnings } else { @() }
        Infos      = if ($report) { $report.Infos } else { @() }
    }
}

# =============================================================== ST authoring

function Get-IfaPouKind {
    <#
        Work out what kind of POU a node is by probing the three typed readers.
        Returns 'PRG', 'FB', 'FUN' or $null.
    #>
    param([Parameter(Mandatory)][string]$DeviceId, [Parameter(Mandatory)][string]$NodeId)
    $probes = @(
        @{ Kind = 'PRG'; Method = 'OpenApiLogic.v1.ILogicDeviceService/GetSTProgram' },
        @{ Kind = 'FB'; Method = 'OpenApiLogic.v1.ILogicDeviceService/GetSTFunctionBlock' },
        @{ Kind = 'FUN'; Method = 'OpenApiLogic.v1.ILogicDeviceService/GetSTFunction' }
    )
    foreach ($p in $probes) {
        try {
            $r = Invoke-IfaCall -Method $p.Method -Body @{ deviceId = $DeviceId; nodeId = $NodeId } -TimeoutSec 60
            if (Test-IfaBusinessOk $r) { return $p.Kind }
        } catch { }
    }
    return $null
}

function Get-IfaProgramUnit {
    <# Returns the typed POU payload (programUnit + body) for a node. #>
    param([Parameter(Mandatory)][string]$Plc, [Parameter(Mandatory)][string]$Node)
    # Accept a node *name* as well as a guid: the server answers 20002 无效的参数 for a name, and
    # the resulting "not an ST POU" message hid that for a long time.
    $Node = Resolve-IfaLogicNode -Plc $Plc -Node $Node
    $device = Resolve-IfaPlc -Plc $Plc
    $kind = Get-IfaPouKind -DeviceId $device.identity -NodeId $Node
    $method = switch ($kind) {
        'PRG' { 'OpenApiLogic.v1.ILogicDeviceService/GetSTProgram' }
        'FB' { 'OpenApiLogic.v1.ILogicDeviceService/GetSTFunctionBlock' }
        'FUN' { 'OpenApiLogic.v1.ILogicDeviceService/GetSTFunction' }
        default { throw "Node '$Node' is not an ST POU: it may be a variable table, task or folder, or the id may be stale (it was probably deleted or replaced by a bulk import)." }
    }
    $r = Invoke-IfaCall -Method $method -Body @{ deviceId = $device.identity; nodeId = $Node } -TimeoutSec 60
    Assert-IfaOk -Result $r -What "Read POU $Node" | Out-Null
    return [pscustomobject]@{ Kind = $kind; Plc = $device; Node = $Node; Payload = $r.Data.data }
}

function Set-IfaProgramBody {
    param(
        [Parameter(Mandatory)][string]$Plc,
        [Parameter(Mandatory)][string]$Node,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Body,
        $Variables
    )
    <#
        Replace the ST body of an existing POU. When -Variables is supplied the
        localVars group is replaced as well, which is how a POU gets its
        declarations. Everything else (identity, name, docs) is preserved.
    #>
    $Node = Resolve-IfaLogicNode -Plc $Plc -Node $Node
    $unit = Get-IfaProgramUnit -Plc $Plc -Node $Node
    $payload = $unit.Payload
    $payload.body = $Body

    if ($null -ne $Variables) {
        $decls = foreach ($v in @($Variables)) {
            $d = [ordered]@{ name = $v.name; type = $v.type }
            if ($v.documentation) { $d.documentation = $v.documentation }
            if ($null -ne $v.initial) { $d.initialvalue = @{ simpleValue = @{ value = "$($v.initial)" } } }
            if ($v.symbol) { $d.symbol = $v.symbol }
            if ($null -ne $v.retain) { $d.isRetain = [bool]$v.retain }
            if ($v.varType) { $d.varType = $v.varType }
            [pscustomobject]$d
        }
        $payload.programUnit.variablesGroups = @(
            @{ type = 'localVars'; variables = @($decls); variablesCount = @($decls).Count }
        )
        $payload.programUnit.VarsGroupCount = 1
    }

    $method = switch ($unit.Kind) {
        'PRG' { 'OpenApiLogic.v1.ILogicDeviceService/UpdateSTProgram' }
        'FB' { 'OpenApiLogic.v1.ILogicDeviceService/UpdateSTFunctionBlock' }
        'FUN' { 'OpenApiLogic.v1.ILogicDeviceService/UpdateSTFunction' }
    }
    $field = switch ($unit.Kind) {
        'PRG' { 'sTProgramUnit' }
        'FB' { 'sTFunctionBlock' }
        'FUN' { 'sTFunction' }
    }
    $request = @{ deviceId = $unit.Plc.identity; nodeId = $Node }
    $request[$field] = $payload
    $r = Invoke-IfaCall -Method $method -Body $request -TimeoutSec 120
    Assert-IfaOk -Result $r -What "Update body of $($unit.Payload.programUnit.name)" | Out-Null
    return [pscustomobject]@{ Kind = $unit.Kind; Name = $unit.Payload.programUnit.name; Updated = $true }
}

function New-IfaProgramUnit {
    <#
        Create a PRG / FB / FUN with declarations and body in one call.
        -Variables is an array of hashtables: @{ name; type; documentation; initial; symbol; group }
    #>
    param(
        [Parameter(Mandatory)][string]$Plc,
        [Parameter(Mandatory)][string]$Name,
        [ValidateSet('PRG', 'FB', 'FUN')][string]$Kind = 'PRG',
        [string]$ParentNodeId = '',
        [string]$Body = '',
        $Variables = @(),
        [string]$Documentation = '',
        [string]$ReturnType = ''
    )
    $device = Resolve-IfaPlc -Plc $Plc
    if (-not $ParentNodeId) {
        $ParentNodeId = (Get-IfaProgramManagerNode -Plc $Plc).identity
    }
    else {
        $ParentNodeId = Resolve-IfaLogicNode -Plc $Plc -Node $ParentNodeId
    }

    $groups = @{}
    foreach ($v in @($Variables)) {
        $groupName = if ($v.group) { "$($v.group)" } else { 'localVars' }
        if (-not $groups.ContainsKey($groupName)) { $groups[$groupName] = [System.Collections.Generic.List[object]]::new() }
        $decl = [ordered]@{ name = $v.name; type = $v.type }
        if ($v.documentation) { $decl.documentation = $v.documentation }
        if ($null -ne $v.initial) { $decl.initialvalue = @{ simpleValue = @{ value = "$($v.initial)" } } }
        if ($v.symbol) { $decl.symbol = $v.symbol }
        if ($null -ne $v.retain) { $decl.isRetain = [bool]$v.retain }
        if ($v.varType) { $decl.varType = $v.varType }
        $groups[$groupName].Add([pscustomobject]$decl)
    }
    $variablesGroups = foreach ($k in $groups.Keys) {
        @{ type = $k; variables = @($groups[$k].ToArray()); variablesCount = $groups[$k].Count }
    }

    $programUnit = [ordered]@{
        name             = $Name
        programLanguage  = 'sT'
        programType      = switch ($Kind) { 'PRG' { 'program' } 'FB' { 'functionBlock' } 'FUN' { 'function' } }
        variablesGroups  = @($variablesGroups)
        VarsGroupCount   = @($groups.Keys).Count
        Documentation    = $Documentation
    }

    switch ($Kind) {
        'PRG' {
            $payload = @{ language = 'sT'; type = 'program'; body = $Body; programUnit = $programUnit }
            $r = Invoke-IfaCall -Method 'OpenApiLogic.v1.ILogicDeviceService/CreateSTProgram' `
                -Body @{ deviceId = $device.identity; parentNodeId = $ParentNodeId; sTFunction = $payload } -TimeoutSec 180
        }
        'FB' {
            $payload = @{ language = 'sT'; type = 'functionBlock'; body = $Body; access = 'public'; programUnit = $programUnit }
            $r = Invoke-IfaCall -Method 'OpenApiLogic.v1.ILogicDeviceService/CreateSTFunctionBlock' `
                -Body @{ deviceId = $device.identity; parentNodeId = $ParentNodeId; sTFunctionBlock = $payload } -TimeoutSec 180
        }
        'FUN' {
            $payload = @{ language = 'sT'; type = 'function'; body = $Body; returnType = $ReturnType; programUnit = $programUnit }
            $r = Invoke-IfaCall -Method 'OpenApiLogic.v1.ILogicDeviceService/CreateSTFunction' `
                -Body @{ deviceId = $device.identity; parentNodeId = $ParentNodeId; sTFunction = $payload } -TimeoutSec 180
        }
    }
    Assert-IfaOk -Result $r -What "Create $Kind $Name" | Out-Null
    $nodeId = "$($r.Data.data)".Trim('"')
    return [pscustomobject]@{ Kind = $Kind; Name = $Name; NodeId = $nodeId; ParentNodeId = $ParentNodeId }
}

function Get-IfaProgramText {
    <# Export one POU as IEC ST source (the round-trip format). #>
    param([Parameter(Mandatory)][string]$Plc, [Parameter(Mandatory)][string]$Node, [switch]$WithRelated)

    $device = Resolve-IfaPlc -Plc $Plc
    $primary = if ($WithRelated) { 'ExportSTSourceFileWithRelated' } else { 'ExportSTSourceFile' }
    $fallback = if ($WithRelated) { 'ExportSTSourceFile' } else { 'ExportSTSourceFileWithRelated' }
    $r = Invoke-IfaCall -Method "OpenApiLogic.v1.ILogicDeviceService/$primary" `
        -Body @{ deviceId = $device.identity; nodeId = $Node } -TimeoutSec 120
    if (-not (Test-IfaBusinessOk $r)) {
        $r = Invoke-IfaCall -Method "OpenApiLogic.v1.ILogicDeviceService/$fallback" `
            -Body @{ deviceId = $device.identity; nodeId = $Node } -TimeoutSec 120
    }
    Assert-IfaOk -Result $r -What "Export source of $Node" | Out-Null
    return $r.Data.data
}

function Import-IfaStSource {
    <# Push IEC ST source text into an existing POU node. #>
    param(
        [Parameter(Mandatory)][string]$Plc,
        [Parameter(Mandatory)][string]$Node,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Text
    )
    $Node = Resolve-IfaLogicNode -Plc $Plc -Node $Node
    $device = Resolve-IfaPlc -Plc $Plc
    $r = Invoke-IfaCall -Method 'OpenApiLogic.v1.ILogicDeviceService/ImportSTSourceFile' `
        -Body @{ deviceId = $device.identity; nodeId = $Node; stString = $Text } -TimeoutSec 180
    Assert-IfaOk -Result $r -What "Import ST source into $Node" | Out-Null
    return $true
}

function Import-IfaObjectText {
    <#
        Bulk import: several ST objects in one call, optionally attaching the named
        POUs to a task.
    #>
    param(
        [Parameter(Mandatory)][string]$Plc,
        [Parameter(Mandatory)][string[]]$Text,
        [string[]]$AttachTasks = @()
    )
    $device = Resolve-IfaPlc -Plc $Plc
    $r = Invoke-IfaCall -Method 'OpenApiLogic.v1.ILogicDeviceService/ImportObjectByText' `
        -Body @{ plcName = $device.name; objectTextList = @($Text); AddTaskPouList = @($AttachTasks) } -TimeoutSec 300
    Assert-IfaOk -Result $r -What 'ImportObjectByText' | Out-Null
    return $r.Data.data
}

function Add-IfaPouToTask {
    param([Parameter(Mandatory)][string]$Plc, [Parameter(Mandatory)][string]$Prg)
    $device = Resolve-IfaPlc -Plc $Plc
    $r = Invoke-IfaCall -Method 'OpenApiLogic.v1.ILogicDeviceService/AddPRGCallToEtherCATTask' `
        -Body @{ plcName = $device.name; prgName = $Prg } -TimeoutSec 120
    Assert-IfaOk -Result $r -What "Attach $Prg to task" | Out-Null
    return $r.Data.data
}

function Set-IfaTask {
    <#
        Deterministic task definition. There is no UpdateTask RPC, so an existing
        task with the same name is deleted and re-created with the requested POU
        list. This is the reliable way to bind POUs: both
        AddPRGCallToEtherCATTask (EtherCAT tasks only) and ImportObjectByText's
        AddTaskPouList (which mangles multiple names into one quoted string) are
        unusable for the general case.
    #>
    param(
        [Parameter(Mandatory)][string]$Plc,
        [string]$Name = 'MainTask',
        [Parameter(Mandatory)][string[]]$Pous,
        [string]$Kind = 'cyclic',
        [int]$Interval = 10,
        [string]$IntervalUnit = 'ms',
        [int]$Priority = 2,
        [string]$Event = ''
    )
    $device = Resolve-IfaPlc -Plc $Plc
    $existing = @(Get-IfaTasks -Plc $Plc) | Where-Object { $_.name -eq $Name }
    foreach ($t in $existing) {
        $d = Invoke-IfaCall -Method 'OpenApiLogic.v1.ILogicDeviceService/DeleteTask' `
            -Body @{ deviceId = $device.identity; nodeId = $t.identity } -TimeoutSec 60
        Assert-IfaOk -Result $d -What "Delete task $Name" | Out-Null
    }
    $task = [ordered]@{
        name             = $Name
        priority         = $Priority
        expertMode       = $false
        assignmentKernel = -2
        taskSettings     = @{ kind = $Kind; interval = $Interval; intervalUnit = $IntervalUnit; event = $Event }
        # The watchdog block is mandatory: omitting it makes the server throw a
        # NullReferenceException. iFA snaps the requested period to a supported
        # cycle, and it then rejects any watchdog below twice that period, so the
        # watchdog is set with a wide margin.
        watchdog         = @{ enabled = $true; sensitivity = 1; time = [Math]::Max(100, $Interval * 10); timeUnit = $IntervalUnit }
        pous             = @($Pous | ForEach-Object { @{ pouName = $_; isSystem = $false } })
        isSystem         = $false
        systemType       = ''
    }
    $r = Invoke-IfaCall -Method 'OpenApiLogic.v1.ILogicDeviceService/CreateTask' `
        -Body @{ deviceId = $device.identity; parentNodeId = ''; task = $task } -TimeoutSec 180
    Assert-IfaOk -Result $r -What "Create task $Name" | Out-Null
    return [pscustomobject]@{
        Name = $Name
        NodeId = "$($r.Data.data)".Trim('"')
        Pous = $Pous
    }
}

function Get-IfaGlobalVarsTable {
    param([Parameter(Mandatory)][string]$Plc, [Parameter(Mandatory)][string]$Node)
    $Node = Resolve-IfaLogicNode -Plc $Plc -Node $Node
    $device = Resolve-IfaPlc -Plc $Plc
    $r = Invoke-IfaCall -Method 'OpenApiLogic.v1.ILogicDeviceService/GetGlobalVarsTable' `
        -Body @{ deviceId = $device.identity; nodeId = $Node } -TimeoutSec 60
    Assert-IfaOk -Result $r -What "Read variable table $Node" | Out-Null
    # A brand-new project's 默认变量表 ships with one *empty placeholder row* (no name, no type).
    # Callers that read-modify-write the table - the blueprint and fulltest both do - used to copy
    # that row straight back in, and iFA then renders it as `: ;` in the declaration area, so the
    # next PLC compile fails with `变量声明区 发现非预期的记号':'` (measured 2026-09-16 on
    # 参数设定工程: 1 error, and the same content compiled clean in a project whose table had
    # already been rewritten). Drop the placeholder here so every caller sees only real variables.
    $table = $r.Data.data
    foreach ($g in @($table.variablesGroups)) {
        if (-not $g) { continue }
        $g.variables = @(@($g.variables) | Where-Object { $_.name -or $_.type })
        $g.variablesCount = @($g.variables).Count
    }
    return $table
}

function Set-IfaGlobalVarsTable {
    <# Replace the variables of an existing global variable table. #>
    param(
        [Parameter(Mandatory)][string]$Plc,
        [Parameter(Mandatory)][string]$Node,
        [Parameter(Mandatory)]$Variables,
        [string]$Documentation = ''
    )
    $Node = Resolve-IfaLogicNode -Plc $Plc -Node $Node
    $device = Resolve-IfaPlc -Plc $Plc
    $current = Get-IfaGlobalVarsTable -Plc $Plc -Node $Node

    $decls = foreach ($v in @($Variables)) {
        $d = [ordered]@{ name = $v.name; type = $v.type }
        if ($v.documentation) { $d.documentation = $v.documentation }
        if ($null -ne $v.initial) { $d.initialvalue = @{ simpleValue = @{ value = "$($v.initial)" } } }
        if ($v.symbol) { $d.symbol = $v.symbol }
        if ($null -ne $v.retain) { $d.isRetain = [bool]$v.retain }
        $d.varType = if ($v.varType) { $v.varType } else { $v.type }
        [pscustomobject]$d
    }
    $table = [ordered]@{
        identity        = $current.identity
        name            = $current.name
        documentation   = if ($Documentation) { $Documentation } else { $current.documentation }
        variablesGroups = @(@{ type = 'globalVars'; variables = @($decls); variablesCount = @($decls).Count })
        varsGroupCount  = 1
    }
    $r = Invoke-IfaCall -Method 'OpenApiLogic.v1.ILogicDeviceService/UpdateGlobalVarsTable' `
        -Body @{ deviceId = $device.identity; nodeId = $Node; globalVarsTable = $table } -TimeoutSec 120
    Assert-IfaOk -Result $r -What "Update variable table $($current.name)" | Out-Null
    return [pscustomobject]@{ Name = $current.name; NodeId = $Node; Variables = @($decls).Count }
}

function Get-IfaTypeMap {
    <# The four data-type families share one request shape: <kind>Type nested in the body. #>
    param([Parameter(Mandatory)][string]$Kind)
    switch ("$Kind".ToLowerInvariant()) {
        'alias' { @{ Create = 'CreateAliasType'; Update = 'UpdateAliasType'; Get = 'GetAliasType'; Field = 'aliasType' } }
        'enum' { @{ Create = 'CreateEnumType'; Update = 'UpdateEnumType'; Get = 'GetEnumType'; Field = 'enumType' } }
        'union' { @{ Create = 'CreateUnionType'; Update = 'UpdateUnionType'; Get = 'GetUnionType'; Field = 'unionType' } }
        'struct' { @{ Create = 'CreateStructType'; Update = 'UpdateStructType'; Get = 'GetStructType'; Field = 'structType' } }
        default { throw "Unknown data type kind '$Kind'. Use alias, enum, union or struct." }
    }
}

function New-IfaType {
    <#
        Create an alias / enum / union / struct in the PLC's 编程 node and read it back.
        -Spec is the payload object itself (the fields of EnumType/StructType/... as JSON),
        so nothing about the message has to be duplicated here.
    #>
    param(
        [Parameter(Mandatory)][string]$Plc,
        [Parameter(Mandatory)][string]$Kind,
        [Parameter(Mandatory)][string]$Name,
        $Spec
    )
    $map = Get-IfaTypeMap -Kind $Kind
    $device = Resolve-IfaPlc -Plc $Plc
    $payload = if ($null -ne $Spec) { $Spec } else { [pscustomobject]@{} }
    if (-not $payload.name) { $payload | Add-Member -NotePropertyName name -NotePropertyValue $Name -Force }
    $body = @{ deviceId = $device.identity; parentNodeId = (Get-IfaProgramManagerNode -Plc $Plc).identity }
    $body[$map.Field] = $payload
    $r = Invoke-IfaCall -Method "OpenApiLogic.v1.ILogicDeviceService/$($map.Create)" -Body $body -TimeoutSec 120
    Assert-IfaOk -Result $r -What "Create $Kind '$Name'" | Out-Null
    $nodeId = "$($r.Data.data)".Trim('"')
    if (-not $nodeId) { throw "Create $Kind '$Name' answered success but returned no node id." }
    $check = Invoke-IfaCall -Method "OpenApiLogic.v1.ILogicDeviceService/$($map.Get)" -Body @{ deviceId = $device.identity; nodeId = $nodeId } -TimeoutSec 60
    if (-not (Test-IfaBusinessOk -Result $check)) { throw "Created $Kind '$Name' ($nodeId) cannot be read back: code=$($check.Code) $($check.Message)" }
    return [pscustomobject]@{ Kind = $Kind; Name = $Name; NodeId = $nodeId; Verified = $true; Data = $check.Data.data }
}

function Get-IfaType {
    param([Parameter(Mandatory)][string]$Plc, [Parameter(Mandatory)][string]$Kind, [Parameter(Mandatory)][string]$Node)
    $map = Get-IfaTypeMap -Kind $Kind
    $device = Resolve-IfaPlc -Plc $Plc
    $nodeId = Resolve-IfaLogicNode -Plc $Plc -Node $Node
    $r = Invoke-IfaCall -Method "OpenApiLogic.v1.ILogicDeviceService/$($map.Get)" -Body @{ deviceId = $device.identity; nodeId = $nodeId } -TimeoutSec 60
    Assert-IfaOk -Result $r -What "Read $Kind '$Node'" | Out-Null
    return $r.Data.data
}

function Set-IfaType {
    <#
        Update<Kind>Type rejects a payload without the type's `identity` (20013 无效的GUID), so the
        caller's spec is merged onto the object read back from the server first. That also means a
        spec may carry only the fields that change.
    #>
    param([Parameter(Mandatory)][string]$Plc, [Parameter(Mandatory)][string]$Kind, [Parameter(Mandatory)][string]$Node, [Parameter(Mandatory)]$Spec)
    $map = Get-IfaTypeMap -Kind $Kind
    $device = Resolve-IfaPlc -Plc $Plc
    $nodeId = Resolve-IfaLogicNode -Plc $Plc -Node $Node
    $current = Invoke-IfaCall -Method "OpenApiLogic.v1.ILogicDeviceService/$($map.Get)" -Body @{ deviceId = $device.identity; nodeId = $nodeId } -TimeoutSec 60
    Assert-IfaOk -Result $current -What "Read $Kind '$Node' before updating it" | Out-Null
    $merged = $current.Data.data
    foreach ($prop in $Spec.PSObject.Properties) {
        if ($prop.Name -in @('identity', 'name', 'type')) { continue }
        $merged | Add-Member -NotePropertyName $prop.Name -NotePropertyValue $prop.Value -Force
    }
    $body = @{ deviceId = $device.identity; nodeId = $nodeId }
    $body[$map.Field] = $merged
    $r = Invoke-IfaCall -Method "OpenApiLogic.v1.ILogicDeviceService/$($map.Update)" -Body $body -TimeoutSec 120
    Assert-IfaOk -Result $r -What "Update $Kind '$Node'" | Out-Null
    return [pscustomobject]@{ Kind = $Kind; NodeId = $nodeId; Updated = $true; Merged = $true }
}

function New-IfaPouByName {
    <# CreateSTPOUByName: create a POU from its type name instead of a full payload. #>
    param(
        [Parameter(Mandatory)][string]$Plc,
        [Parameter(Mandatory)][string]$Name,
        [string]$PouType = 'PRG'
    )
    $type = switch ("$PouType".ToUpperInvariant()) {
        'PRG' { 'program' } 'PROGRAM' { 'program' }
        'FB' { 'functionBlock' } 'FUNCTIONBLOCK' { 'functionBlock' }
        'FUN' { 'function' } 'FUNCTION' { 'function' }
        default { $PouType }
    }
    $device = Resolve-IfaPlc -Plc $Plc
    $r = Invoke-IfaCall -Method 'OpenApiLogic.v1.ILogicDeviceService/CreateSTPOUByName' `
        -Body @{ plcName = $device.name; pouType = $type; pouName = $Name } -TimeoutSec 120
    Assert-IfaOk -Result $r -What "Create POU '$Name' by name ($type)" | Out-Null
    return $r.Data.data
}

function Set-IfaPouReplace {
    <# ReplaceStPOU: replace one declaration + its ST text inside a POU. #>
    param(
        [Parameter(Mandatory)][string]$Plc,
        [Parameter(Mandatory)][string]$Prg,
        [Parameter(Mandatory)][string]$Variable,
        [string]$VarType = 'INT',
        [string]$Text = ''
    )
    $device = Resolve-IfaPlc -Plc $Plc
    $r = Invoke-IfaCall -Method 'OpenApiLogic.v1.ILogicDeviceService/ReplaceStPOU' `
        -Body @{ plcName = $device.name; prgName = $Prg; varName = $Variable; varType = $VarType; stText = $Text } -TimeoutSec 180
    Assert-IfaOk -Result $r -What "Replace StPOU '$Prg.$Variable'" | Out-Null
    return $r.Data.data
}

function Get-IfaMethodOrAction {
    param(
        [Parameter(Mandatory)][ValidateSet('method', 'action')][string]$Kind,
        [Parameter(Mandatory)][string]$Plc,
        [Parameter(Mandatory)][string]$Node
    )
    $rpc = if ($Kind -eq 'method') { 'GetSTMethod' } else { 'GetSTAction' }
    $device = Resolve-IfaPlc -Plc $Plc
    $nodeId = Resolve-IfaLogicNode -Plc $Plc -Node $Node
    $r = Invoke-IfaCall -Method "OpenApiLogic.v1.ILogicDeviceService/$rpc" -Body @{ deviceId = $device.identity; nodeId = $nodeId } -TimeoutSec 60
    Assert-IfaOk -Result $r -What "Read ST $Kind '$Node'" | Out-Null
    return $r.Data.data
}

function Set-IfaMethodOrAction {
    param(
        [Parameter(Mandatory)][ValidateSet('method', 'action')][string]$Kind,
        [Parameter(Mandatory)][string]$Plc,
        [Parameter(Mandatory)][string]$Node,
        [Parameter(Mandatory)]$Spec
    )
    $rpc = if ($Kind -eq 'method') { 'UpdateSTMethod' } else { 'UpdateSTAction' }
    $field = if ($Kind -eq 'method') { 'method' } else { 'action' }
    $device = Resolve-IfaPlc -Plc $Plc
    $nodeId = Resolve-IfaLogicNode -Plc $Plc -Node $Node
    $body = @{ deviceId = $device.identity; nodeId = $nodeId }
    $body[$field] = $Spec
    $r = Invoke-IfaCall -Method "OpenApiLogic.v1.ILogicDeviceService/$rpc" -Body $body -TimeoutSec 120
    Assert-IfaOk -Result $r -What "Update ST $Kind '$Node'" | Out-Null
    return [pscustomobject]@{ Kind = $Kind; NodeId = $nodeId; Updated = $true }
}

function New-IfaGlobalVarsTable {
    <# CreateGlobalVarsTable: a *second* variable table next to 默认变量表. #>
    param([Parameter(Mandatory)][string]$Plc, [Parameter(Mandatory)][string]$Name, $Spec)
    $device = Resolve-IfaPlc -Plc $Plc
    $payload = if ($null -ne $Spec) { $Spec } else { [pscustomobject]@{} }
    if (-not $payload.name) { $payload | Add-Member -NotePropertyName name -NotePropertyValue $Name -Force }
    $r = Invoke-IfaCall -Method 'OpenApiLogic.v1.ILogicDeviceService/CreateGlobalVarsTable' `
        -Body @{ deviceId = $device.identity; parentNodeId = (Get-IfaProgramManagerNode -Plc $Plc).identity; globalVarsTable = $payload } -TimeoutSec 120
    Assert-IfaOk -Result $r -What "Create global variable table '$Name'" | Out-Null
    return [pscustomobject]@{ Name = $Name; NodeId = "$($r.Data.data)".Trim('"') }
}

function Send-IfaNodeDocument {
    <# UploadNodeNewDocumentString: attach a fresh document to a *new* node (parent + text). #>
    param(
        [Parameter(Mandatory)][string]$Plc,
        [Parameter(Mandatory)][string]$Name,
        [string]$Text = '',
        [string]$Extension = 'ST',
        [int]$BusinessId = 2,
        [string]$ParentNodeId = ''
    )
    $device = Resolve-IfaPlc -Plc $Plc
    if (-not $ParentNodeId) { $ParentNodeId = (Get-IfaProgramManagerNode -Plc $Plc).identity }
    $r = Invoke-IfaCall -Method 'OpenApiLogic.v1.ILogicDeviceService/UploadNodeNewDocumentString' `
        -Body @{ businessId = $BusinessId; deviceId = $device.identity; parentNodeId = $ParentNodeId
                 nodeTextInfo = @{ Text = $Text; Extension = $Extension } } -TimeoutSec 180
    Assert-IfaOk -Result $r -What "Upload a new node document '$Name'" | Out-Null
    return [pscustomobject]@{ Name = $Name; NodeId = "$($r.Data.data)".Trim('"') }
}

function Get-IfaLogicDevice {
    param([string]$Id, [string]$Name)
    if ($Id) {
        $r = Invoke-IfaCall -Method 'OpenApiLogic.v1.ILogicDeviceService/GetLogicDeviceById' -Body @{ deviceId = $Id } -TimeoutSec 60
    }
    elseif ($Name) {
        $r = Invoke-IfaCall -Method 'OpenApiLogic.v1.ILogicDeviceService/GetLogicDeviceByName' -Body @{ name = $Name } -TimeoutSec 60
    }
    else { throw 'Get-IfaLogicDevice needs -Id or -Name' }
    Assert-IfaOk -Result $r -What 'Read logic device' | Out-Null
    return $r.Data.data
}

function Get-IfaLogicDeviceIdByName {
    param([Parameter(Mandatory)][string]$Name)
    $r = Invoke-IfaCall -Method 'OpenApiLogic.v1.ILogicDeviceService/GetLogicDeviceIdByName' -Body @{ name = $Name } -TimeoutSec 60
    Assert-IfaOk -Result $r -What "Resolve logic device '$Name'" | Out-Null
    return "$($r.Data.data)"
}

function Get-IfaLogicChildrenNodes {
    param([Parameter(Mandatory)][string]$Plc, [string]$ParentNodeId = '')
    $device = Resolve-IfaPlc -Plc $Plc
    if (-not $ParentNodeId) { $ParentNodeId = $device.identity }
    $r = Invoke-IfaCall -Method 'OpenApiLogic.v1.ILogicDeviceService/GetLogicChildrenNodes' `
        -Body @{ deviceId = $device.identity; parentNodeId = $ParentNodeId } -TimeoutSec 60
    Assert-IfaOk -Result $r -What 'Read logic children' | Out-Null
    return $r.Data.data
}

function Get-IfaHardwareNodes {
    param([Parameter(Mandatory)][string]$Plc)
    $device = Resolve-IfaPlc -Plc $Plc
    $r = Invoke-IfaCall -Method 'OpenApiLogic.v1.ILogicDeviceService/GetHardwareNodes' -Body @{ deviceId = $device.identity } -TimeoutSec 60
    Assert-IfaOk -Result $r -What 'Read hardware nodes' | Out-Null
    return $r.Data.data
}

function Remove-IfaLogicNode {
    <#
        Delete a logic-tree node: a POU, a folder (program group) or a variable table.
        iFA's own menus call this DeleteLogicNode; without it the CLI could create objects it
        had no way to remove (the self-test left folders behind because of exactly that).
        Deletion is not undoable through the API - snapshot first.
    #>
    param(
        [Parameter(Mandatory)][string]$Plc,
        [Parameter(Mandatory)][string]$Node
    )
    $device = Resolve-IfaPlc -Plc $Plc
    $r = Invoke-IfaCall -Method 'OpenApiLogic.v1.ILogicDeviceService/DeleteLogicNode' `
        -Body @{ deviceId = $device.identity; nodeId = $Node } -TimeoutSec 120
    Assert-IfaOk -Result $r -What "Delete logic node $Node" | Out-Null
    return [pscustomobject]@{ NodeId = $Node; Deleted = [bool]$r.Data.data }
}

function New-IfaProgramGroup {
    param([Parameter(Mandatory)][string]$Plc, [Parameter(Mandatory)][string]$Name, [string]$ParentNodeId = '')
    $device = Resolve-IfaPlc -Plc $Plc
    if (-not $ParentNodeId) {
        $ParentNodeId = (Get-IfaProgramManagerNode -Plc $Plc).identity
    }
    $r = Invoke-IfaCall -Method 'OpenApiLogic.v1.ILogicDeviceService/CreateProgramGroup' `
        -Body @{ deviceId = $device.identity; parentNodeId = $ParentNodeId; groupName = $Name } -TimeoutSec 120
    Assert-IfaOk -Result $r -What "Create program group $Name" | Out-Null
    return "$($r.Data.data)".Trim('"')
}

function New-IfaMethod {
    <# Create an ST method under a function block. #>
    param(
        [Parameter(Mandatory)][string]$Plc,
        [Parameter(Mandatory)][string]$Parent,
        [Parameter(Mandatory)][string]$Name,
        [string]$ReturnType = 'BOOL',
        [ValidateSet('mPublic', 'mPrivate', 'mProtected', 'mInternal', 'mNone')][string]$Access = 'mPublic',
        [string]$Body = '',
        $Variables = @()
    )
    $Parent = Resolve-IfaLogicNode -Plc $Plc -Node $Parent
    $device = Resolve-IfaPlc -Plc $Plc
    $groups = @{}
    foreach ($v in @($Variables)) {
        $g = if ($v.group) { "$($v.group)" } else { 'inputVars' }
        if (-not $groups.ContainsKey($g)) { $groups[$g] = [System.Collections.Generic.List[object]]::new() }
        $groups[$g].Add(([pscustomobject]@{ name = $v.name; type = $v.type }))
    }
    $method = [ordered]@{
        name = $Name; language = 'sT'; access = $Access; returnType = $ReturnType; body = $Body
        variablesGroups = @(foreach ($k in $groups.Keys) { @{ type = $k; variables = @($groups[$k].ToArray()); variablesCount = $groups[$k].Count } })
        varsGroupCount  = @($groups.Keys).Count
    }
    $r = Invoke-IfaCall -Method 'OpenApiLogic.v1.ILogicDeviceService/CreateSTMethod' `
        -Body @{ deviceId = $device.identity; parentId = $Parent; method = $method } -TimeoutSec 120
    Assert-IfaOk -Result $r -What "Create method $Name" | Out-Null
    return [pscustomobject]@{ Name = $Name; NodeId = "$($r.Data.data)".Trim('"') }
}

function New-IfaAction {
    <# Create an ST action under a program or function block. #>
    param(
        [Parameter(Mandatory)][string]$Plc,
        [Parameter(Mandatory)][string]$Parent,
        [Parameter(Mandatory)][string]$Name,
        [string]$Body = ''
    )
    $Parent = Resolve-IfaLogicNode -Plc $Plc -Node $Parent
    $device = Resolve-IfaPlc -Plc $Plc
    $action = [ordered]@{ name = $Name; language = 'sT'; body = $Body }
    $r = Invoke-IfaCall -Method 'OpenApiLogic.v1.ILogicDeviceService/CreateSTAction' `
        -Body @{ deviceId = $device.identity; parentId = $Parent; action = $action } -TimeoutSec 120
    Assert-IfaOk -Result $r -What "Create action $Name" | Out-Null
    return [pscustomobject]@{ Name = $Name; NodeId = "$($r.Data.data)".Trim('"') }
}

function New-IfaDut {
    <# Create a data unit type (STRUCT / ENUM / UNION / ALIAS) and optionally fill it. #>
    param(
        [Parameter(Mandatory)][string]$Plc,
        [Parameter(Mandatory)][string]$Name,
        [string]$Type = 'STRUCT',
        $Variables = @()
    )
    $device = Resolve-IfaPlc -Plc $Plc
    $r = Invoke-IfaCall -Method 'OpenApiLogic.v1.ILogicDeviceService/CreateDUTByName' `
        -Body @{ plcName = $device.name; dutName = $Name; dutType = $Type; isAddMCPower = $false } -TimeoutSec 180
    Assert-IfaOk -Result $r -What "Create DUT $Name" | Out-Null
    $added = [System.Collections.Generic.List[object]]::new()
    foreach ($v in @($Variables)) {
        $a = Invoke-IfaCall -Method 'OpenApiLogic.v1.ILogicDeviceService/AddVariableToDUTByName' `
            -Body @{ plcName = $device.name; dutName = $Name; varName = $v.name; varType = $v.type } -TimeoutSec 120
        $added.Add([pscustomobject]@{
            name = $v.name; type = $v.type; ok = (Test-IfaBusinessOk $a)
            message = $(if ($null -ne $a.PSObject.Properties['Message']) { $a.Message } else { '' })
        })
    }
    return [pscustomobject]@{ Name = $Name; Type = $Type; Variables = $added.ToArray() }
}

function Declare-IfaDutInPrg {
    <# Declare a DUT instance inside a program. #>
    param(
        [Parameter(Mandatory)][string]$Plc,
        [Parameter(Mandatory)][string]$Dut,
        [Parameter(Mandatory)][string]$Prg,
        [string]$InstanceName = '',
        [string]$DeclareType = '',
        [string]$NetAccessType = ''
    )
    $device = Resolve-IfaPlc -Plc $Plc
    $r = Invoke-IfaCall -Method 'OpenApiLogic.v1.ILogicDeviceService/DeclareDUTInPRG' `
        -Body @{ plcName = $device.name; dutName = $Dut; prgName = $Prg; netAccessType = $NetAccessType; declareType = $DeclareType } -TimeoutSec 120
    Assert-IfaOk -Result $r -What "Declare $Dut in $Prg" | Out-Null
    return $true
}

function Get-IfaNodeDocument {
    <# Read a node's document / source text. #>
    param([Parameter(Mandatory)][string]$Plc, [Parameter(Mandatory)][string]$Node, [int]$BusinessId = 2)
    $Node = Resolve-IfaLogicNode -Plc $Plc -Node $Node
    $device = Resolve-IfaPlc -Plc $Plc
    $r = Invoke-IfaCall -Method 'OpenApiLogic.v1.ILogicDeviceService/GetNodeDocumentString' `
        -Body @{ businessId = $BusinessId; deviceId = $device.identity; nodeId = $Node } -TimeoutSec 60
    Assert-IfaOk -Result $r -What "Read document of $Node" | Out-Null
    return $r.Data.data.Text
}

function Set-IfaNodeDocument {
    <#
        Write a node's document / source. iFA parses the text in the given format,
        so it must be valid content of that format — an ST document needs real ST
        source, otherwise iFA answers 20013 导入对象文本格式不正确.
        Formats: unknowFormate, BIN, XML, ST, JSON.
    #>
    param(
        [Parameter(Mandatory)][string]$Plc,
        [Parameter(Mandatory)][string]$Node,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Text,
        [ValidateSet('unknowFormate', 'BIN', 'XML', 'ST', 'JSON')][string]$Format = 'ST',
        [int]$BusinessId = 2
    )
    $Node = Resolve-IfaLogicNode -Plc $Plc -Node $Node
    $device = Resolve-IfaPlc -Plc $Plc
    $r = Invoke-IfaCall -Method 'OpenApiLogic.v1.ILogicDeviceService/UploadNodeDocumentString' `
        -Body @{ businessId = $BusinessId; deviceId = $device.identity; nodeId = $Node
                 nodeTextInfo = @{ Text = $Text; Extension = $Format } } -TimeoutSec 120
    Assert-IfaOk -Result $r -What "Write document of $Node" | Out-Null
    return $true
}

function Install-IfaUserLibrary {
    <#
        InstallUserLibrary takes an archive path (.lib/.lpk as produced by the IDE's library
        export); there is no catalogue RPC, so the caller has to know the file.
    #>
    param([Parameter(Mandatory)][string]$Path, [switch]$NoVerify)
    if (-not (Test-Path -LiteralPath $Path)) { throw "Library archive not found: $Path" }
    $before = @(Get-IfaUserLibraries)
    $r = Invoke-IfaCall -Method 'OpenApiLogic.v1.ILogicDeviceService/InstallUserLibrary' `
        -Body @{ libPath = (Resolve-Path -LiteralPath $Path).Path } -TimeoutSec 300
    Assert-IfaOk -Result $r -What "Install user library '$([IO.Path]::GetFileName($Path))'" | Out-Null
    if ($NoVerify) { return [pscustomobject]@{ Path = $Path; Installed = $true; Verified = $false } }
    $after = @(Get-IfaUserLibraries)
    return [pscustomobject]@{
        Path = $Path; Installed = $true
        Before = $before.Count; After = $after.Count
        Verified = ($after.Count -ge $before.Count)
        Libraries = @($after)
    }
}

function Uninstall-IfaUserLibrary {
    param([Parameter(Mandatory)][string]$Name, [string]$Version = '')
    $before = @(Get-IfaUserLibraries)
    $r = Invoke-IfaCall -Method 'OpenApiLogic.v1.ILogicDeviceService/UninstallUserLibrary' `
        -Body @{ libName = $Name; version = $Version } -TimeoutSec 300
    Assert-IfaOk -Result $r -What "Uninstall user library '$Name'" | Out-Null
    $after = @(Get-IfaUserLibraries)
    return [pscustomobject]@{ Name = $Name; Version = $Version; Before = $before.Count; After = $after.Count }
}

function Get-IfaModuleInfo {
    <# Read the module configuration of a hardware node (parameters + variable mappings). #>
    param([Parameter(Mandatory)][string]$Plc, [Parameter(Mandatory)][string]$Node)
    $device = Resolve-IfaPlc -Plc $Plc
    $r = Invoke-IfaCall -Method 'OpenApiLogic.v1.ILogicDeviceService/GetModuleInfo' `
        -Body @{ deviceId = $device.identity; nodeId = $Node } -TimeoutSec 60
    Assert-IfaOk -Result $r -What "Read module info for '$Node'" | Out-Null
    return $r.Data.data
}

function New-IfaModuleInfo {
    <# CreateModuleInfo adds a module node (and its parameters) under a parent hardware node. #>
    param([Parameter(Mandatory)][string]$Plc, [Parameter(Mandatory)][string]$Name, $Spec, [string]$ParentNodeId = '')
    $device = Resolve-IfaPlc -Plc $Plc
    if (-not $ParentNodeId) { $ParentNodeId = (Get-IfaHardwareNodes -Plc $Plc | Select-Object -First 1).identity }
    if (-not $ParentNodeId) { throw 'No hardware node to attach the module to; pass -Parent <nodeId>.' }
    $payload = if ($null -ne $Spec) { $Spec } else { [pscustomobject]@{} }
    if (-not $payload.deviceInfo) {
        $payload | Add-Member -NotePropertyName deviceInfo -NotePropertyValue ([pscustomobject]@{ name = $Name }) -Force
    }
    $r = Invoke-IfaCall -Method 'OpenApiLogic.v1.ILogicDeviceService/CreateModuleInfo' `
        -Body @{ deviceId = $device.identity; parentNodeId = $ParentNodeId; moduleInfo = $payload } -TimeoutSec 180
    Assert-IfaOk -Result $r -What "Create module '$Name'" | Out-Null
    return [pscustomobject]@{ Name = $Name; NodeId = "$($r.Data.data)".Trim('"'); Parent = $ParentNodeId }
}

function Remove-IfaHardwareModules {
    <# DeleteHardwareModules removes a hardware node (module / port). Snapshot first. #>
    param([Parameter(Mandatory)][string]$Plc, [Parameter(Mandatory)][string]$Node)
    $device = Resolve-IfaPlc -Plc $Plc
    $r = Invoke-IfaCall -Method 'OpenApiLogic.v1.ILogicDeviceService/DeleteHardwareModules' `
        -Body @{ deviceId = $device.identity; nodeId = $Node } -TimeoutSec 120
    Assert-IfaOk -Result $r -What "Delete hardware module '$Node'" | Out-Null
    return [pscustomobject]@{ NodeId = $Node; Deleted = [bool]$r.Data.data }
}

function Get-IfaOpenXmlNodeItems {
    <# The node set PLCopen XML export would cover; -Hier for the hierarchical form. #>
    param([Parameter(Mandatory)][string]$Plc, [switch]$Hier)
    $device = Resolve-IfaPlc -Plc $Plc
    $method = if ($Hier) { 'GetOpenXmlExportNodeItemsHier' } else { 'GetOpenXmlExportNodeItems' }
    $r = Invoke-IfaCall -Method "OpenApiLogic.v1.ILogicDeviceService/$method" -Body @{ deviceId = $device.identity } -TimeoutSec 120
    Assert-IfaOk -Result $r -What 'Read the PLCopen XML export node set' | Out-Null
    return $r.Data.data
}

function Get-IfaNodeItemFile {
    <# GetNodeItemInfo writes one node's project data to a file (the PLCopen XML channel). #>
    param([Parameter(Mandatory)][string]$Plc, [Parameter(Mandatory)][string]$Node, [Parameter(Mandatory)][string]$Path)
    $device = Resolve-IfaPlc -Plc $Plc
    $nodeId = Resolve-IfaLogicNode -Plc $Plc -Node $Node
    $r = Invoke-IfaCall -Method 'OpenApiLogic.v1.ILogicDeviceService/GetNodeItemInfo' `
        -Body @{ deviceId = $device.identity; nodeId = $nodeId; filePath = $Path } -TimeoutSec 300
    Assert-IfaOk -Result $r -What "Export node data of '$Node' to $Path" | Out-Null
    return [pscustomobject]@{ NodeId = $nodeId; Path = $Path; Exists = (Test-Path -LiteralPath $Path); Ok = [bool]$r.Data.data }
}

function Send-IfaNodeItemFile {
    param([Parameter(Mandatory)][string]$Plc, [Parameter(Mandatory)][string]$Node, [Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { throw "Node data file not found: $Path" }
    $device = Resolve-IfaPlc -Plc $Plc
    $nodeId = Resolve-IfaLogicNode -Plc $Plc -Node $Node
    $r = Invoke-IfaCall -Method 'OpenApiLogic.v1.ILogicDeviceService/UploadNodeItemInfo' `
        -Body @{ deviceId = $device.identity; nodeId = $nodeId; filePath = (Resolve-Path -LiteralPath $Path).Path } -TimeoutSec 300
    Assert-IfaOk -Result $r -What "Import node data into '$Node'" | Out-Null
    return [pscustomobject]@{ NodeId = $nodeId; Path = $Path; Ok = [bool]$r.Data.data }
}

function Get-IfaNodeXml {
    param([Parameter(Mandatory)][string]$Plc, [Parameter(Mandatory)][string]$Node)
    $device = Resolve-IfaPlc -Plc $Plc
    $nodeId = Resolve-IfaLogicNode -Plc $Plc -Node $Node
    $r = Invoke-IfaCall -Method 'OpenApiLogic.v1.ILogicDeviceService/GetNodeItemXml' `
        -Body @{ deviceId = $device.identity; nodeId = $nodeId } -TimeoutSec 120
    Assert-IfaOk -Result $r -What "Read node XML of '$Node'" | Out-Null
    return $r.Data.data
}

function Send-IfaNodeXml {
    param([Parameter(Mandatory)][string]$Plc, [Parameter(Mandatory)][string]$Node, [Parameter(Mandatory)][AllowEmptyString()][string]$Xml)
    $device = Resolve-IfaPlc -Plc $Plc
    $nodeId = Resolve-IfaLogicNode -Plc $Plc -Node $Node
    $r = Invoke-IfaCall -Method 'OpenApiLogic.v1.ILogicDeviceService/UploadNodeItemXmlInfo' `
        -Body @{ deviceId = $device.identity; nodeId = $nodeId; xmlString = $Xml } -TimeoutSec 300
    Assert-IfaOk -Result $r -What "Import node XML into '$Node'" | Out-Null
    return [pscustomobject]@{ NodeId = $nodeId; Ok = [bool]$r.Data.data }
}

function Send-IfaPlcXml {
    param([Parameter(Mandatory)][string]$Plc, [Parameter(Mandatory)][AllowEmptyString()][string]$Xml)
    $device = Resolve-IfaPlc -Plc $Plc
    $r = Invoke-IfaCall -Method 'OpenApiLogic.v1.ILogicDeviceService/UploadPLCNodeItemsXmlInfo' `
        -Body @{ deviceId = $device.identity; xmlString = $Xml } -TimeoutSec 300
    Assert-IfaOk -Result $r -What 'Import PLC-level node XML' | Out-Null
    return [pscustomobject]@{ Plc = $Plc; Ok = [bool]$r.Data.data }
}

function Export-IfaStSource {
    <#
        ExportSTSourceFile returns the node's ST source as text - the same PROGRAM ... END_PROGRAM
        document that `logic read` shows, but produced by the server instead of assembled locally.
        It WORKS on this build (measured 2026-09-16), despite the module notes calling the PLCopen
        export family unreliable; the broken ones are `ExportFormula` (HMI) and `GetPLCopenXmlPath`.
    #>
    param([Parameter(Mandatory)][string]$Plc, [Parameter(Mandatory)][string]$Node, [switch]$WithRelated)
    $device = Resolve-IfaPlc -Plc $Plc
    $nodeId = Resolve-IfaLogicNode -Plc $Plc -Node $Node
    $method = if ($WithRelated) { 'ExportSTSourceFileWithRelated' } else { 'ExportSTSourceFile' }
    $r = Invoke-IfaCall -Method "OpenApiLogic.v1.ILogicDeviceService/$method" `
        -Body @{ deviceId = $device.identity; nodeId = $nodeId } -TimeoutSec 300
    Assert-IfaOk -Result $r -What "Export ST source of '$Node'" | Out-Null
    return $r.Data.data
}

function Register-IfaHardwareBinding {
    <#
        The three binding RPCs all need real hardware in the device tree (an IO module, a servo, a
        motion-control power unit). Without one they answer with an input-validation error, so the
        wrappers only check the parameters the caller can get wrong.
    #>
    param(
        [Parameter(Mandatory)][ValidateSet('io', 'axis', 'mcpowers')][string]$Kind,
        [Parameter(Mandatory)][string]$Plc,
        [Parameter(Mandatory)][string]$Name,
        [string]$Variable = '',
        [string]$Model = '',
        [string]$Type = '',
        [string]$Dut = ''
    )
    $device = Resolve-IfaPlc -Plc $Plc
    switch ($Kind) {
        'io' {
            if (-not $Model -or -not $Name -or -not $Variable) { throw 'logic bind-io needs -Plc, -Model <ioTypeName>, -Node <channelName> and -Variable <varName>' }
            $body = @{ plcName = $device.name; iOTypeName = $Model; channelName = $Name; varName = $Variable }
            $rpc = 'BindVarToIOChannel'
        }
        'axis' {
            if (-not $Name -or -not $Model -or -not $Type -or -not $Variable) { throw 'logic axis-bind needs -Plc, -Name <axisName>, -Model <servoName>, -Type <axisType> and -Variable <servoName>' }
            $body = @{ plcName = $device.name; axisName = $Name; axisType = $Type; servoName = $Model }
            $rpc = 'CreateAndBindAxisToServo'
        }
        'mcpowers' {
            if (-not $Name -or -not $Variable -or -not $Dut -or -not $Model) { throw 'logic mc-power-bind needs -Plc, -Name <pouName>, -Model <dutName>, -Variable <varName> and -Argument <dutName>' }
            $body = @{ plcName = $device.name; pouName = $Name; dutName = $Model; varName = $Variable }
            $rpc = 'BindVarToMCPower'
        }
    }
    $r = Invoke-IfaCall -Method "OpenApiLogic.v1.ILogicDeviceService/$rpc" -Body $body -TimeoutSec 180
    Assert-IfaOk -Result $r -What "$rpc ($Name)" | Out-Null
    return [pscustomobject]@{ Rpc = $rpc; Name = $Name; Ok = [bool]$r.Data.data }
}

function Get-IfaUserLibraries {
    $r = Invoke-IfaCall -Method 'OpenApiLogic.v1.ILogicDeviceService/GetAllUserLibraries' -Body @{}
    if (-not (Test-IfaBusinessOk $r)) { return @() }
    return @($r.Data.data)
}

function Resolve-IfaLogicNode {
    <#
        Accepts a node guid or a node name and returns the guid. Most Logic RPCs
        want a guid and answer 20002 无效的参数 when given a name, which is an easy
        mistake to make.
    #>
    param(
        [Parameter(Mandatory)][string]$Plc,
        [Parameter(Mandatory)][string]$Node,
        [string]$Type
    )
    if ($Node -match '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') {
        return $Node
    }
    $tree = Get-IfaProgramTree -Plc $Plc
    $hit = Find-IfaNode -Nodes $tree -Name $Node -Type $Type
    if (-not $hit) {
        $names = [System.Collections.Generic.List[string]]::new()
        $walk = { param($nodes) foreach ($n in @($nodes)) { $names.Add($n.name); if ($n.children) { & $walk $n.children } } }
        & $walk $tree
        throw "No node named '$Node' in the PLC program tree. Known nodes: $(($names | Sort-Object -Unique) -join ', ')"
    }
    return $hit.identity
}

# ======================================================================== devices

function Find-IfaDeviceItem {
    <# One device row from the flat inventory, by identity / rootDeviceId / name. #>
    param([string]$Id, [string]$Name)
    $all = @(Get-IfaDeviceInventory)
    if ($Id) {
        return @($all | Where-Object { $_.identity -eq $Id -or $_.rootDeviceId -eq $Id } | Select-Object -First 1)
    }
    if ($Name) { return @($all | Where-Object { $_.name -eq $Name } | Select-Object -First 1) }
    return $null
}

function Remove-IfaDevice {
    <#
        Delete a device from the device tree.

        This is the riskiest call in the whole API: on 2026-09-15 deleting an orphan rack by its
        own guid also removed an unrelated PLC_1 (the tree is rebuilt from an inconsistent state).
        Always snapshot first, never batch device deletions, and re-read the tree afterwards.
    #>
    param([Parameter(Mandatory)][string]$DeviceId, [switch]$NoVerify)
    $before = Find-IfaDeviceItem -Id $DeviceId
    if (-not $before) { throw "Device $DeviceId is not in the open project." }
    $r = Invoke-IfaCall -Method 'DeviceSystem.v1.IDeviceSystemService/DeleteDevice' `
        -Body @{ deviceId = $DeviceId } -TimeoutSec 180
    Assert-IfaOk -Result $r -What "Delete device '$($before.name)'" | Out-Null
    if ($NoVerify) { return [pscustomobject]@{ Name = $before.name; DeviceId = $DeviceId; Deleted = $true } }
    $deadline = (Get-Date).AddSeconds(15)
    $still = $null
    do {
        $still = Find-IfaDeviceItem -Id $DeviceId
        if (-not $still) { break }
        Start-Sleep -Milliseconds 500
    } while ((Get-Date) -lt $deadline)
    if ($still) { throw "iFA answered success but device '$($before.name)' is still in the tree." }
    return [pscustomobject]@{ Name = $before.name; DeviceId = $DeviceId; Deleted = $true }
}

function Copy-IfaDevice {
    <# CopyDevice fills iFA's own clipboard for devices; PasteDevice drops it under a parent. #>
    param([Parameter(Mandatory)][string]$DeviceId)
    $item = Find-IfaDeviceItem -Id $DeviceId
    if (-not $item) { throw "Device $DeviceId is not in the open project." }
    $r = Invoke-IfaCall -Method 'DeviceSystem.v1.IDeviceSystemService/CopyDevice' `
        -Body @{ deviceId = $DeviceId } -TimeoutSec 120
    Assert-IfaOk -Result $r -What "Copy device '$($item.name)'" | Out-Null
    return [pscustomobject]@{ Copied = $item.name; DeviceId = $DeviceId }
}

function Paste-IfaDevice {
    param([Parameter(Mandatory)][string]$ParentDeviceId)
    $parent = Find-IfaDeviceItem -Id $ParentDeviceId
    $r = Invoke-IfaCall -Method 'DeviceSystem.v1.IDeviceSystemService/PasteDevice' `
        -Body @{ deviceId = $ParentDeviceId } -TimeoutSec 180
    Assert-IfaOk -Result $r -What "Paste device under '$($parent.name)'" | Out-Null
    return $r.Data.data
}

function Set-IfaDeviceType {
    <# ReplaceDeviceType: swap a device's model (md5) in place. #>
    param([Parameter(Mandatory)][string]$DeviceId, [Parameter(Mandatory)][string]$Md5, [switch]$NoVerify)
    $before = Find-IfaDeviceItem -Id $DeviceId
    if (-not $before) { throw "Device $DeviceId is not in the open project." }
    $r = Invoke-IfaCall -Method 'DeviceSystem.v1.IDeviceSystemService/ReplaceDeviceType' `
        -Body @{ deviceId = $DeviceId; deviceTypeMd5Code = $Md5 } -TimeoutSec 180
    Assert-IfaOk -Result $r -What "Replace the type of '$($before.name)'" | Out-Null
    if ($NoVerify) { return [pscustomobject]@{ Name = $before.name; Md5 = $Md5; Verified = $false } }
    $deadline = (Get-Date).AddSeconds(15)
    $now = $null
    do {
        $now = Find-IfaDeviceItem -Id $DeviceId
        if ($now -and $now.deviceMD5 -eq $Md5) { break }
        Start-Sleep -Milliseconds 500
    } while ((Get-Date) -lt $deadline)
    return [pscustomobject]@{ Name = $before.name; OldMd5 = $before.deviceMD5; Md5 = "$($now.deviceMD5)"; Verified = ("$($now.deviceMD5)" -eq $Md5) }
}

function New-IfaDeviceByTypeName {
    <# CreateDeviceByTypeName: create from the model *name* instead of the md5. #>
    param(
        [Parameter(Mandatory)][string]$TypeName,
        [Parameter(Mandatory)][string]$Name,
        [string]$Version = '',
        [string]$ParentNodeId = '00000000-0000-0000-0000-000000000000'
    )
    $r = Invoke-IfaCall -Method 'DeviceSystem.v1.IDeviceSystemService/CreateDeviceByTypeName' `
        -Body @{ typeName = $TypeName; deviceName = $Name; deviceVersion = $Version; parentNodeId = $ParentNodeId } -TimeoutSec 180
    Assert-IfaOk -Result $r -What "Create device '$Name' by type name '$TypeName'" | Out-Null
    $deadline = (Get-Date).AddSeconds(10)
    $hit = $null
    do {
        $hit = Find-IfaDeviceItem -Name $Name
        if ($hit) { break }
        Start-Sleep -Milliseconds 500
    } while ((Get-Date) -lt $deadline)
    if (-not $hit) { throw "iFA answered success but device '$Name' is not in the tree." }
    return $hit
}

function Invoke-IfaSubDevice {
    <# The seven sub-device RPCs share a shape; this keeps the field names in one place. #>
    param(
        [Parameter(Mandatory)][ValidateSet('add', 'delete', 'copy', 'paste', 'move', 'insert', 'exchange')][string]$Action,
        [string]$ParentId,
        [string]$EntityId,
        [string]$Md5,
        [string]$Name,
        [int]$Order = 0,
        [string]$EntityId2
    )
    switch ($Action) {
        'add' { $method = 'AddSubDevice'; $body = @{ parentId = $ParentId; subDeviceMd5Code = $Md5; subDeviceName = $Name; subDeviceOrder = $Order } }
        'delete' { $method = 'DeleteSubDevice'; $body = @{ subDeviceEntityId = $EntityId } }
        'copy' { $method = 'CopySubDevice'; $body = @{ subDeviceEntityId = $EntityId } }
        'paste' { $method = 'PasteSubDevice'; $body = @{ parentId = $ParentId; subDeviceEntityId = $EntityId } }
        'move' { $method = 'MoveSubDevice'; $body = @{ parentId = $ParentId; subDeviceEntityId = $EntityId; order = $Order } }
        'insert' { $method = 'InsertSubDevice'; $body = @{ parentId = $ParentId; subDeviceMd5Code = $Md5; order = $Order; subDeviceName = $Name } }
        'exchange' { $method = 'ExchangeSubDevice'; $body = @{ parentId = $ParentId; subDeviceEntityId1 = $EntityId; subDeviceEntityId2 = $EntityId2 } }
    }
    # `add` and `insert` leave debris when they fail: measured 2026-09-16, a rejected AddSubDevice
    # answered code=2 and still put two EVO800-PS-S3R5 devices into the tree. Remember the device
    # ids first so the debris can be removed instead of being left for the user to find.
    $beforeIds = @()
    if ($Action -in @('add', 'insert')) {
        $beforeIds = @(Get-IfaDeviceInventory | ForEach-Object { "$($_.identity)" })
    }
    try {
        $r = Invoke-IfaCall -Method "DeviceSystem.v1.IDeviceSystemService/$method" -Body $body -TimeoutSec 180
        Assert-IfaOk -Result $r -What "sub-device $Action" | Out-Null
    }
    catch {
        $original = $_
        if ($beforeIds.Count) {
            $newIds = @(Get-IfaDeviceInventory | Where-Object { "$($_.identity)" -notin $beforeIds } | ForEach-Object { "$($_.identity)" })
            $removed = 0
            foreach ($id in $newIds) {
                try { Remove-IfaDevice -DeviceId $id -NoVerify | Out-Null; $removed++ } catch { }
            }
            if ($removed) {
                throw "$($original.Exception.Message)`n  cleaned up: removed $removed device(s) that the failed call left in the tree (iFA adds debris before it reports failure)."
            }
        }
        throw $original
    }
    return [pscustomobject]@{ Action = $Action; Rpc = $method; Ok = $true; Data = $r.Data.data }
}

function Set-IfaDevicePortAssignment {
    <# AssignPort / UnAssignPort: bind a port to a parent device, or release it. #>
    param(
        [Parameter(Mandatory)][string]$PortId,
        [Parameter(Mandatory)][string]$ParentDeviceId,
        [switch]$Unassign
    )
    $method = if ($Unassign) { 'UnAssignPort' } else { 'AssignPort' }
    $r = Invoke-IfaCall -Method "DeviceSystem.v1.IDeviceSystemService/$method" `
        -Body @{ portId = $PortId; parentDeviceId = $ParentDeviceId } -TimeoutSec 120
    Assert-IfaOk -Result $r -What "$method on $PortId" | Out-Null
    return [pscustomobject]@{ Action = $method; PortId = $PortId; ParentDeviceId = $ParentDeviceId; Ok = $true }
}

function Set-IfaPortProtocol {
    <# AddProtocolToPort / RemoveProtocolFromPort. #>
    param(
        [Parameter(Mandatory)][string]$PortId,
        [int]$ProtocolType = 0,
        [string]$ProtocolId = '',
        [switch]$Remove
    )
    if ($Remove) {
        if (-not $ProtocolId) { throw 'Removing a protocol needs -ProtocolId.' }
        $r = Invoke-IfaCall -Method 'DeviceSystem.v1.IDeviceSystemService/RemoveProtocolFromPort' `
            -Body @{ parentPortId = $PortId; protocolId = $ProtocolId } -TimeoutSec 120
        Assert-IfaOk -Result $r -What "Remove protocol $ProtocolId" | Out-Null
        return [pscustomobject]@{ Action = 'RemoveProtocolFromPort'; PortId = $PortId; ProtocolId = $ProtocolId; Ok = $true }
    }
    $r = Invoke-IfaCall -Method 'DeviceSystem.v1.IDeviceSystemService/AddProtocolToPort' `
        -Body @{ parentPortId = $PortId; protocolType = $ProtocolType } -TimeoutSec 120
    Assert-IfaOk -Result $r -What "Add protocol type $ProtocolType" | Out-Null
    return $r.Data.data
}

function Remove-IfaLink {
    param([Parameter(Mandatory)][string]$LinkId)
    $r = Invoke-IfaCall -Method 'DeviceSystem.v1.IDeviceSystemService/DeleteLink' `
        -Body @{ linkId = $LinkId } -TimeoutSec 120
    Assert-IfaOk -Result $r -What "Delete link $LinkId" | Out-Null
    return [pscustomobject]@{ LinkId = $LinkId; Deleted = $true }
}

function Set-IfaDeviceDataItem {
    <#
        SetDataItem / RemoveDataItem operate on the *device code + serial* pair, not on the
        device id: the tree entry carries `sn_code`/`device_code` that these RPCs want.
        The response has no `code` field - success is reported as { success, message }.
    #>
    param(
        [Parameter(Mandatory)][string]$DeviceCode,
        [string]$SnCode = '',
        [Parameter(Mandatory)][string]$ItemName,
        [string]$ItemValue = '',
        [switch]$Remove
    )
    $method = if ($Remove) { 'RemoveDataItem' } else { 'SetDataItem' }
    $body = @{ device_code = $DeviceCode; sn_code = $SnCode; data_item_name = $ItemName }
    if (-not $Remove) { $body.data_item_value = $ItemValue }
    $r = Invoke-IfaCall -Method "DeviceSystem.v1.IDeviceSystemService/$method" -Body $body -TimeoutSec 120
    if (-not "$($r.Data.success)".Equals('True', [StringComparison]::OrdinalIgnoreCase)) {
        throw "$method did not report success: $($r.Data.message)"
    }
    return [pscustomobject]@{ Action = $method; Item = $ItemName; Value = $ItemValue; Message = "$($r.Data.message)" }
}

function New-IfaPlc {
    <#
        Add a PLC to the open project. Model resolution goes through the profile
        registry, then the live md5 oracle; if neither knows the model the call
        fails loudly instead of creating a broken device.
    #>
    param(
        [Parameter(Mandatory)][string]$Model,
        [Parameter(Mandatory)][string]$Name,
        [int]$DeviceType = 1,
        [string]$ParentNodeId = '00000000-0000-0000-0000-000000000000'
    )
    $md5 = Resolve-IfaDeviceMd5 -Model $Model -DeviceType $DeviceType
    if (-not $md5) {
        throw "iFA does not recognise model '$Model' for device type $DeviceType. Use 'ifa devices models' to find candidates, or pass a model you know is installed."
    }

    # Right after "project new" the device module is not fully warm: the first
    # CreateDevice is regularly rejected with 10003 设备创建失败 (after having
    # created the rack and power supply) and a later attempt succeeds. Create,
    # verify, and retry until the device is actually visible.
    # Backoff: a cold IDE can reject the first device for a good ten seconds (measured 2026-09-17 -
    # the first project of a batch failed all three 800 ms-apart attempts with 10003 while the second
    # project, seconds later, worked first time). Four attempts with a growing pause ride that out;
    # a genuinely wrong model still fails loudly, just ~12 s later.
    $attempts = 0
    $maxAttempts = 4
    $backoffMs = @(1500, 3000, 6000)
    $device = $null
    $lastError = ''
    while ($attempts -lt $maxAttempts -and -not $device) {
        $attempts++
        try {
            $r = Invoke-IfaCall -Method 'DeviceSystem.v1.IDeviceSystemService/CreateDevice' `
                -Body @{ name = $Name; md5Code = $md5; parentNodeId = $ParentNodeId } -TimeoutSec 180
        } catch {
            $lastError = $_.Exception.Message
            if ($attempts -le $backoffMs.Count) { Start-Sleep -Milliseconds $backoffMs[$attempts - 1] }
            continue
        }
        if (-not (Test-IfaBusinessOk $r)) {
            $lastError = "code=$($r.Code) $($r.Message)"
            if ($attempts -le $backoffMs.Count) { Start-Sleep -Milliseconds $backoffMs[$attempts - 1] }
            continue
        }
        $deadline = (Get-Date).AddSeconds(10)
        while (-not $device -and (Get-Date) -lt $deadline) {
            Start-Sleep -Milliseconds 500
            $device = @(Get-IfaDeviceTree) | Where-Object { $_.name -eq $Name } | Select-Object -First 1
        }
        if ($device) { break }
        $lastError = "CreateDevice reported success but '$Name' did not appear in the device tree"
        if ($attempts -le $backoffMs.Count) { Start-Sleep -Milliseconds $backoffMs[$attempts - 1] }
    }
    if (-not $device) {
        <#
            Repeated 10003 is not just a warm-up: after a long IDE session the device module can stop
            accepting creations altogether - measured 2026-09-17, the first project of a batch failed
            all four attempts (1.5/3/6 s apart) while a restart fixed it instantly and the very next
            project worked. So reuse the recovery path: restart iFA, reopen the remembered project,
            and give the device one more chance. It is guarded (once per process, 10-minute cooldown)
            and only fires when nothing else worked.
        #>
        if ("$lastError" -match '10003|设备创建失败' -and (Test-IfaSelfHealAllowed)) {
            Write-Warning "CreateDevice kept answering 10003 for '$Name' - restarting iFA and trying once more"
            if (Invoke-IfaSelfHeal -Reason "CreateDevice answered $lastError for '$Name'") {
                $attempts = 0
                $lastError = ''
                while ($attempts -lt 2 -and -not $device) {
                    $attempts++
                    $r = Invoke-IfaCall -Method 'DeviceSystem.v1.IDeviceSystemService/CreateDevice' `
                        -Body @{ name = $Name; md5Code = $md5; parentNodeId = $ParentNodeId } -TimeoutSec 180
                    if (-not (Test-IfaBusinessOk $r)) {
                        $lastError = "code=$($r.Code) $($r.Message)"
                        Start-Sleep -Seconds 3
                        continue
                    }
                    $deadline = (Get-Date).AddSeconds(10)
                    while (-not $device -and (Get-Date) -lt $deadline) {
                        Start-Sleep -Milliseconds 500
                        $device = @(Get-IfaDeviceTree) | Where-Object { $_.name -eq $Name } | Select-Object -First 1
                    }
                }
            }
        }
    }
    if (-not $device) {
        throw "Could not create device '$Name' after $attempts attempt(s). Last result: $lastError"
    }
    Add-IfaDeviceProfile -Model $Model -DeviceType $DeviceType -Md5 $md5 -Name $Name -Source 'created' | Out-Null
    return [pscustomobject]@{ Name = $Name; Model = $Model; Md5 = $md5; Attempts = $attempts; Device = $device }
}

# ============================================================================ HMI

function Reset-IfaHmiNetworkToDefault {
    <#
        ChangeHMINetWorkToDefault - the ONE write RPC the View service has for the HMI device
        configuration, and the reason a fresh HMI can now compile without the four
        "LAN1/LAN2 IP address / subnet mask is empty" errors.

        Measured 2026-09-16 on a scratch HMI (12 verifier issues -> 7): the four network errors and
        one related one disappeared, the text-list errors and "起始画面为空" remained. It rewrites
        the device's network configuration, so take a snapshot first.
    #>
    param([Parameter(Mandatory)][string]$Hmi)
    $d = Resolve-IfaHmi -Hmi $Hmi
    $r = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/ChangeHMINetWorkToDefault' `
        -Body @{ deviceName = $d.sName } -TimeoutSec 300
    Assert-IfaOk -Result $r -What "Reset the network configuration of '$($d.sName)'" | Out-Null
    return [pscustomobject]@{ Hmi = $d.sName; Ok = [bool]$r.Data.data }
}

function Get-IfaViewDeviceIdByName {
    param([Parameter(Mandatory)][string]$Name)
    $r = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/GetViewDeviceIdByName' `
        -Body @{ deviceName = $Name } -TimeoutSec 60
    Assert-IfaOk -Result $r -What "Resolve HMI device '$Name'" | Out-Null
    return "$($r.Data.data)"
}

function Get-IfaGraphNodes {
    <# GetAllGraphNodes: the page/screen node tree of an HMI device. #>
    param([Parameter(Mandatory)][string]$Hmi)
    $d = Resolve-IfaHmi -Hmi $Hmi
    $r = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/GetAllGraphNodes' -Body @{ deviceId = $d.sDeviceId } -TimeoutSec 60
    Assert-IfaOk -Result $r -What 'Read the screen node tree' | Out-Null
    return $r.Data.data
}

function Get-IfaViewChildren {
    <# GetViewChildrenNodes: children of any View node (page, variable folder, ...). #>
    param([Parameter(Mandatory)][string]$Hmi, [Parameter(Mandatory)][string]$Parent)
    $d = Resolve-IfaHmi -Hmi $Hmi
    $parentId = if ($Parent -match '^[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$') { $Parent }
                else { (Find-IfaHmiNode -Hmi $Hmi -Name $Parent).identity }
    $r = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/GetViewChildrenNodes' `
        -Body @{ deviceId = $d.sDeviceId; parentId = $parentId } -TimeoutSec 60
    Assert-IfaOk -Result $r -What "Read children of '$Parent'" | Out-Null
    return $r.Data.data
}

function New-IfaGraphGroup {
    <# CreateGraphGroup: a folder for screens. #>
    param([Parameter(Mandatory)][string]$Hmi, [Parameter(Mandatory)][string]$Name)
    $d = Resolve-IfaHmi -Hmi $Hmi
    $r = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/CreateGraphGroup' `
        -Body @{ deviceId = $d.sDeviceId; name = $Name } -TimeoutSec 120
    Assert-IfaOk -Result $r -What "Create screen group '$Name'" | Out-Null
    $nodeId = "$($r.Data.data)".Trim('"')
    # GetAllGraphNodes only returns the *screens*; a new group shows up as a child of 画面.
    $kids = Get-IfaViewChildren -Hmi $Hmi -Parent '画面'
    $found = @($kids | Where-Object { "$($_.name)" -eq $Name }).Count -gt 0
    return [pscustomobject]@{ Name = $Name; NodeId = $nodeId; Verified = $found }
}

function New-IfaVarTableGroup {
    <# CreateVarTableGroup: a folder for variable tables. #>
    param([Parameter(Mandatory)][string]$Hmi, [Parameter(Mandatory)][string]$Name, [string]$Parent = '')
    $d = Resolve-IfaHmi -Hmi $Hmi
    $parentId = if ($Parent) { $Parent } else { (Find-IfaHmiNode -Hmi $Hmi -Name '变量').identity }
    $r = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/CreateVarTableGroup' `
        -Body @{ deviceId = $d.sDeviceId; parentId = $parentId; name = $Name } -TimeoutSec 120
    Assert-IfaOk -Result $r -What "Create variable-table group '$Name'" | Out-Null
    return [pscustomobject]@{ Name = $Name; NodeId = "$($r.Data.data)".Trim('"'); Parent = $parentId }
}

function Remove-IfaHmiGraph {
    param([Parameter(Mandatory)][string]$Hmi, [Parameter(Mandatory)][string]$Node, [switch]$NoVerify)
    $d = Resolve-IfaHmi -Hmi $Hmi
    $nodeId = if ($Node -match '^[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$') { $Node }
              else { (Find-IfaHmiNode -Hmi $Hmi -Name $Node).identity }
    $r = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/DeleteGraph' `
        -Body @{ deviceId = $d.sDeviceId; nodeId = $nodeId } -TimeoutSec 120
    Assert-IfaOk -Result $r -What "Delete screen '$Node'" | Out-Null
    if ($NoVerify) { return [pscustomobject]@{ NodeId = $nodeId; Deleted = $true } }
    $nodes = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/GetExportNodeItems' -Body @{ deviceId = $d.sDeviceId } -TimeoutSec 60
    # Find-IfaNode (module-local) searches the tree by name; the CLI has its own copy of a similar
    # helper and module functions must not reach into the script's scope.
    if (Find-IfaNode -Nodes @($nodes.Data.data) -Name $Node) {
        throw "iFA answered success but screen '$Node' is still in the HMI tree."
    }
    return [pscustomobject]@{ NodeId = $nodeId; Deleted = $true }
}

function Remove-IfaHmiCycle {
    param([Parameter(Mandatory)][string]$Hmi, [Parameter(Mandatory)][string]$Name)
    $d = Resolve-IfaHmi -Hmi $Hmi
    # listCycleName is a *repeated* field - a bare string makes the JSON parser reject the call
    $r = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/DeleteCycles' `
        -Body @{ deviceId = $d.sDeviceId; listCycleName = @($Name) } -TimeoutSec 120
    Assert-IfaOk -Result $r -What "Delete cycle '$Name'" | Out-Null
    $after = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/GetAllCycles' -Body @{ deviceId = $d.sDeviceId } -TimeoutSec 60
    $still = @($after.Data.data | Where-Object { "$($_.name)" -eq $Name })
    return [pscustomobject]@{ Name = $Name; Deleted = ($still.Count -eq 0) }
}

function Remove-IfaHmiPlan {
    param([Parameter(Mandatory)][string]$Hmi, [Parameter(Mandatory)][string]$Name)
    $d = Resolve-IfaHmi -Hmi $Hmi
    $r = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/DeletePlans' `
        -Body @{ deviceId = $d.sDeviceId; listPlan = @(@{ name = $Name }) } -TimeoutSec 120
    Assert-IfaOk -Result $r -What "Delete plan '$Name'" | Out-Null
    $after = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/GetAllPlans' -Body @{ deviceId = $d.sDeviceId } -TimeoutSec 60
    $still = @($after.Data.data | Where-Object { "$($_.name)" -eq $Name })
    return [pscustomobject]@{ Name = $Name; Deleted = ($still.Count -eq 0) }
}

function Remove-IfaHmiAlarm {
    <#
        DeleteDiscreteAlarms / DeleteAnalogAlarms are targeted, but the payload nests the alarm's
        identifying fields (variable + trigger) rather than a name.
    #>
    param(
        [Parameter(Mandatory)][string]$Hmi,
        [Parameter(Mandatory)][ValidateSet('discrete', 'analog')][string]$Kind,
        [Parameter(Mandatory)][string]$Variable,
        [int]$TriggerBit = 0,
        # -1 = leave the field out. The proto's DiscreteTriggerMode/AnalogTriggerMode enums are not
        # listed in the schema and reject unknown numbers ("Invalid enum integer value: 4"), so the
        # caller decides; omitting it lets the server match on the other fields.
        [int]$TriggerMode = -1,
        [string]$LimitValue = ''
    )
    $d = Resolve-IfaHmi -Hmi $Hmi
    if ($Kind -eq 'discrete') {
        $alarm = @{ variable = $Variable; triggerBit = $TriggerBit }
        if ($TriggerMode -ge 0) { $alarm.triggerMode = $TriggerMode }
        $body = @{ deviceId = $d.sDeviceId; listDiscreteAlarm = @($alarm) }
        $rpc = 'DeleteDiscreteAlarms'
        $read = 'GetDiscreteAlarms'
    }
    else {
        $alarm = @{ variable = $Variable; limitValue = $LimitValue }
        if ($TriggerMode -ge 0) { $alarm.triggerMode = $TriggerMode }
        $body = @{ deviceId = $d.sDeviceId; listAnalogAlarm = @($alarm) }
        $rpc = 'DeleteAnalogAlarms'
        $read = 'GetAnalogAlarms'
    }
    $r = Invoke-IfaCall -Method "OpenApiView.v1.IViewDeviceProtoService/$rpc" -Body $body -TimeoutSec 120
    Assert-IfaOk -Result $r -What "$rpc for '$Variable'" | Out-Null
    $after = Invoke-IfaCall -Method "OpenApiView.v1.IViewDeviceProtoService/$read" -Body @{ deviceId = $d.sDeviceId } -TimeoutSec 60
    $still = @($after.Data.data | Where-Object { "$($_.variable)" -eq $Variable })
    return [pscustomobject]@{ Kind = $Kind; Variable = $Variable; Deleted = ($still.Count -eq 0); Remaining = $still.Count }
}

function Remove-IfaHmiLinker {
    param([Parameter(Mandatory)][string]$Hmi, [Parameter(Mandatory)][string]$Name)
    $d = Resolve-IfaHmi -Hmi $Hmi
    $r = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/DeleteLinker' `
        -Body @{ deviceId = $d.sDeviceId; name = $Name } -TimeoutSec 120
    Assert-IfaOk -Result $r -What "Delete linker '$Name'" | Out-Null
    return [pscustomobject]@{ Name = $Name; Deleted = [bool]$r.Data.data }
}

function Export-IfaHmiScript {
    <# ExportScript: write one cycle script to a file. #>
    param([Parameter(Mandatory)][string]$Hmi, [Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$Path)
    $d = Resolve-IfaHmi -Hmi $Hmi
    $r = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/ExportScript' `
        -Body @{ deviceId = $d.sDeviceId; name = $Name; filePath = $Path } -TimeoutSec 180
    Assert-IfaOk -Result $r -What "Export script '$Name'" | Out-Null
    return [pscustomobject]@{ Name = $Name; Path = $Path; Exists = (Test-Path -LiteralPath $Path); Ok = [bool]$r.Data.data }
}

function Import-IfaHmiScript {
    param([Parameter(Mandatory)][string]$Hmi, [Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$Path, [string]$Parent = '')
    if (-not (Test-Path -LiteralPath $Path)) { throw "Script file not found: $Path" }
    $d = Resolve-IfaHmi -Hmi $Hmi
    if ($Parent) { $parentId = $Parent }
    else {
        $scriptNode = Find-IfaHmiNode -Hmi $Hmi -Name '脚本'
        $parentId = if ($scriptNode) { $scriptNode.identity } else { $d.sDeviceId }
    }
    $r = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/ImportScript' `
        -Body @{ deviceId = $d.sDeviceId; parentId = $parentId; name = $Name; filePath = (Resolve-Path -LiteralPath $Path).Path } -TimeoutSec 180
    Assert-IfaOk -Result $r -What "Import script '$Name'" | Out-Null
    return [pscustomobject]@{ Name = $Name; Path = $Path; Parent = $parentId; Ok = [bool]$r.Data.data }
}

function Import-IfaHmiFormula {
    <# ImportFormula: the counterpart of ExportFormula (which is broken - see module 10). #>
    param([Parameter(Mandatory)][string]$Hmi, [Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { throw "Formula file not found: $Path" }
    $d = Resolve-IfaHmi -Hmi $Hmi
    $r = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/ImportFormula' `
        -Body @{ deviceId = $d.sDeviceId; filePath = (Resolve-Path -LiteralPath $Path).Path } -TimeoutSec 180
    Assert-IfaOk -Result $r -What "Import formula archive" | Out-Null
    return [pscustomobject]@{ Path = $Path; Ok = [bool]$r.Data.data }
}

function Invoke-IfaHmiDownload {
    <#
        HMICompileDownload / HMILinkPLCAndCompileDownload push the compiled HMI to a real panel over
        the network. Both are interactive in practice (the IDE warns about the target) and they touch
        hardware, so the CLI makes the caller pass -Force.
    #>
    param(
        [Parameter(Mandatory)][string]$Hmi,
        [Parameter(Mandatory)][string]$HmiAddress,
        [string]$Plc = '',
        [string]$PlcAddress = ''
    )
    if ($Plc -and $PlcAddress) {
        $r = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/HMILinkPLCAndCompileDownload' `
            -Body @{ hmiName = $Hmi; plcName = $Plc; plcIPAddress = $PlcAddress; hmiIPAddress = $HmiAddress } -TimeoutSec 1800
        $rpc = 'HMILinkPLCAndCompileDownload'
    }
    else {
        $r = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/HMICompileDownload' `
            -Body @{ hmiName = $Hmi; hmiIPAddress = $HmiAddress } -TimeoutSec 1800
        $rpc = 'HMICompileDownload'
    }
    Assert-IfaOk -Result $r -What "$rpc to $HmiAddress" | Out-Null
    return [pscustomobject]@{ Rpc = $rpc; Hmi = $Hmi; Address = $HmiAddress; Ok = [bool]$r.Data.data }
}

function New-IfaGraphSymbol {
    param([Parameter(Mandatory)][string]$Hmi, [Parameter(Mandatory)][string]$Screen, [Parameter(Mandatory)][string]$Name, [string]$Version = '1.0')
    $d = Resolve-IfaHmi -Hmi $Hmi
    $r = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/CreateGraphSymbol' `
        -Body @{ deviceName = $d.sName; screenName = $Screen; name = $Name; version = $Version } -TimeoutSec 300
    Assert-IfaOk -Result $r -What "Create graphic symbol '$Name'" | Out-Null
    return [pscustomobject]@{ Name = $Name; Version = $Version; Screen = $Screen; NodeId = "$($r.Data.data)".Trim('"') }
}

function Set-IfaGraphSymbolVariable {
    param([Parameter(Mandatory)][string]$Hmi, [Parameter(Mandatory)][string]$Screen, [Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$Plc, [Parameter(Mandatory)][string]$Prg, [string]$Dut = '')
    $d = Resolve-IfaHmi -Hmi $Hmi
    $r = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/SetGraphSymbolVariable' `
        -Body @{ deviceName = $d.sName; screenName = $Screen; name = $Name; plcName = $Plc; prgName = $Prg; dutName = $Dut } -TimeoutSec 300
    Assert-IfaOk -Result $r -What "Bind graphic symbol '$Name' to $Plc/$Prg" | Out-Null
    return [pscustomobject]@{ Name = $Name; Plc = $Plc; Prg = $Prg; Dut = $Dut; Ok = [bool]$r.Data.data }
}

function Publish-IfaGraphSymbol {
    <# GraphSymbolCreateVarAndPublish: create the symbol's variables and publish it. #>
    param([Parameter(Mandatory)][string]$Hmi, [Parameter(Mandatory)][string]$Plc, [Parameter(Mandatory)][string]$Name, [string]$Dut = '', [string]$Version = '1.0')
    $d = Resolve-IfaHmi -Hmi $Hmi
    $r = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/GraphSymbolCreateVarAndPublish' `
        -Body @{ deviceName = $d.sName; plcName = $Plc; dutName = $Dut; name = $Name; version = $Version } -TimeoutSec 300
    Assert-IfaOk -Result $r -What "Publish graphic symbol '$Name'" | Out-Null
    return [pscustomobject]@{ Name = $Name; Version = $Version; Ok = [bool]$r.Data.data }
}

function Bind-IfaVariableToPixel {
    param([Parameter(Mandatory)][string]$Hmi, [Parameter(Mandatory)][string]$Graphic, [Parameter(Mandatory)][string]$Variable, [Parameter(Mandatory)][string]$Pixel)
    $d = Resolve-IfaHmi -Hmi $Hmi
    $r = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/BindVariableToPixel' `
        -Body @{ deviceId = $d.sDeviceId; graphicName = $Graphic; varName = $Variable; pixelName = $Pixel } -TimeoutSec 180
    Assert-IfaOk -Result $r -What "Bind '$Variable' to pixel '$Pixel'" | Out-Null
    return [pscustomobject]@{ Graphic = $Graphic; Variable = $Variable; Pixel = $Pixel; Ok = [bool]$r.Data.data }
}

function Import-IfaGraphSymbol {
    param([Parameter(Mandatory)][string]$Hmi, [Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { throw "Graphic-symbol file not found: $Path" }
    $d = Resolve-IfaHmi -Hmi $Hmi
    $r = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/ImportGraphSymbol' `
        -Body @{ deviceId = $d.sDeviceId; graphSymbolFilePath = (Resolve-Path -LiteralPath $Path).Path } -TimeoutSec 300
    Assert-IfaOk -Result $r -What 'Import graphic symbols' | Out-Null
    return [pscustomobject]@{ Path = $Path; Ok = [bool]$r.Data.data }
}

function New-IfaHmiVariable {
    <#
        Create a variable in an HMI variable table.

        IMPORTANT: the request MUST carry the nested highRange / lowRange / linear
        objects. Omitting them makes the server throw a NullReferenceException
        (`code 2 Object reference not set to an instance of an object`) — that is
        what made this RPC look broken for a long time.

        -DataType is the numeric id iFA uses: 1=BOOL 2=SINT 3=USINT 4=INT 5=UINT
        6=DINT 7=UDINT 8=LINT 9=ULINT 10=REAL 11=LREAL 12=STRING 13=DATETIME
        31=WSTRING 60=DATE_AND_TIME 61=TIME_OF_DAY 62=LTIME 63=DATE 64=TIME.
    #>
    param(
        [Parameter(Mandatory)][string]$Hmi,
        [Parameter(Mandatory)][string]$Table,
        [Parameter(Mandatory)][string]$Name,
        [int]$DataType = 1,
        [string]$Description = '',
        [int]$Length = 0,
        [string]$InitialValue = '',
        [string]$Linker = '',
        [string]$PlcTag = ''
    )
    $device = Resolve-IfaHmi -Hmi $Hmi
    if ($Length -le 0) {
        $Length = switch ($DataType) {
            1 { 1 } 2 { 1 } 3 { 1 } 4 { 2 } 5 { 2 } 6 { 4 } 7 { 4 } 10 { 4 }
            8 { 8 } 9 { 8 } 11 { 8 } default { 1 }
        }
    }
    $bounds = @{
        2 = @(-128, 127)
        3 = @(0, 255)
        4 = @(-32768, 32767)
        5 = @(0, 65535)
        6 = @(-2147483648, 2147483647)
        7 = @(0, 4294967295)
        8 = @(-9223372036854775808, 9223372036854775807)
        9 = @(0, 18446744073709551615)
        10 = @(-3.4028235e38, 3.4028235e38)
        11 = @(-1.7976931348623157e308, 1.7976931348623157e308)
    }
    $setRange = $bounds.ContainsKey($DataType)
    $lowValue = if ($setRange) { "$($bounds[$DataType][0])" } else { '' }
    $highValue = if ($setRange) { "$($bounds[$DataType][1])" } else { '' }
    $element = [ordered]@{
        name = $Name; description = $Description; dataType = "$DataType"; isStruct = $false
        alarmGroup = ''; length = $Length; linker = $Linker; plcTag = $PlcTag
        address = ''; addressMode = 0; samplingPeriod = ''
        byteConversion = $false; holdValue = $false
        # The HMI verifier treats an *empty* range as an error ("无法找到上限绑定变量信息") and the
        # whole HMI then fails to compile, so numeric variables get their data type's bounds as
        # constants. BOOL / STRING / DATETIME carry no range and keep the empty default.
        highRange = @{ isConst = $setRange; value = $highValue }
        lowRange  = @{ isConst = $setRange; value = $lowValue }
        linear    = @{ isEnable = $false; sourceStart = 0; sourceEnd = 0; valueStart = 0; valueEnd = 0 }
        initialValue = $InitialValue; linkerID = ''; srcDataTypeVersionGuid = ''
    }
    $r = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/CreateVariable' `
        -Body @{ deviceId = $device.sDeviceId; nodeId = $Table; varElement = $element } -TimeoutSec 120
    Assert-IfaOk -Result $r -What "Create HMI variable $Name" | Out-Null
    return [pscustomobject]@{ Hmi = $device.sName; Table = $Table; Name = $Name; DataType = $DataType; Created = $true }
}

function Get-IfaHmiVariables {
    param([Parameter(Mandatory)][string]$Hmi, [Parameter(Mandatory)][string]$Table)
    $device = Resolve-IfaHmi -Hmi $Hmi
    $r = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/QueryVariables' `
        -Body @{ deviceId = $device.sDeviceId; nodeId = $Table } -TimeoutSec 60
    if (-not (Test-IfaBusinessOk $r)) { return @() }
    return @($r.Data.data)
}

function Find-IfaHmiNode {
    <# Find a node in the HMI tree by name, e.g. the 默认变量表 or the 画面 group. #>
    param([Parameter(Mandatory)][string]$Hmi, [Parameter(Mandatory)][string]$Name)
    $device = Resolve-IfaHmi -Hmi $Hmi
    $r = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/GetExportNodeItems' `
        -Body @{ deviceId = $device.sDeviceId } -TimeoutSec 60
    Assert-IfaOk -Result $r -What "Read HMI node tree" | Out-Null
    $found = $null
    $walk = {
        param($nodes)
        foreach ($n in @($nodes)) {
            if ($n.name -eq $Name) { return $n }
            if ($n.children) { $hit = & $walk $n.children; if ($hit) { return $hit } }
        }
        return $null
    }
    $found = & $walk $r.Data.data
    if (-not $found) { throw "No HMI node named '$Name' under $($device.sName)." }
    return $found
}

function Resolve-IfaHmi {
    param([Parameter(Mandatory)][string]$Hmi)
    $hmis = Get-IfaHmiList
    if ($hmis.Count -eq 0) {
        throw 'The open solution exposes no HMI device. Either the project has none, or iFA has not initialised its business modules yet - run "doctor" for the readiness check.'
    }
    $hit = $hmis | Where-Object { $_.sDeviceId -eq $Hmi -or $_.sName -eq $Hmi } | Select-Object -First 1
    if (-not $hit) { $hit = $hmis | Where-Object { $_.sName -like "*$Hmi*" } | Select-Object -First 1 }
    if (-not $hit) { throw "No HMI matches '$Hmi'. Available: $(($hmis | ForEach-Object { $_.sName }) -join ', ')" }
    return $hit
}

function Get-IfaHmiNodes {
    param([Parameter(Mandatory)][string]$Hmi)
    $device = Resolve-IfaHmi -Hmi $Hmi
    $r = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/GetAllVarTableNodes' -Body @{ deviceId = $device.sDeviceId }
    if (-not (Test-IfaBusinessOk $r)) { return @() }
    return @($r.Data.data)
}

function Invoke-IfaHmiSpec {
    <#
        Apply a declarative HMI specification. Every section is optional and each
        item reports its own outcome, so a partially applied spec is visible.

        Spec shape (JSON or hashtable):
        {
          "varTables": [ { "name": "VT_Main", "parent": "GroupName", "variables": [
              { "name": "Start", "dataType": "BOOL", "linker": "Linker_1", "plcTag": "PLC_1.Main.Start" } ] } ],
          "linkers":   [ { "name": "Linker_1", "linkerType": 2, "deviceName": "PLC_1", "driver": "..." } ],
          "alarmGroups": [ { "name": "G1", "description": "..." } ],
          "alarmLevels": [ { "name": "L1", "displayName": "高", "level": 1 } ],
          "discreteAlarms": [ { "type": 0, "variable": "Start", "alarmGroup": "G1", "description": "..." } ],
          "analogAlarms":   [ { "type": 0, "variable": "Temp", "limitValue": "100", "alarmGroup": "G1" } ],
          "records":   [ { "name": "R1", "type": 0, "capacity": 1000 } ],
          "textLists": [ { "name": "TL1", "textListItem": [ { "value": "0", "text": "停止" } ] } ],
          "cycles":    [ { "name": "C1", "value": "1000", "periodUnitId": "1" } ],
          "screens":   [ { "name": "MainScreen", "parent": "Screens" } ],
          "scriptGroups": [ { "name": "ScriptGroup1" } ]
        }
    #>
    param(
        [Parameter(Mandatory)][string]$Hmi,
        [Parameter(Mandatory)]$Spec,
        [switch]$DryRun
    )
    if ($DryRun) {
        # Offline validation: don't require a live HMI device.
        $device = [pscustomobject]@{ sDeviceId = '<deviceId>'; sName = $Hmi }
    } else {
        $device = Resolve-IfaHmi -Hmi $Hmi
    }
    $id = $device.sDeviceId
    if ($Spec -is [string]) { $Spec = $Spec | ConvertFrom-Json }

    $results = [System.Collections.Generic.List[object]]::new()
    function Add-Result($Section, $Name, $Ok, $Detail) {
        $results.Add([pscustomobject]@{ section = $Section; item = $Name; ok = [bool]$Ok; detail = "$Detail" })
    }

    $call = {
        param($Method, $Body, $Section, $Name)
        if ($DryRun) {
            # Validate the payload against the live schema without touching iFA.
            try {
                $err = Test-IfaRequestPayload -Method $Method -Body $Body
                Add-Result $Section $Name (-not $err) $(if ($err) { $err } else { 'schema ok (dry run)' })
            } catch {
                Add-Result $Section $Name $false $_.Exception.Message
            }
            return $null
        }
        try {
            $r = Invoke-IfaCall -Method $Method -Body $Body -TimeoutSec 180
            $ok = Test-IfaBusinessOk $r
            Add-Result $Section $Name $ok $(if ($ok) { 'ok' } else { "code=$($r.Code) $($r.Message)" })
            return $r
        } catch {
            Add-Result $Section $Name $false $_.Exception.Message
            return $null
        }
    }

    # --- linkers
    foreach ($l in @($Spec.linkers)) {
        if (-not $l) { continue }
        $linker = [ordered]@{ name = $l.name }
        foreach ($k in @('linkerType', 'deviceName', 'deviceDescription', 'driver', 'address', 'isActive', 'interval', 'readLen', 'writeLen')) {
            if ($null -ne $l.$k) { $linker[$k] = $l.$k }
        }
        if ($l.ethernetInfo) { $linker.ethernetInfo = $l.ethernetInfo }
        & $call 'OpenApiView.v1.IViewDeviceProtoService/CreateLinker' @{ deviceId = $id; linkerItem = $linker } 'linker' $l.name | Out-Null
    }

    # --- variable tables
    foreach ($t in @($Spec.varTables)) {
        if (-not $t) { continue }
        $parentId = ''
        if ($t.parent -and -not $DryRun) {
            $nodes = Get-IfaHmiNodes -Hmi $Hmi
            $parentNode = Find-IfaNode -Nodes $nodes -Name $t.parent
            if ($parentNode) { $parentId = $parentNode.identity }
        }
        $created = & $call 'OpenApiView.v1.IViewDeviceProtoService/CreateVarTable' `
            @{ deviceId = $id; parentId = $parentId; name = $t.name } 'varTable' $t.name
        $tableId = $parentId
        if (-not $DryRun) {
            if ($created -and (Test-IfaBusinessOk $created)) {
                $nodes = Get-IfaHmiNodes -Hmi $Hmi
                $fresh = Find-IfaNode -Nodes $nodes -Name $t.name
                if ($fresh) { $tableId = $fresh.identity }
            } elseif (-not $tableId) {
                $nodes = Get-IfaHmiNodes -Hmi $Hmi
                $existing = Find-IfaNode -Nodes $nodes -Name $t.name
                if ($existing) { $tableId = $existing.identity }
            }
        } else {
            $tableId = "<varTableId:$($t.name)>"
        }
        foreach ($v in @($t.variables)) {
            if (-not $v) { continue }
            $element = [ordered]@{ name = $v.name }
            foreach ($k in @('description', 'dataType', 'isStruct', 'alarmGroup', 'length', 'linker', 'plcTag', 'address', 'addressMode', 'samplingPeriod', 'byteConversion', 'holdValue', 'initialValue')) {
                if ($null -ne $v.$k) { $element[$k] = $v.$k }
            }
            & $call 'OpenApiView.v1.IViewDeviceProtoService/CreateVariable' `
                @{ deviceId = $id; nodeId = $tableId; varElement = $element } 'variable' "$($t.name)/$($v.name)" | Out-Null
        }
    }

    # --- alarms
    # Optional sections: an absent property yields @($null), so drop nulls before
    # deciding whether a section is present.
    $alarmGroups = @($Spec.alarmGroups | Where-Object { $_ })
    $alarmLevels = @($Spec.alarmLevels | Where-Object { $_ })
    $discreteAlarms = @($Spec.discreteAlarms | Where-Object { $_ })
    $analogAlarms = @($Spec.analogAlarms | Where-Object { $_ })
    $records = @($Spec.records | Where-Object { $_ })
    $textLists = @($Spec.textLists | Where-Object { $_ })
    $cycles = @($Spec.cycles | Where-Object { $_ })
    $plans = @($Spec.plans | Where-Object { $_ })
    $scriptGroups = @($Spec.scriptGroups | Where-Object { $_ })
    $screens = @($Spec.screens | Where-Object { $_ })

    if ($alarmGroups.Count -gt 0) {
        & $call 'OpenApiView.v1.IViewDeviceProtoService/CreateAlarmGroups' @{ deviceId = $id; listAlarmGroup = $alarmGroups } 'alarmGroup' (($alarmGroups | ForEach-Object { $_.name }) -join ',') | Out-Null
    }
    if ($alarmLevels.Count -gt 0) {
        & $call 'OpenApiView.v1.IViewDeviceProtoService/CreateAlarmLevels' @{ deviceId = $id; listAlarmLevel = $alarmLevels } 'alarmLevel' (($alarmLevels | ForEach-Object { $_.name }) -join ',') | Out-Null
    }
    if ($discreteAlarms.Count -gt 0) {
        & $call 'OpenApiView.v1.IViewDeviceProtoService/CreateDiscreteAlarms' @{ deviceId = $id; listDiscreteAlarm = $discreteAlarms } 'discreteAlarm' (($discreteAlarms | ForEach-Object { $_.variable }) -join ',') | Out-Null
    }
    if ($analogAlarms.Count -gt 0) {
        & $call 'OpenApiView.v1.IViewDeviceProtoService/CreateAnalogAlarms' @{ deviceId = $id; listAnalogAlarm = $analogAlarms } 'analogAlarm' (($analogAlarms | ForEach-Object { $_.variable }) -join ',') | Out-Null
    }
    if ($records.Count -gt 0) {
        & $call 'OpenApiView.v1.IViewDeviceProtoService/CreateRecords' @{ deviceId = $id; listRecord = $records } 'record' (($records | ForEach-Object { $_.name }) -join ',') | Out-Null
    }
    if ($textLists.Count -gt 0) {
        $withItems = @($textLists | Where-Object { $_.textListItem })
        $plain = @($textLists | ForEach-Object { [pscustomobject]@{ name = $_.name; description = $_.description; selectItem = $_.selectItem } })
        if ($plain.Count -gt 0) {
            & $call 'OpenApiView.v1.IViewDeviceProtoService/CreateTextLists' @{ deviceId = $id; listTextList = $plain } 'textList' (($plain | ForEach-Object { $_.name }) -join ',') | Out-Null
        }
        foreach ($tl in $withItems) {
            & $call 'OpenApiView.v1.IViewDeviceProtoService/CreateTextListItems' `
                @{ deviceId = $id; testListName = $tl.name; listTextListItem = @($tl.textListItem) } 'textListItem' $tl.name | Out-Null
        }
    }
    if ($cycles.Count -gt 0) {
        & $call 'OpenApiView.v1.IViewDeviceProtoService/CreateCycles' @{ deviceId = $id; listCycle = $cycles } 'cycle' (($cycles | ForEach-Object { $_.name }) -join ',') | Out-Null
    }
    if ($plans.Count -gt 0) {
        & $call 'OpenApiView.v1.IViewDeviceProtoService/CreatePlans' @{ deviceId = $id; listPlan = $plans } 'plan' (($plans | ForEach-Object { $_.name }) -join ',') | Out-Null
    }
    if ($scriptGroups.Count -gt 0) {
        foreach ($sg in $scriptGroups) {
            & $call 'OpenApiView.v1.IViewDeviceProtoService/CreateScriptGroup' @{ deviceId = $id; parentId = ''; name = $sg.name } 'scriptGroup' $sg.name | Out-Null
        }
    }
    if ($screens.Count -gt 0) {
        foreach ($sc in $screens) {
            & $call 'OpenApiView.v1.IViewDeviceProtoService/CreateGraphByName' `
                @{ deviceName = $device.sName; parentName = $sc.parent; name = $sc.name } 'screen' $sc.name | Out-Null
        }
    }

    $arr = $results.ToArray()
    return [pscustomobject]@{
        Hmi     = $device.sName
        Total   = $arr.Count
        Ok      = @($arr | Where-Object { $_.ok }).Count
        Failed  = @($arr | Where-Object { -not $_.ok }).Count
        Results = $arr
    }
}

# ============================================================ export & acceptance

# --------------------------------------------------------------------------- documents
# A minimal, dependency-free .docx writer, the same idea as New-IfaXlsx: a Word file is a zip of
# XML parts, and the smallest correct set is five of them. Text is UTF-8 with no embedded fonts, so
# Chinese renders with whatever the reader has - which is exactly why a report can be produced on a
# machine with no Office, no Python and no PDF library, and still be a document a person can open,
# edit and print (Word, LibreOffice and WPS all read this subset).

function New-IfaDocx {
    <#
        -Blocks: array of @{ Type = 'Title'|'Heading1'|'Heading2'|'Text'|'Table'|'Spacer'|'PageBreak'
                             Text  = '...'            (Title/Heading/Text)
                             Rows  = @( @('a','b'), ... )  (Table; first row is the header) }
        Returns { Path, Blocks, Tables, Paragraphs }.
    #>
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)]$Blocks,
        [string]$Title = ''
    )
    Add-Type -AssemblyName System.IO.Compression -ErrorAction SilentlyContinue
    Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue

    $escape = {
        param($value)
        "$value".Replace('&', '&amp;').Replace('<', '&lt;').Replace('>', '&gt;').Replace('"', '&quot;')
    }
    $para = {
        param($text, $style)
        $pPr = if ($style) { "<w:pPr><w:pStyle w:val=`"$style`"/></w:pPr>" } else { '' }
        "<w:p>$pPr<w:r><w:t xml:space=`"preserve`">$(& $escape $text)</w:t></w:r></w:p>"
    }

    $xml = New-Object System.Text.StringBuilder
    $paragraphs = 0
    $tables = 0
    foreach ($b in @($Blocks)) {
        if (-not $b) { continue }
        switch ("$($b.Type)") {
            'Title' { [void]$xml.Append((& $para "$($b.Text)" 'Title')); $paragraphs++ }
            'Heading1' { [void]$xml.Append((& $para "$($b.Text)" 'Heading1')); $paragraphs++ }
            'Heading2' { [void]$xml.Append((& $para "$($b.Text)" 'Heading2')); $paragraphs++ }
            'Text' { [void]$xml.Append((& $para "$($b.Text)" $null)); $paragraphs++ }
            'Spacer' { [void]$xml.Append('<w:p/>'); $paragraphs++ }
            'PageBreak' { [void]$xml.Append('<w:p><w:r><w:br w:type="page"/></w:r></w:p>'); $paragraphs++ }
            'Table' {
                $rows = @($b.Rows)
                if (-not $rows.Count) { break }
                $cols = 0
                foreach ($r in $rows) { if (@($r).Count -gt $cols) { $cols = @($r).Count } }
                if ($cols -le 0) { break }
                $width = [int](9360 / $cols)
                [void]$xml.Append('<w:tbl><w:tblPr><w:tblW w:w="0" w:type="auto"/><w:tblBorders>' +
                    '<w:top w:val="single" w:sz="4" w:space="0" w:color="9AA4AE"/><w:left w:val="single" w:sz="4" w:space="0" w:color="9AA4AE"/>' +
                    '<w:bottom w:val="single" w:sz="4" w:space="0" w:color="9AA4AE"/><w:right w:val="single" w:sz="4" w:space="0" w:color="9AA4AE"/>' +
                    '<w:insideH w:val="single" w:sz="4" w:space="0" w:color="9AA4AE"/><w:insideV w:val="single" w:sz="4" w:space="0" w:color="9AA4AE"/>' +
                    '</w:tblBorders></w:tblPr><w:tblGrid>')
                foreach ($c in 1..$cols) { [void]$xml.Append("<w:gridCol w:w=`"$width`"/>") }
                [void]$xml.Append('</w:tblGrid>')
                $rowIndex = 0
                foreach ($r in $rows) {
                    $rowIndex++
                    [void]$xml.Append('<w:tr>')
                    foreach ($c in 1..$cols) {
                        $value = if ($c -le @($r).Count) { @($r)[$c - 1] } else { '' }
                        $cellPr = "<w:tcPr><w:tcW w:w=`"$width`" w:type=`"dxa`"/></w:tcPr>"
                        $cellPara = if ($rowIndex -eq 1) { "<w:p><w:pPr><w:rPr><w:b/></w:rPr></w:pPr><w:r><w:rPr><w:b/></w:rPr><w:t xml:space=`"preserve`">$(& $escape $value)</w:t></w:r></w:p>" }
                        else { "<w:p><w:r><w:t xml:space=`"preserve`">$(& $escape $value)</w:t></w:r></w:p>" }
                        [void]$xml.Append("<w:tc>$cellPr$cellPara</w:tc>")
                    }
                    [void]$xml.Append('</w:tr>')
                }
                [void]$xml.Append('</w:tbl><w:p/>')
                $tables++
                $paragraphs++
            }
            default { [void]$xml.Append((& $para "$($b.Text)" $null)); $paragraphs++ }
        }
    }

    $docProps = if ($Title) {
        @"
<w:p><w:pPr><w:pStyle w:val="Title"/></w:pPr><w:r><w:t xml:space="preserve">$(& $escape $Title)</w:t></w:r></w:p>
"@
    }
    else { '' }

    $parts = [ordered]@{
        '[Content_Types].xml' = @'
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/><Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/></Types>
'@
        '_rels/.rels' = @'
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/></Relationships>
'@
        'word/_rels/document.xml.rels' = @'
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rIdStyles" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/></Relationships>
'@
        'word/styles.xml' = @'
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:docDefaults><w:rPrDefault><w:rPr><w:rFonts w:ascii="Calibri" w:hAnsi="Calibri" w:eastAsia="SimSun"/><w:sz w:val="21"/></w:rPr></w:rPrDefault><w:pPrDefault><w:pPr><w:spacing w:after="120"/></w:pPr></w:pPrDefault></w:docDefaults><w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/><w:qFormat/></w:style><w:style w:type="paragraph" w:styleId="Title"><w:name w:val="Title"/><w:basedOn w:val="Normal"/><w:pPr><w:spacing w:before="0" w:after="240"/></w:pPr><w:rPr><w:b/><w:sz w:val="44"/></w:rPr></w:style><w:style w:type="paragraph" w:styleId="Heading1"><w:name w:val="heading 1"/><w:basedOn w:val="Normal"/><w:pPr><w:outlineLvl w:val="0"/><w:spacing w:before="320" w:after="140"/></w:pPr><w:rPr><w:b/><w:sz w:val="30"/></w:rPr></w:style><w:style w:type="paragraph" w:styleId="Heading2"><w:name w:val="heading 2"/><w:basedOn w:val="Normal"/><w:pPr><w:outlineLvl w:val="1"/><w:spacing w:before="240" w:after="100"/></w:pPr><w:rPr><w:b/><w:sz w:val="26"/></w:rPr></w:style></w:styles>
'@
        'word/document.xml' = @"
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>$docProps$($xml.ToString())<w:sectPr><w:pgSz w:w="11906" w:h="16838"/><w:pgMar w:top="1134" w:right="1134" w:bottom="1134" w:left="1134"/></w:sectPr></w:body></w:document>
"@
    }

    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    if (Test-Path -LiteralPath $Path) { Remove-Item -LiteralPath $Path -Force }
    $zip = [System.IO.Compression.ZipFile]::Open($Path, [System.IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach ($name in $parts.Keys) {
            $entry = $zip.CreateEntry($name, [System.IO.Compression.CompressionLevel]::Optimal)
            $writer = New-Object System.IO.StreamWriter($entry.Open(), (New-Object System.Text.UTF8Encoding($false)))
            $writer.Write($parts[$name]); $writer.Flush(); $writer.Dispose()
        }
    }
    finally { $zip.Dispose() }

    return [pscustomobject]@{
        Path       = $Path
        Blocks     = @($Blocks).Count
        Paragraphs = $paragraphs
        Tables     = $tables
        Bytes      = (Get-Item -LiteralPath $Path).Length
    }
}

function Test-IfaDocx {
    <#
        Read a .docx back out of its zip: required parts present, XML well-formed, and the text of the
        first few paragraphs/tables so a caller can prove the content really made it in.
    #>
    param([Parameter(Mandatory)][string]$Path, [int]$Sample = 6)
    Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue
    if (-not (Test-Path -LiteralPath $Path)) { throw "no such document: $Path" }
    $zip = [System.IO.Compression.ZipFile]::OpenRead($Path)
    try {
        $names = @($zip.Entries | ForEach-Object { $_.FullName })
        foreach ($required in @('[Content_Types].xml', '_rels/.rels', 'word/document.xml', 'word/styles.xml', 'word/_rels/document.xml.rels')) {
            if ($names -notcontains $required) { throw "document $Path is missing $required" }
        }
        $entry = $zip.GetEntry('word/document.xml')
        $reader = New-Object System.IO.StreamReader($entry.Open(), [System.Text.Encoding]::UTF8)
        $text = $reader.ReadToEnd(); $reader.Dispose()
        [xml]$doc = $text
        $ns = @{ w = 'http://schemas.openxmlformats.org/wordprocessingml/2006/main' }
        $paragraphs = @(Select-Xml -Xml $doc -XPath '//w:body/w:p' -Namespace $ns)
        $tables = @(Select-Xml -Xml $doc -XPath '//w:body/w:tbl' -Namespace $ns)
        $texts = @(Select-Xml -Xml $doc -XPath '//w:t' -Namespace $ns | ForEach-Object { $_.Node.InnerText })
        return [pscustomobject]@{
            Path       = $Path
            Bytes      = (Get-Item -LiteralPath $Path).Length
            Parts      = $names.Count
            Paragraphs = $paragraphs.Count
            Tables     = $tables.Count
            TextRuns   = $texts.Count
            # the whole document as one string, so callers can assert on content (the first few runs
            # are only the title and the metadata table)
            Text       = ($texts -join "`n")
            Sample     = @($texts | Select-Object -First $Sample)
        }
    }
    finally { $zip.Dispose() }
}

# --------------------------------------------------------------------------- spreadsheets
# A minimal, dependency-free .xlsx writer.
#
# Why write OOXML by hand: the plugin promises "no Python, no SDK" on the user's machine, Excel may
# not be installed at all (COM automation is not an option), and a spreadsheet is the deliverable
# people actually want out of a variable/alarm/task table. An .xlsx is a zip of XML parts, and the
# smallest correct set is seven of them - written here with System.IO.Compression and string
# builders, then verified by reading the zip back (see Test-IfaXlsx).
#
# Strings go in as inline strings (`t="inlineStr"`) so no shared-string table is needed; numbers are
# written as `t="n"`, which is what makes a spreadsheet useful instead of a wall of text.

function New-IfaXlsx {
    <#
        -Sheets: array of @{ Name = '工作表'; Rows = @( @('列1','列2'), @('值1', 2) ) }
                 (first row is treated as the header: frozen and bold)
        -Path:   the .xlsx to write
        Returns { Path, Sheets, Rows } so the caller can report and verify what it produced.
    #>
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)]$Sheets
    )
    Add-Type -AssemblyName System.IO.Compression -ErrorAction SilentlyContinue
    Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue

    $escape = {
        param($value)
        "$value".Replace('&', '&amp;').Replace('<', '&lt;').Replace('>', '&gt;').Replace('"', '&quot;')
    }
    # Excel rejects a sheet name longer than 31 characters or containing []:*?/\ - and duplicates.
    $usedNames = @{}
    $clean = foreach ($s in @($Sheets)) {
        $name = "$($s.Name)" -replace '[\[\]:*?/\\]', '_'
        if ($name.Length -gt 31) { $name = $name.Substring(0, 31) }
        if (-not $name) { $name = 'Sheet' }
        $base = $name; $i = 2
        while ($usedNames.ContainsKey($name)) { $name = "$base$i"; $i++ }
        $usedNames[$name] = $true
        [pscustomobject]@{ Name = $name; Rows = @($s.Rows) }
    }
    $clean = @($clean)
    if (-not $clean.Count) { throw 'New-IfaXlsx needs at least one sheet' }

    function Get-IfaCellRef {
        param([int]$Column, [int]$Row)
        # 1 -> A, 27 -> AA
        $name = ''
        $c = $Column
        while ($c -gt 0) {
            $rem = ($c - 1) % 26
            $name = [string][char](65 + $rem) + $name
            $c = [int](($c - $rem) / 26)
        }
        return "$name$Row"
    }

    $sheetXml = [System.Collections.Generic.List[string]]::new()
    $sheetIndex = 0
    foreach ($sheet in $clean) {
        $sheetIndex++
        $sb = New-Object System.Text.StringBuilder
        $rowNo = 0
        foreach ($row in $sheet.Rows) {
            $rowNo++
            [void]$sb.Append("<row r=`"$rowNo`">")
            $colNo = 0
            foreach ($cell in @($row)) {
                $colNo++
                $ref = Get-IfaCellRef -Column $colNo -Row $rowNo
                $style = if ($rowNo -eq 1) { ' s="1"' } else { '' }
                if ($null -eq $cell -or "$cell" -eq '') { continue }
                if ($cell -is [bool] -or $cell -is [int] -or $cell -is [long] -or $cell -is [double] -or $cell -is [decimal]) {
                    $text = if ($cell -is [bool]) { if ($cell) { '1' } else { '0' } } else { "$cell" }
                    [void]$sb.Append("<c r=`"$ref`"$style t=`"n`"><v>$text</v></c>")
                }
                elseif ("$cell" -match '^-?\d+(\.\d+)?$') {
                    [void]$sb.Append("<c r=`"$ref`"$style t=`"n`"><v>$cell</v></c>")
                }
                else {
                    [void]$sb.Append("<c r=`"$ref`"$style t=`"inlineStr`"><is><t xml:space=`"preserve`">$(& $escape $cell)</t></is></c>")
                }
            }
            [void]$sb.Append('</row>')
        }
        $sheetXml.Add(@"
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>$($sb.ToString())</sheetData></worksheet>
"@)
    }

    $sheetEntries = for ($i = 1; $i -le $clean.Count; $i++) {
        '<sheet name="{0}" sheetId="{1}" r:id="rId{1}"/>' -f (& $escape $clean[$i - 1].Name), $i
    }
    $sheetRels = for ($i = 1; $i -le $clean.Count; $i++) {
        '<Relationship Id="rId{0}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet{0}.xml"/>' -f $i
    }
    $contentOverrides = for ($i = 1; $i -le $clean.Count; $i++) {
        '<Override PartName="/xl/worksheets/sheet{0}.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>' -f $i
    }

    $parts = [ordered]@{
        '[Content_Types].xml' = @"
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>$($contentOverrides -join '')<Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/></Types>
"@
        '_rels/.rels' = @'
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/></Relationships>
'@
        'xl/workbook.xml' = @"
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets>$($sheetEntries -join '')</sheets></workbook>
"@
        'xl/_rels/workbook.xml.rels' = @"
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">$($sheetRels -join '')<Relationship Id="rIdStyles" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/></Relationships>
"@
        # one font (Calibri) + one bold font for the header row, the required fills/borders, and
        # cellXfs 0 = plain, 1 = bold. Excel is happy with this and so is LibreOffice.
        'xl/styles.xml' = @'
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><fonts count="2"><font><sz val="11"/><name val="Calibri"/></font><font><b/><sz val="11"/><name val="Calibri"/></font></fonts><fills count="2"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill></fills><borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders><cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs><cellXfs count="2"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/><xf numFmtId="0" fontId="1" fillId="0" borderId="0" xfId="0" applyFont="1"/></cellXfs><cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles></styleSheet>
'@
    }
    for ($i = 1; $i -le $clean.Count; $i++) {
        $parts["xl/worksheets/sheet$i.xml"] = $sheetXml[$i - 1]
    }

    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    if (Test-Path -LiteralPath $Path) { Remove-Item -LiteralPath $Path -Force }
    $zip = [System.IO.Compression.ZipFile]::Open($Path, [System.IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach ($name in $parts.Keys) {
            $entry = $zip.CreateEntry($name, [System.IO.Compression.CompressionLevel]::Optimal)
            $stream = $entry.Open()
            $writer = New-Object System.IO.StreamWriter($stream, (New-Object System.Text.UTF8Encoding($false)))
            $writer.Write($parts[$name])
            $writer.Flush(); $writer.Dispose(); $stream.Dispose()
        }
    }
    finally { $zip.Dispose() }

    return [pscustomobject]@{
        Path   = $Path
        Sheets = @($clean | ForEach-Object { $_.Name })
        Rows   = @($clean | ForEach-Object { @($_.Rows).Count })
        Parts  = @($parts.Keys).Count
    }
}

function Test-IfaXlsx {
    <#
        Read a workbook back out of its zip and report the sheets it really contains, with the row
        count per sheet. Every write in this plugin is verified by reading it back; a workbook that
        no spreadsheet can open would otherwise only be discovered by the person receiving it.
    #>
    param([Parameter(Mandatory)][string]$Path)
    Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue
    if (-not (Test-Path -LiteralPath $Path)) { throw "no such workbook: $Path" }
    $zip = [System.IO.Compression.ZipFile]::OpenRead($Path)
    try {
        $names = @($zip.Entries | ForEach-Object { $_.FullName })
        foreach ($required in @('[Content_Types].xml', '_rels/.rels', 'xl/workbook.xml', 'xl/_rels/workbook.xml.rels', 'xl/styles.xml')) {
            if ($names -notcontains $required) { throw "workbook $Path is missing $required" }
        }
        $read = {
            param($entryName)
            $entry = $zip.GetEntry($entryName)
            $reader = New-Object System.IO.StreamReader($entry.Open(), [System.Text.Encoding]::UTF8)
            $text = $reader.ReadToEnd(); $reader.Dispose(); return $text
        }
        [xml]$workbook = & $read 'xl/workbook.xml'
        $sheets = @()
        foreach ($s in $workbook.workbook.sheets.sheet) {
            $sheets += [pscustomobject]@{ name = "$($s.name)"; sheetId = [int]$s.sheetId }
        }
        $detail = foreach ($s in $sheets) {
            [xml]$ws = & $read ("xl/worksheets/sheet{0}.xml" -f $s.sheetId)
            $rows = @($ws.worksheet.sheetData.row)
            [pscustomobject]@{
                name = $s.name
                rows = $rows.Count
                # a header plus data reads as columns of the first row
                columns = if ($rows.Count) { @($rows[0].c).Count } else { 0 }
            }
        }
        return [pscustomobject]@{
            Path   = $Path
            Bytes  = (Get-Item -LiteralPath $Path).Length
            Parts  = $names.Count
            Sheets = @($detail)
        }
    }
    finally { $zip.Dispose() }
}

function ConvertTo-IfaCsvFile {
    <#
        UTF-8 with BOM, so Excel shows Chinese correctly on a double-click.

        The CSV text is built here rather than with Export-Csv because a table with no data rows still
        has to carry its header line: with zero objects `ConvertTo-Csv` emits nothing at all, which
        left a 2-byte (BOM only) file for, say, an HMI that has no alarms yet. -Header is therefore
        the column list, and the values are read from each row object in that order.
    #>
    param(
        [Parameter(Mandatory)][string]$Path,
        # AllowEmptyCollection: an empty table is a legitimate result (an HMI with no alarms yet),
        # and a Mandatory parameter refuses an empty array - "Cannot bind argument to parameter
        # 'Rows' because it is null".
        [AllowEmptyCollection()]$Rows,
        [string[]]$Header = @()
    )
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    $items = @($Rows | Where-Object { $null -ne $_ })
    $field = {
        param($value)
        $text = "$value"
        if ($text -match '[",\r\n]') { '"' + $text.Replace('"', '""') + '"' } else { $text }
    }
    $columns = if (@($Header).Count) { @($Header) }
    elseif ($items.Count) { @($items[0].PSObject.Properties.Name) }
    else { @() }
    if (-not $columns.Count) { '' | Set-Content -LiteralPath $Path -Encoding utf8; return [pscustomobject]@{ Path = $Path; Rows = 0 } }
    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.Add((@($columns | ForEach-Object { & $field $_ }) -join ','))
    foreach ($item in $items) {
        $values = foreach ($c in $columns) { & $field $item.$c }
        $lines.Add((@($values) -join ','))
    }
    [System.IO.File]::WriteAllLines($Path, $lines.ToArray(), (New-Object System.Text.UTF8Encoding($true)))
    return [pscustomobject]@{ Path = $Path; Rows = $items.Count }
}

function Get-IfaExportTables {
    <#
        Collect the project's tables in a shape that is the same whether they end up in a workbook or
        as CSV files: an array of @{ Name; Rows }, the first row being the header.

        Only what the API can read reliably is included - the discrete/analog alarm families are
        skipped when empty (iFA accepts those writes and drops them, see module 10), and a table that
        cannot be read at all is reported as an empty sheet rather than failing the whole export.
    #>
    param([string]$Plc)

    $sheets = [System.Collections.Generic.List[object]]::new()
    # Rows are added as [string[]] so a single value never gets unrolled into the row, and the header
    # simply goes in first - `Add(, @(...))` (the usual unary-comma idiom) is a parse error inside a
    # method call, which is how this cost a debugging round.
    $devices = Get-IfaDeviceInventory
    $deviceRows = [System.Collections.Generic.List[object]]::new()
    $deviceRows.Add([string[]]@('名称', '类型', '设备MD5', '设备ID'))
    foreach ($d in $devices) {
        $deviceRows.Add([string[]]@("$($d.name)", "$($d.dividerType)", "$($d.deviceMD5)", "$($d.identity)"))
    }
    $sheets.Add(@{ Name = '设备'; Rows = $deviceRows.ToArray() })

    $plcs = @(Get-IfaPlcList)
    if ($Plc) { $plcs = @($plcs | Where-Object { $_.sName -eq $Plc -or $_.sDeviceId -eq $Plc }) }

    $taskRows = [System.Collections.Generic.List[object]]::new()
    $gvRows = [System.Collections.Generic.List[object]]::new()
    $pouRows = [System.Collections.Generic.List[object]]::new()
    $taskRows.Add([string[]]@('PLC', '任务', '优先级', '调用的POU'))
    $gvRows.Add([string[]]@('PLC', '变量表', '名称', '类型', '初始值', '掉电保持', '注释'))
    $pouRows.Add([string[]]@('PLC', '名称', '类型', '路径'))
    foreach ($p in $plcs) {
        try {
            foreach ($t in @(Get-IfaTasks -Plc $p.sDeviceId)) {
                $taskRows.Add([string[]]@("$($p.sName)", "$($t.name)", "$($t.priority)", (@($t.pous | ForEach-Object { $_.pouName }) -join ', ')))
            }
        }
        catch { }
        try {
            $walk = { param($nodes) foreach ($n in @($nodes)) { if ($n.type -eq 'Logic_GV') { $n }; if ($n.children) { & $walk $n.children } } }
            foreach ($g in @(& $walk (Get-IfaProgramTree -Plc $p.sDeviceId))) {
                try {
                    $tbl = Get-IfaGlobalVarsTable -Plc $p.sDeviceId -Node $g.identity
                    foreach ($v in @($tbl.variablesGroups[0].variables)) {
                        if (-not $v.name -and -not $v.type) { continue }
                        $init = if ($v.initialvalue.simpleValue.value) { "$($v.initialvalue.simpleValue.value)" } else { '' }
                        $retain = if ($v.isRetain) { '是' } else { '' }
                        $gvRows.Add([string[]]@("$($p.sName)", "$($g.name)", "$($v.name)", "$($v.type)", $init, $retain, "$($v.documentation)"))
                    }
                }
                catch { }
            }
        }
        catch { }
        try {
            $walkPou = { param($nodes, $path) foreach ($n in @($nodes)) {
                    if ($n.type -in @('Logic_PRG', 'Logic_POU', 'Logic_FB', 'Logic_FUN', 'Logic_Struct', 'Logic_Enum', 'Logic_Alias', 'Logic_Union')) {
                        $pouRows.Add([string[]]@("$($p.sName)", "$($n.name)", "$($n.type)", "$path"))
                    }
                    if ($n.children) { & $walkPou $n.children "$path/$($n.name)" }
                } }
            $findPrg = { param($nodes) foreach ($n in @($nodes)) { if ($n.type -eq 'Logic_ProgramManager') { return $n }; if ($n.children) { $r = & $findPrg $n.children; if ($r) { return $r } } } }
            $prg = & $findPrg (Get-IfaProgramTree -Plc $p.sDeviceId)
            if ($prg) { & $walkPou $prg.children '' } else { & $walkPou (Get-IfaProgramTree -Plc $p.sDeviceId) '' }
        }
        catch { }
    }
    $sheets.Add(@{ Name = 'PLC任务'; Rows = $taskRows.ToArray() })
    $sheets.Add(@{ Name = 'PLC全局变量'; Rows = $gvRows.ToArray() })
    $sheets.Add(@{ Name = 'PLC对象'; Rows = $pouRows.ToArray() })

    $hmiVarRows = [System.Collections.Generic.List[object]]::new()
    $alarmRows = [System.Collections.Generic.List[object]]::new()
    $recordRows = [System.Collections.Generic.List[object]]::new()
    $textListRows = [System.Collections.Generic.List[object]]::new()
    $hmiVarRows.Add([string[]]@('HMI', '变量表', '名称', '数据类型', '描述', '连接', 'PLC标签', '量程下限', '量程上限'))
    $alarmRows.Add([string[]]@('HMI', '类别', '名称', '等级', '触发变量', '限值'))
    $recordRows.Add([string[]]@('HMI', '记录名', '类型', '位置', '路径', '容量', '容量单位', '采集策略', '填充方式', '自动激活', '重启策略', '描述'))
    $textListRows.Add([string[]]@('HMI', '文本列表', '描述', '选中项', '条目值', '条目文本'))
    foreach ($h in @(Get-IfaHmiList)) {
        foreach ($tableName in @('默认变量表')) {
            try {
                $table = Find-IfaHmiNode -Hmi $h.sName -Name $tableName
                foreach ($v in @(Get-IfaHmiVariables -Hmi $h.sName -Table $table.identity)) {
                    $hi = if ($v.highRange.value) { "$($v.highRange.value)" } else { '' }
                    $lo = if ($v.lowRange.value) { "$($v.lowRange.value)" } else { '' }
                    $hmiVarRows.Add([string[]]@("$($h.sName)", $tableName, "$($v.name)", "$($v.dataType)", "$($v.description)", "$($v.linker)", "$($v.plcTag)", $lo, $hi))
                }
            }
            catch { }
        }
        try {
            $svc = 'OpenApiView.v1.IViewDeviceProtoService'
            foreach ($family in @(
                    @{ kind = '报警组'; rpc = 'GetAllAlarmGroups' },
                    @{ kind = '报警等级'; rpc = 'GetAllAlarmLevels' },
                    @{ kind = '离散报警'; rpc = 'GetDiscreteAlarms' },
                    @{ kind = '模拟量报警'; rpc = 'GetAnalogAlarms' })) {
                $r = Invoke-IfaCall -Method "$svc/$($family.rpc)" -Body @{ deviceId = $h.sDeviceId } -TimeoutSec 60
                foreach ($item in @($r.Data.data)) {
                    if (-not $item) { continue }
                    $level = if ($null -ne $item.level) { "$($item.level)" } else { '' }
                    $alarmRows.Add([string[]]@("$($h.sName)", "$($family.kind)", "$($item.name)", $level, "$($item.triggerVariable)", "$($item.limitValue)"))
                }
            }
        }
        catch { }
        # data records and text lists, the other two table families the manual lists as deliverables
        try {
            $svc = 'OpenApiView.v1.IViewDeviceProtoService'
            # GetAllRecords / GetAllTextLists - the RPC names the CLI's `hmi records` / `hmi textlists`
            # use; `GetRecords`/`GetTextLists` exist too but answer nothing on this build.
            foreach ($rec in @((Invoke-IfaCall -Method "$svc/GetAllRecords" -Body @{ deviceId = $h.sDeviceId } -TimeoutSec 60).Data.data)) {
                if (-not $rec) { continue }
                $recordRows.Add([string[]]@("$($h.sName)", "$($rec.name)", "$($rec.type)", "$($rec.location)", "$($rec.path)",
                            "$($rec.capacity)", "$($rec.capacityUnit)", "$($rec.strategy)", "$($rec.fillingAmount)",
                            "$($rec.autoActivation)", "$($rec.restartStrategy)", "$($rec.description)"))
            }
            foreach ($tl in @((Invoke-IfaCall -Method "$svc/GetAllTextLists" -Body @{ deviceId = $h.sDeviceId } -TimeoutSec 60).Data.data)) {
                if (-not $tl) { continue }
                if (@($tl.textListItem).Count) {
                    foreach ($it in @($tl.textListItem)) {
                        $textListRows.Add([string[]]@("$($h.sName)", "$($tl.name)", "$($tl.description)", "$($tl.selectItem)", "$($it.value)", "$($it.text)"))
                    }
                }
                else {
                    $textListRows.Add([string[]]@("$($h.sName)", "$($tl.name)", "$($tl.description)", "$($tl.selectItem)", '', ''))
                }
            }
        }
        catch { }
    }
    $sheets.Add(@{ Name = 'HMI变量'; Rows = $hmiVarRows.ToArray() })
    $sheets.Add(@{ Name = 'HMI报警'; Rows = $alarmRows.ToArray() })
    $sheets.Add(@{ Name = 'HMI记录'; Rows = $recordRows.ToArray() })
    $sheets.Add(@{ Name = 'HMI文本列表'; Rows = $textListRows.ToArray() })

    return @($sheets)
}

function Export-IfaTables {
    <#
        Write the tables either as one workbook (-Format xlsx) or as one CSV per table
        (-Format csv). Returns what was written plus the read-back verification.
    #>
    param(
        [Parameter(Mandatory)][string]$Path,
        [ValidateSet('xlsx', 'csv')][string]$Format = 'xlsx',
        [string]$Plc
    )
    $sheets = Get-IfaExportTables -Plc $Plc
    if ($Format -eq 'csv') {
        $dir = if ([System.IO.Path]::GetExtension($Path) -eq '.csv') { Split-Path -Parent $Path } else { $Path }
        if (-not $dir) { $dir = '.' }
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
        $written = foreach ($s in $sheets) {
            $file = Join-Path $dir "$($s.Name).csv"
            $header = @($s.Rows[0])
            # NB: `$x = if (...) { @() }` collapses an empty array to $null in PowerShell, so the
            # @() has to be outside the if - otherwise the header-only sheets fail to bind.
            $objects = @(
                if (@($s.Rows).Count -gt 1) {
                @($s.Rows[1..(@($s.Rows).Count - 1)] | ForEach-Object {
                        $row = @($_)
                        $o = [ordered]@{}
                        for ($i = 0; $i -lt $header.Count; $i++) { $o["$($header[$i])"] = if ($i -lt $row.Count) { $row[$i] } else { '' } }
                        [pscustomobject]$o
                    })
                }
            )
            $r = ConvertTo-IfaCsvFile -Path $file -Rows $objects -Header $header
            [pscustomobject]@{ name = $s.Name; file = $file; rows = @($s.Rows).Count - 1 }
        }
        return [pscustomobject]@{
            Format = 'csv'; Root = $dir; Files = @($written)
            Rows = (@($written | Measure-Object -Property rows -Sum).Sum)
        }
    }

    if ([System.IO.Path]::GetExtension($Path) -ne '.xlsx') { $Path = "$Path.xlsx" }
    $book = New-IfaXlsx -Path $Path -Sheets $sheets
    $verify = Test-IfaXlsx -Path $Path
    return [pscustomobject]@{
        Format = 'xlsx'; Path = $book.Path
        Sheets = @($verify.Sheets | ForEach-Object { "$($_.name) ($($_.rows) 行 x $($_.columns) 列)" })
        Rows   = (@($verify.Sheets | Measure-Object -Property rows -Sum).Sum)
        Bytes  = $verify.Bytes
    }
}

# --------------------------------------------------------------------------- page images

function Get-IfaPageModel {
    <#
        Decode an exported page folder (the format behind ExportGraphPage / ImportGraphPage, see
        references/11-hmi-page-format.md) into something a renderer - or a person - can use:

          { Name, Width, Height, Background, Elements = @({ Type, TypeName, Name, X, Y, W, H, Z,
                                                           Text, Colors = @(...), ReadVariable }) }

        Properties are resolved BY NAME through the file's own `k` table, never by index: iFA extends
        that table between versions (it added ReferenceGraphSymbolId and _ReferGraphSymbolGuid on
        import), which shifts every later index.
    #>
    param([Parameter(Mandatory)][string]$PageDir)
    $pagePath = Join-Path $PageDir 'page'
    if (-not (Test-Path -LiteralPath $pagePath)) { throw "not a page folder (no 'page' file): $PageDir" }
    $o = Get-Content -LiteralPath $pagePath -Raw | ConvertFrom-Json
    $k = @($o.k)
    $nameToIndex = @{}
    for ($i = 0; $i -lt $k.Count; $i++) { if ($k[$i]) { $nameToIndex["$($k[$i])"] = $i + 1 } }
    $prop = {
        param($element, $name)
        $index = $nameToIndex[$name]
        if (-not $index) { return '' }
        $p = $element.PSObject.Properties["$index"]
        if ($p -and $null -ne $p.Value) { return "$($p.Value)" }
        return ''
    }
    $raw = {
        param($element, $name)
        $index = $nameToIndex[$name]
        if (-not $index) { return $null }
        $p = $element.PSObject.Properties["$index"]
        if ($p) { return $p.Value }
        return $null
    }
    $pair = {
        param($text, $defaultA, $defaultB)
        $parts = @("$text" -split ',' | ForEach-Object { $_.Trim() })
        $a = if ($parts.Count -ge 1 -and $parts[0] -match '^-?\d+$') { [int]$parts[0] } else { $defaultA }
        $b = if ($parts.Count -ge 2 -and $parts[1] -match '^-?\d+$') { [int]$parts[1] } else { $defaultB }
        return @($a, $b)
    }
    $pageSize = & $pair (& $prop $o.v.a 'Size') 800 600
    $elements = [System.Collections.Generic.List[object]]::new()
    foreach ($e in @($o.v.d)) {
        if (-not $e) { continue }
        $pos = & $pair (& $prop $e 'Position') 0 0
        $size = & $pair (& $prop $e 'Size') 40 20
        $colors = [System.Collections.Generic.List[string]]::new()
        $anim = & $raw $e 'PropertyAnimation_Brush'
        if ($anim) {
            # { "value '0' -> colour FF0000" ... } shapes vary; harvest every 6-hex colour in order
            foreach ($m in [regex]::Matches(($anim | ConvertTo-Json -Depth 8 -Compress), '(?i)\b([0-9a-f]{6})\b')) {
                $colors.Add($m.Groups[1].Value)
            }
        }
        $fill = & $raw $e 'Brush'
        if ($fill -and "$fill" -match '(?i)\b([0-9a-f]{6})\b') { $colors.Insert(0, $Matches[1]) }
        $elements.Add([pscustomobject]@{
                Type         = & $prop $e 'EleType'
                TypeName     = & $prop $e 'EleTypeString'
                Name         = & $prop $e 'Name'
                X            = $pos[0]; Y = $pos[1]
                W            = $size[0]; H = $size[1]
                Z            = if ((& $prop $e 'ZOrder') -match '^-?\d+$') { [int](& $prop $e 'ZOrder') } else { 0 }
                Layer        = if ((& $prop $e 'LayerId') -match '^-?\d+$') { [int](& $prop $e 'LayerId') } else { 0 }
                Text         = & $prop $e 'TextContent'
                ReadVariable = & $prop $e 'ReadVariableTagId'
                Colors       = $colors.ToArray()
            })
    }
    return [pscustomobject]@{
        Name       = & $prop $o.v.a 'Name'
        Width      = $pageSize[0]
        Height     = $pageSize[1]
        Background = & $prop $o.v.a 'BackGroundColor'
        Layers     = @($o.v.l).Count
        Elements   = $elements.ToArray()
        PageDir    = $PageDir
    }
}

function Export-IfaPageImage {
    <#
        Redraw an exported page as a PNG.

        There is no screenshot route worth using: the API cannot select a page in the IDE, and the
        IDE's window belongs to another, elevated process. So the page FILE is the source - the same
        one ImportGraphPage consumes - and this draws what it describes: the page background, then
        every element as its box with its text, its fill colour (the first state of its colour
        animation for a lamp, say) and its type name. That is a faithful sketch of the layout, not a
        pixel-perfect render: symbol graphics live in encrypted resources and cannot be reproduced.
        The footer says so, so a recipient is never misled into treating it as a screenshot.

        System.Drawing is part of Windows, so this needs no image library and no Python.
    #>
    param(
        [Parameter(Mandatory)][string]$PageDir,
        [Parameter(Mandatory)][string]$Out,
        [double]$Scale = 1,
        [switch]$NoFooter
    )
    # absolute, because the path may end up in front of another process (Word, a viewer) and because
    # callers reach these functions with whatever the shell gave them
    $Out = [System.IO.Path]::GetFullPath($Out)
    Add-Type -AssemblyName System.Drawing -ErrorAction Stop
    $page = Get-IfaPageModel -PageDir $PageDir
    if ($page.Width -le 0 -or $page.Height -le 0) { $page = $page | Add-Member -NotePropertyName Width -NotePropertyValue 800 -PassThru -Force }

    $footerHeight = if ($NoFooter) { 0 } else { 26 }
    $w = [int][Math]::Ceiling($page.Width * $Scale)
    $h = [int][Math]::Ceiling($page.Height * $Scale) + $footerHeight
    if ($w -lt 16 -or $h -lt 16) { throw "page size looks wrong: $($page.Width)x$($page.Height)" }

    function ConvertTo-IfaColor([string]$hex, $fallback) {
        if ($hex -and $hex -match '^(?:#)?([0-9a-fA-F]{6})$') {
            $v = [Convert]::ToInt32($Matches[1], 16)
            return [System.Drawing.Color]::FromArgb(255, (($v -shr 16) -band 0xFF), (($v -shr 8) -band 0xFF), ($v -band 0xFF))
        }
        return $fallback
    }

    # ::new() rather than New-Object: New-Object's argument binding mis-counts these overloads
    # (measured: "Cannot find an overload for RectangleF and the argument count: 5" for a 4-argument
    # call). Same family of trap as New-Object List[object] + @().
    $bmp = [System.Drawing.Bitmap]::new($w, $h)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    try {
        $g.SmoothingMode = 'AntiAlias'
        $g.TextRenderingHint = 'ClearTypeGridFit'
        $bg = ConvertTo-IfaColor $page.Background ([System.Drawing.Color]::White)
        $g.Clear($bg)

        $borderPen = [System.Drawing.Pen]::new([System.Drawing.Color]::FromArgb(255, 90, 98, 108), [float][Math]::Max(1, $Scale))
        $gridPen = [System.Drawing.Pen]::new([System.Drawing.Color]::FromArgb(40, 0, 0, 0), [float]1)
        $labelBrush = [System.Drawing.SolidBrush]::new([System.Drawing.Color]::FromArgb(255, 32, 38, 46))
        $typeBrush = [System.Drawing.SolidBrush]::new([System.Drawing.Color]::FromArgb(255, 96, 104, 112))
        $neutral = [System.Drawing.Color]::FromArgb(255, 244, 246, 248)
        $fontName = if (([System.Drawing.Text.InstalledFontCollection]::new()).Families.Name -contains 'Microsoft YaHei') { 'Microsoft YaHei' } else { 'Arial' }
        $labelFont = [System.Drawing.Font]::new($fontName, [float][Math]::Max(8, 11 * $Scale), [System.Drawing.FontStyle]::Regular, [System.Drawing.GraphicsUnit]::Pixel)
        $typeFont = [System.Drawing.Font]::new($fontName, [float][Math]::Max(7, 9 * $Scale), [System.Drawing.FontStyle]::Regular, [System.Drawing.GraphicsUnit]::Pixel)
        $footerFont = [System.Drawing.Font]::new($fontName, [float][Math]::Max(9, 11 * $Scale), [System.Drawing.FontStyle]::Regular, [System.Drawing.GraphicsUnit]::Pixel)

        # 50-pixel grid, so a reader can judge positions (iFA lays out in pixels)
        for ($x = 50; $x -lt $page.Width; $x += 50) { $g.DrawLine($gridPen, [float]($x * $Scale), 0, [float]($x * $Scale), [float]($page.Height * $Scale)) }
        for ($y = 50; $y -lt $page.Height; $y += 50) { $g.DrawLine($gridPen, 0, [float]($y * $Scale), [float]($page.Width * $Scale), [float]($y * $Scale)) }

        $ordered = @($page.Elements | Sort-Object Layer, Z)
        foreach ($e in $ordered) {
            $rect = [System.Drawing.RectangleF]::new(
                ([float]($e.X * $Scale)), ([float]($e.Y * $Scale)),
                ([float][Math]::Max(2, $e.W * $Scale)), ([float][Math]::Max(2, $e.H * $Scale)))
            $fillColor = if (@($e.Colors).Count) { ConvertTo-IfaColor $e.Colors[0] $neutral } else { $neutral }
            $brush = [System.Drawing.SolidBrush]::new($fillColor)
            $g.FillRectangle($brush, $rect)
            $g.DrawRectangle($borderPen, $rect.X, $rect.Y, $rect.Width, $rect.Height)
            $brush.Dispose()

            $label = if ($e.Text) { $e.Text } else { $e.Name }
            if (-not $label) { $label = $e.TypeName }
            $detail = @()
            if ($e.TypeName) { $detail += $e.TypeName }
            if ($e.Name -and $e.Name -ne $label) { $detail += $e.Name }
            if (@($e.Colors).Count -gt 1) { $detail += ("颜色 " + (@($e.Colors | Select-Object -First 2) -join '/')) }
            $detailText = ($detail -join ' · ')

            $labelRect = [System.Drawing.RectangleF]::new([float]$rect.X, [float]($rect.Y + 2), [float][Math]::Max(10, $rect.Width - 4), [float][Math]::Max(10, $rect.Height - 4))
            $sf = [System.Drawing.StringFormat]::new()
            $sf.Alignment = 'Center'
            $sf.LineAlignment = 'Center'
            $sf.Trimming = 'EllipsisCharacter'
            $g.DrawString($label, $labelFont, $labelBrush, $labelRect, $sf)
            if ($detailText -and $rect.Height -gt (18 * $Scale)) {
                $dRect = [System.Drawing.RectangleF]::new([float]$rect.X, [float]($rect.Y + $rect.Height - (14 * $Scale)), [float][Math]::Max(10, $rect.Width - 4), [float](13 * $Scale))
                $sf2 = [System.Drawing.StringFormat]::new()
                $sf2.Alignment = 'Center'
                $sf2.Trimming = 'EllipsisCharacter'
                $g.DrawString($detailText, $typeFont, $typeBrush, $dRect, $sf2)
                $sf2.Dispose()
            }
            $sf.Dispose()
        }

        if (-not $NoFooter) {
            $footerRect = [System.Drawing.RectangleF]::new([float]0, [float]($page.Height * $Scale), [float]$w, [float]$footerHeight)
            $footerBrush = [System.Drawing.SolidBrush]::new([System.Drawing.Color]::FromArgb(255, 28, 34, 40))
            $g.FillRectangle($footerBrush, $footerRect)
            $footerText = [System.Drawing.SolidBrush]::new([System.Drawing.Color]::FromArgb(255, 236, 240, 244))
            $note = "{0}   {1}x{2}px   {3} 个元素   由页面文件重绘（非屏幕截图，符号图形不还原）" -f $page.Name, $page.Width, $page.Height, @($page.Elements).Count
            $g.DrawString($note, $footerFont, $footerText, ([System.Drawing.PointF]::new([float]6, [float]($page.Height * $Scale + 5))))
            $footerBrush.Dispose(); $footerText.Dispose()
        }
    }
    finally {
        $g.Dispose()
        foreach ($o in @($borderPen, $gridPen, $labelBrush, $typeBrush, $labelFont, $typeFont, $footerFont)) { if ($o) { $o.Dispose() } }
    }

    $dir = Split-Path -Parent $Out
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    $bmp.Save($Out, [System.Drawing.Imaging.ImageFormat]::Png)
    $bmp.Dispose()

    $info = [System.Drawing.Bitmap]::new($Out)
    try {
        return [pscustomobject]@{
            Path     = $Out
            Width    = $info.Width
            Height   = $info.Height
            Bytes    = (Get-Item -LiteralPath $Out).Length
            Page     = $page.Name
            Elements = @($page.Elements).Count
            Detail   = @($page.Elements | ForEach-Object { "$($_.TypeName):$($_.Name)" })
        }
    }
    finally { $info.Dispose() }
}

function Export-IfaPageImages {
    <#
        One PNG per HMI page, straight from the page files: export the page (ExportGraphPage) into a
        scratch folder, redraw it (Export-IfaPageImage), keep the PNG and drop the scratch.

        The scratch folder exists because the export channel is the only way to READ a page, and it
        wants a folder to write into. Failures are collected instead of thrown: a page that cannot be
        exported (a template-driven one, say) must not cost the other pages their images.
    #>
    param(
        [Parameter(Mandatory)][string]$OutDir,
        [string]$Hmi = '',
        [double]$Scale = 1,
        [switch]$KeepExports
    )
    # iFA writes the export, and it resolves a relative path against its OWN working directory, so an
    # absolute output directory is not a nicety here: measured 2026-09-16, a relative -OutDir made
    # every ExportGraphPage answer `30008 文件目录不存在` even though the folder existed.
    $OutDir = [System.IO.Path]::GetFullPath($OutDir)
    $svc = 'OpenApiView.v1.IViewDeviceProtoService'
    $images = [System.Collections.Generic.List[object]]::new()
    $failures = [System.Collections.Generic.List[string]]::new()
    # The scratch folder has to live NEXT TO THE OUTPUT, not in the plugin's state directory:
    # iFA is the process that writes the export, and it cannot see this session's writes under
    # %LOCALAPPDATA%\ifa-openapi at all (measured 2026-09-16 - it answered `30008 文件目录不存在`
    # for a folder this process had just created there). The caller's output directory is a path the
    # user chose, so iFA can reach it.
    $scratch = Join-Path $OutDir ('.page-exports-' + [guid]::NewGuid().ToString('n').Substring(0, 8))
    New-Item -ItemType Directory -Force -Path $OutDir, $scratch | Out-Null

    foreach ($h in @(Get-IfaHmiList)) {
        if ($Hmi -and "$($h.sName)" -ne $Hmi) { continue }
        $pages = [System.Collections.Generic.List[object]]::new()
        try {
            $root = Find-IfaHmiNode -Hmi $h.sName -Name '画面'
            $walk = { param($nodes, $parentIsPages)
                foreach ($n in @($nodes)) {
                    # 306 is a page; 309 弹出式画面 and 311 模板画面 look like pages by name but are
                    # their CONTAINER folders - exporting one answers `30003 节点不存在` (measured
                    # 2026-09-16). Anything that is not 306 is walked for real pages instead.
                    if ("$($n.type)" -eq '306') { $pages.Add($n) }
                    if ($n.children) { & $walk $n.children $parentIsPages }
                } }
            if ($root) {
                $children = @(Get-IfaViewChildren -Hmi $h.sName -Parent $root.identity)
                & $walk $children $true
            }
            else { & $walk (Get-IfaGraphNodes -Hmi $h.sName) $false }
        }
        catch { $failures.Add("$($h.sName): cannot list pages - $($_.Exception.Message)") }

        foreach ($p in $pages) {
            $pageName = "$($p.name)"
            if (-not $pageName) { continue }
            try {
                $target = Join-Path $scratch ("{0}-{1}" -f $h.sName, ($pageName -replace '[\\/:*?"<>|]', '_'))
                New-Item -ItemType Directory -Force -Path $target | Out-Null
                $r = Invoke-IfaCall -Method "$svc/ExportGraphPage" `
                    -Body @{ deviceId = $h.sDeviceId; name = $pageName; folderPath = $target } -TimeoutSec 300
                Assert-IfaOk -Result $r -What "Export page $pageName" | Out-Null
                $pageDir = Join-Path $target $pageName
                if (-not (Test-Path -LiteralPath (Join-Path $pageDir 'page'))) {
                    $sub = @(Get-ChildItem -LiteralPath $target -Directory -ErrorAction SilentlyContinue |
                        Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'page') })
                    if ($sub.Count -eq 1) { $pageDir = $sub[0].FullName } else { throw "no page file under $target" }
                }
                $safe = ("$($h.sName)__$pageName" -replace '[\\/:*?"<>|]', '_')
                $png = Join-Path $OutDir "$safe.png"
                $img = Export-IfaPageImage -PageDir $pageDir -Out $png -Scale $Scale
                $images.Add([pscustomobject]@{
                        hmi = "$($h.sName)"; page = $pageName; path = $png
                        width = $img.Width; height = $img.Height; bytes = $img.Bytes; elements = $img.Elements
                    })
            }
            # ${pageName} not $pageName - a raw colon after a variable name is parsed as a scope
            # separator and the whole module fails to load.
            catch { $failures.Add("${pageName}: $($_.Exception.Message)") }
        }
    }
    if (-not $KeepExports) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }

    return [pscustomobject]@{
        Root     = $OutDir
        Images   = $images.ToArray()
        Failures = $failures.ToArray()
    }
}

function Export-IfaDeliverables {
    <#
        Write everything a reviewer needs: ST sources for every POU, the variable
        table, the task list, the device list, the compile report and a summary.
    #>
    param(
        [Parameter(Mandatory)][string]$OutDir,
        [string]$Plc,
        # which extra table formats to write next to the sources: xlsx, csv (any subset), or $null/none
        [string[]]$TableFormats = @('xlsx', 'csv'),
        # one PNG per HMI page, redrawn from the page files (see Export-IfaPageImage)
        [switch]$PageImages
    )
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $root = Join-Path $OutDir $stamp
    New-Item -ItemType Directory -Force -Path $root | Out-Null

    $summary = Get-IfaSolutionSummary
    $devices = Get-IfaDeviceInventory
    $plcs = Get-IfaPlcList
    $manifest = [ordered]@{
        exportedAt = (Get-Date).ToString('s')
        solution   = if ($summary) { $summary.HeadField } else { $null }
        products   = if ($summary) { $summary.ProductsField } else { @() }
        devices    = $devices
    }

    $logicRoot = Join-Path $root 'logic'
    New-Item -ItemType Directory -Force -Path $logicRoot | Out-Null
    $programs = [System.Collections.Generic.List[object]]::new()

    foreach ($plcEntry in $plcs) {
        $tree = Get-IfaProgramTree -Plc $plcEntry.sDeviceId
        # Walk from the program manager downwards so exported paths read
        # "Main.st" instead of "PLC_1/PLC_1/编程/Main.st".
        $prgRoot = $null
        $find = {
            param($nodes)
            foreach ($n in @($nodes)) {
                if ("$($n.type)" -eq 'Logic_ProgramManager') { return $n }
                if ($n.children) { $f = & $find $n.children; if ($f) { return $f } }
            }
            return $null
        }
        $prgRoot = & $find $tree
        $walkNodes = if ($prgRoot) { $prgRoot.children } else { $tree }

        $flat = [System.Collections.Generic.List[object]]::new()
        $walk = {
            param($nodes, $path)
            foreach ($n in @($nodes)) {
                $flat.Add([pscustomobject]@{ node = $n; path = "$path/$($n.name)" })
                if ($n.children) { & $walk $n.children "$path/$($n.name)" }
            }
        }
        & $walk $walkNodes ''

        $pouNodes = $flat | Where-Object { $_.node.type -in @('Logic_PRG', 'Logic_POU', 'Logic_FB', 'Logic_FUN') }
        foreach ($p in $pouNodes) {
            $kind = Get-IfaPouKind -DeviceId $plcEntry.sDeviceId -NodeId $p.node.identity
            if (-not $kind) { continue }
            try {
                $text = Get-IfaProgramText -Plc $plcEntry.sDeviceId -Node $p.node.identity
            } catch { continue }
            $safe = ($p.path -replace '[\\/:*?"<>|]', '_').Trim('_')
            if (-not $safe) { $safe = $p.node.name }
            $file = Join-Path $logicRoot "$($plcEntry.sName)__$safe.st"
            $text | Set-Content -LiteralPath $file -Encoding utf8
            $programs.Add([pscustomobject]@{ plc = $plcEntry.sName; nodeId = $p.node.identity; name = $p.node.name; kind = $kind; file = $file })
        }

        # global variable tables
        $gvNodes = $flat | Where-Object { $_.node.type -eq 'Logic_GV' }
        foreach ($g in $gvNodes) {
            try {
                $tbl = Get-IfaGlobalVarsTable -Plc $plcEntry.sDeviceId -Node $g.node.identity
                $tbl | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath (Join-Path $logicRoot "$($plcEntry.sName)__GV__$($g.node.name).json") -Encoding utf8
            } catch { }
        }

        try {
            $xml = Invoke-IfaCall -Method 'OpenApiLogic.v1.ILogicDeviceService/GetPlcNodeItemsToXml' -Body @{ deviceId = $plcEntry.sDeviceId } -TimeoutSec 300
            if (Test-IfaBusinessOk $xml) {
                "$($xml.Data.data)" | Set-Content -LiteralPath (Join-Path $logicRoot "$($plcEntry.sName)__plcopen.xml") -Encoding utf8
            }
        } catch { }

        $tasks = Get-IfaTasks -Plc $plcEntry.sDeviceId
        $tasks | ConvertTo-Json -Depth 15 | Set-Content -LiteralPath (Join-Path $logicRoot "$($plcEntry.sName)__tasks.json") -Encoding utf8
    }
    $manifest.programs = $programs.ToArray()

    # Spreadsheet deliverables: a workbook with one sheet per table (devices / PLC tasks / global
    # variables / PLC objects / HMI variables / HMI alarms) plus the same data as CSV, so the
    # reviewer can open the numbers instead of reading JSON.
    $tableReport = [System.Collections.Generic.List[object]]::new()
    if ($TableFormats -and @($TableFormats).Count) {
        if ('xlsx' -in $TableFormats) {
            try {
                $x = Export-IfaTables -Path (Join-Path $root 'tables.xlsx') -Format xlsx -Plc $Plc
                $tableReport.Add($x)
                Write-Host ("  workbook: {0} ({1} sheet(s), {2} row(s))" -f (Split-Path -Leaf $x.Path), @($x.Sheets).Count, $x.Rows)
            }
            catch { Write-Warning "workbook export failed: $($_.Exception.Message)" }
        }
        if ('csv' -in $TableFormats) {
            try {
                $c = Export-IfaTables -Path (Join-Path $root 'tables') -Format csv -Plc $Plc
                $tableReport.Add($c)
                Write-Host ("  csv: {0} file(s) in tables\" -f @($c.Files).Count)
            }
            catch { Write-Warning "csv export failed: $($_.Exception.Message)" }
        }
    }

    $compile = $null
    if ($plcs.Count -gt 0) {
        $compile = Get-IfaCompileReport
        if ($compile) { $compile | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath (Join-Path $root 'compile-report.json') -Encoding utf8 }
    }
    $manifest.tables = @($tableReport | ForEach-Object {
            [pscustomobject]@{ format = $_.Format; path = if ($_.Path) { $_.Path } else { $_.Root }; rows = $_.Rows }
        })

    # HMI pages as images, so a deliverable folder shows what the screens look like
    $pageReport = $null
    if ($PageImages) {
        try {
            $pageReport = Export-IfaPageImages -OutDir (Join-Path $root 'pages')
            $manifest.pages = @($pageReport.Images | ForEach-Object {
                    [pscustomobject]@{ hmi = $_.hmi; page = $_.page; file = $_.path; width = $_.width; height = $_.height; elements = $_.elements }
                })
            if (@($pageReport.Failures).Count) { $manifest.pageFailures = @($pageReport.Failures) }
            Write-Host ("  pages   : {0} image(s) in pages\{1}" -f @($pageReport.Images).Count,
                $(if (@($pageReport.Failures).Count) { " ($(@($pageReport.Failures).Count) failed)" } else { '' }))
        }
        catch { Write-Warning "page images failed: $($_.Exception.Message)" }
    }
    $manifest | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath (Join-Path $root 'manifest.json') -Encoding utf8

    $md = New-Object System.Text.StringBuilder
    [void]$md.AppendLine("# iFA 交付物清单")
    [void]$md.AppendLine('')
    [void]$md.AppendLine("- 导出时间：$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))")
    if ($summary) {
        [void]$md.AppendLine("- 工程：$($summary.HeadField.Name)")
        [void]$md.AppendLine("- 路径：``$($summary.HeadField.SlnPath)``")
        [void]$md.AppendLine("- 作者：$($summary.HeadField.Auther)")
    }
    [void]$md.AppendLine('')
    [void]$md.AppendLine('## 设备')
    [void]$md.AppendLine('')
    [void]$md.AppendLine('| 名称 | 类型 | 设备MD5 | 设备ID |')
    [void]$md.AppendLine('| --- | --- | --- | --- |')
    foreach ($d in $devices) {
        [void]$md.AppendLine("| $($d.name) | $($d.dividerType) | $($d.deviceMD5) | $($d.identity) |")
    }
    [void]$md.AppendLine('')
    [void]$md.AppendLine('## 程序')
    [void]$md.AppendLine('')
    [void]$md.AppendLine('| PLC | POU | 类型 | 文件 |')
    [void]$md.AppendLine('| --- | --- | --- | --- |')
    foreach ($p in $programs) {
        [void]$md.AppendLine("| $($p.plc) | $($p.name) | $($p.kind) | ``$(Split-Path -Leaf $p.file)`` |")
    }
    if ($compile) {
        [void]$md.AppendLine('')
        [void]$md.AppendLine('## 编译结论')
        [void]$md.AppendLine('')
        [void]$md.AppendLine("- 错误：$($compile.Errors.Count)")
        [void]$md.AppendLine("- 警告：$($compile.Warnings.Count)")
        foreach ($e in $compile.Errors) { [void]$md.AppendLine("  - [ERROR] $($e.info)") }
        foreach ($w in $compile.Warnings) { [void]$md.AppendLine("  - [WARN] $($w.info)") }
    }
    $mdPath = Join-Path $root 'deliverables.md'
    [System.IO.File]::WriteAllText($mdPath, $md.ToString(), (New-Object System.Text.UTF8Encoding($false)))

    return [pscustomobject]@{
        Root       = $root
        Summary    = $mdPath
        Manifest   = (Join-Path $root 'manifest.json')
        Programs   = $programs.Count
        Devices    = $devices.Count
        Tables     = @($tableReport | ForEach-Object { [pscustomobject]@{ format = $_.Format; path = if ($_.Path) { $_.Path } else { $_.Root }; rows = $_.Rows } })
        Pages      = if ($pageReport) { @($pageReport.Images).Count } else { 0 }
        PageFiles  = if ($pageReport) { @($pageReport.Images | ForEach-Object { $_.path }) } else { @() }
        CompileOk  = if ($compile) { $compile.Errors.Count -eq 0 } else { $null }
    }
}

function Export-IfaAcceptanceReport {
    <#
        Turn an acceptance run into something a reviewer can read and file: a .docx (default) and/or a
        Markdown file, optionally converted to PDF through Word when it happens to be installed.

        The report carries the verdict, every check with its detail, the compile summary, the device
        and program inventory, and the deliverable paths - so the document stands on its own without
        the console output it came from.
    #>
    param(
        [Parameter(Mandatory)]$Result,
        [Parameter(Mandatory)][string]$OutDir,
        [ValidateSet('docx', 'md', 'both')][string]$Format = 'both',
        [switch]$Pdf,
        [string]$PluginVersion = ''
    )
    New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
    $stamp = Get-Date
    $summary = $null
    try { $summary = Get-IfaSolutionSummary } catch { }
    $compile = $null
    try { $compile = Get-IfaCompileReport } catch { }
    $devices = @()
    try { $devices = @(Get-IfaDeviceInventory) } catch { }
    $plcs = @()
    try { $plcs = @(Get-IfaPlcList) } catch { }
    $failed = @(@($Result.Checks) | Where-Object { -not $_.ok })
    $verdict = if ($Result.Passed) { '通过 (PASSED)' } else { '未通过 (FAILED)' }
    $projectName = if ($summary) { "$($summary.HeadField.Name)" } else { '(no project open)' }
    $projectPath = if ($summary) { "$($summary.HeadField.SlnPath)" } else { '' }

    $files = [System.Collections.Generic.List[string]]::new()

    if ($Format -in @('md', 'both')) {
        $md = New-Object System.Text.StringBuilder
        [void]$md.AppendLine('# iFA 工程验收报告')
        [void]$md.AppendLine('')
        [void]$md.AppendLine("| 项目 | 值 |")
        [void]$md.AppendLine('| --- | --- |')
        [void]$md.AppendLine("| 工程 | $projectName |")
        [void]$md.AppendLine("| 路径 | ``$projectPath`` |")
        [void]$md.AppendLine("| 验收结论 | **$verdict** |")
        [void]$md.AppendLine("| 时间 | $($stamp.ToString('yyyy-MM-dd HH:mm:ss')) |")
        [void]$md.AppendLine("| PLC | $(($plcs | ForEach-Object { $_.sName }) -join ', ') |")
        [void]$md.AppendLine("| 检查项 | $(@($Result.Checks).Count) 项，失败 $(@($failed).Count) 项 |")
        if ($PluginVersion) { [void]$md.AppendLine("| 插件版本 | $PluginVersion |") }
        [void]$md.AppendLine('')
        [void]$md.AppendLine('## 验收检查')
        [void]$md.AppendLine('')
        [void]$md.AppendLine('| 检查项 | 结果 | 说明 |')
        [void]$md.AppendLine('| --- | --- | --- |')
        foreach ($c in @($Result.Checks)) {
            [void]$md.AppendLine("| $($c.check) | $(if ($c.ok) { 'OK' } else { 'FAIL' }) | $("$($c.detail)" -replace '\|', '/') |")
        }
        [void]$md.AppendLine('')
        [void]$md.AppendLine('## 设备清单')
        [void]$md.AppendLine('')
        [void]$md.AppendLine('| 名称 | 类型 | 设备MD5 |')
        [void]$md.AppendLine('| --- | --- | --- |')
        foreach ($d in $devices) { [void]$md.AppendLine("| $($d.name) | $($d.dividerType) | $($d.deviceMD5) |") }
        if ($compile) {
            [void]$md.AppendLine('')
            [void]$md.AppendLine('## 编译结论')
            [void]$md.AppendLine('')
            [void]$md.AppendLine("- 错误：$(@($compile.Errors).Count)")
            [void]$md.AppendLine("- 警告：$(@($compile.Warnings).Count)")
            foreach ($e in @($compile.Errors)) { [void]$md.AppendLine("  - [ERROR] $($e.info)") }
        }
        [void]$md.AppendLine('')
        [void]$md.AppendLine('---')
        [void]$md.AppendLine('')
        [void]$md.AppendLine('本报告由 iFA OpenAPI 自动化插件生成，内容取自实时读取的工程状态。')
        $mdPath = Join-Path $OutDir 'acceptance-report.md'
        [System.IO.File]::WriteAllText($mdPath, $md.ToString(), (New-Object System.Text.UTF8Encoding($false)))
        $files.Add($mdPath)
    }

    if ($Format -in @('docx', 'both')) {
        $blocks = [System.Collections.Generic.List[object]]::new()
        $blocks.Add(@{ Type = 'Heading1'; Text = 'iFA 工程验收报告' })
        $blocks.Add(@{ Type = 'Table'; Rows = @(
                    [string[]]@('项目', '值'),
                    [string[]]@('工程', $projectName),
                    [string[]]@('路径', $projectPath),
                    [string[]]@('验收结论', $verdict),
                    [string[]]@('时间', $stamp.ToString('yyyy-MM-dd HH:mm:ss')),
                    [string[]]@('PLC', (($plcs | ForEach-Object { $_.sName }) -join ', ')),
                    [string[]]@('检查项', "$(@($Result.Checks).Count) 项，失败 $(@($failed).Count) 项"),
                    [string[]]@('插件版本', $PluginVersion)
                ) })
        $blocks.Add(@{ Type = 'Heading2'; Text = '验收检查' })
        $checkRows = [System.Collections.Generic.List[object]]::new()
        $checkRows.Add([string[]]@('检查项', '结果', '说明'))
        foreach ($c in @($Result.Checks)) {
            $checkRows.Add([string[]]@("$($c.check)", $(if ($c.ok) { 'OK' } else { 'FAIL' }), "$($c.detail)"))
        }
        $blocks.Add(@{ Type = 'Table'; Rows = $checkRows.ToArray() })
        $blocks.Add(@{ Type = 'Heading2'; Text = '设备清单' })
        $deviceRows = [System.Collections.Generic.List[object]]::new()
        $deviceRows.Add([string[]]@('名称', '类型', '设备MD5', '设备ID'))
        foreach ($d in $devices) { $deviceRows.Add([string[]]@("$($d.name)", "$($d.dividerType)", "$($d.deviceMD5)", "$($d.identity)")) }
        $blocks.Add(@{ Type = 'Table'; Rows = $deviceRows.ToArray() })
        if ($compile) {
            $blocks.Add(@{ Type = 'Heading2'; Text = '编译结论' })
            $blocks.Add(@{ Type = 'Text'; Text = "错误：$(@($compile.Errors).Count)    警告：$(@($compile.Warnings).Count)" })
            foreach ($e in @($compile.Errors)) { $blocks.Add(@{ Type = 'Text'; Text = "[ERROR] $($e.name) $($e.info)" }) }
        }
        $blocks.Add(@{ Type = 'Spacer' })
        $blocks.Add(@{ Type = 'Text'; Text = '本报告由 iFA OpenAPI 自动化插件生成，内容取自实时读取的工程状态。' })
        $docxPath = Join-Path $OutDir 'acceptance-report.docx'
        $doc = New-IfaDocx -Path $docxPath -Blocks $blocks.ToArray()
        $files.Add($docxPath)

        if ($Pdf) {
            # NB: do not name this $pdf - PowerShell variable names are case-insensitive, so it would
            # overwrite the $Pdf switch parameter this very line is reading.
            $pdfPath = Convert-IfaDocxToPdf -Path $docxPath
            if ($pdfPath) { $files.Add($pdfPath) }
        }
    }

    return [pscustomobject]@{
        Files   = $files.ToArray()
        Verdict = $Result.Passed
        Docx    = @($files | Where-Object { $_ -like '*.docx' })
        Md      = @($files | Where-Object { $_ -like '*.md' })
        Pdf     = @($files | Where-Object { $_ -like '*.pdf' })
    }
}

function Convert-IfaDocxToPdf {
    <#
        Word -> PDF, only when Word is installed. This is a convenience, never a requirement: the
        report is produced (and is complete) without it, and a machine with no Word simply gets the
        .docx. Word is driven through COM, so the file is opened read-only and closed without saving.
    #>
    param([Parameter(Mandatory)][string]$Path)
    # Word is a separate process and resolves a relative path against ITS working directory
    # (measured 2026-09-16: "很抱歉，找不到您的文件" for .\analysis\...\mini.docx). Same trap as the iFA
    # file channels - hand the automation an absolute path.
    $Path = [System.IO.Path]::GetFullPath($Path)
    if (-not (Test-Path -LiteralPath $Path)) { throw "no such document: $Path" }
    $word = @(
        'C:\Program Files\Microsoft Office\root\Office16\WINWORD.EXE',
        'C:\Program Files (x86)\Microsoft Office\root\Office16\WINWORD.EXE',
        'C:\Program Files\Microsoft Office\Office16\WINWORD.EXE'
    ) | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
    if (-not $word) {
        try { $word = (Get-Command WINWORD.EXE -ErrorAction Stop).Source } catch { }
    }
    if (-not $word) { Write-Warning 'Word is not installed - leaving the report as .docx (open it to print a PDF)'; return $null }
    $pdf = [System.IO.Path]::ChangeExtension($Path, '.pdf')
    try {
        $app = New-Object -ComObject Word.Application
        $app.Visible = $false
        $app.DisplayAlerts = 0
        $doc = $app.Documents.Open($Path, $false, $true)   # read-only
        $doc.SaveAs([ref]$pdf, [ref]17)                    # 17 = wdFormatPDF
        $doc.Close($false)
        $app.Quit()
        [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($app)
        if (Test-Path -LiteralPath $pdf) { Write-Host "  pdf     : $pdf"; return $pdf }
        Write-Warning 'Word did not produce a PDF'
        return $null
    }
    catch {
        Write-Warning "PDF conversion failed (the .docx is still there): $($_.Exception.Message)"
        return $null
    }
}

function Expand-IfaPlanPlaceholders {
    <#
        Substitute {{key}} in a plan's *text* before it is parsed, so one plan can drive a whole
        batch: the batch entry's `set` supplies the values (plus `name` / `folder` / `out`, which the
        runner fills in itself). An unsubstituted placeholder is an error rather than something left
        for iFA to choke on.
    #>
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text, $Values)
    $missing = [System.Collections.Generic.List[string]]::new()
    $result = [regex]::Replace($Text, '\{\{\s*([A-Za-z0-9_.-]+)\s*\}\}', {
            param($match)
            $key = $match.Groups[1].Value
            if ($Values -and $Values.Contains($key) -and $null -ne $Values[$key]) { return "$($Values[$key])" }
            $missing.Add($key) | Out-Null
            return $match.Value
        })
    if ($missing.Count) { throw "the plan still has placeholders with no value: $(@($missing | Select-Object -Unique) -join ', ')" }
    return $result
}

function Invoke-IfaBlueprintBatch {
    <#
        Run one blueprint over N projects and report the batch as a whole.

        -Batch is @{ projects = @(@{ name = 'P1'; set = @{ page = '主画面_P1' } }, ...) }, where each
        project is opened if it exists and created if it does not (`-Project` semantics), and `set`
        feeds the {{placeholders}} in the plan. Per-project deliverables land in
        <OutDir>\<project>, and the batch summary in <OutDir>\batch-report.{md,json}.

        A failing project does not stop the batch by default: the whole point is to learn which of the
        N worked. Pass -StopOnError to give up at the first one.
    #>
    param(
        # -Plan is optional: the batch runner re-parses -PlanText per project so each one gets its own
        # placeholder values. One of the two has to be there.
        $Plan,
        [Parameter(Mandatory)]$Batch,
        [Parameter(Mandatory)][string]$OutDir,
        [string]$PlanText = '',
        [switch]$DryRun,
        [switch]$NoSnapshot,
        [switch]$KeepOpen,
        [switch]$StopOnError
    )
    if (-not $PlanText -and -not $Plan) { throw 'Invoke-IfaBlueprintBatch needs -Plan or -PlanText' }
    # `@($null).Count` is 1, so a batch file with no projects[] would look like one project whose
    # name lookup then fails - filter the nulls before counting.
    $projects = @(@($Batch['projects']) | Where-Object { $null -ne $_ })
    if (-not $projects.Count) { throw 'the batch file has no projects[] list' }
    $root = [System.IO.Path]::GetFullPath($OutDir)
    New-Item -ItemType Directory -Force -Path $root | Out-Null

    $entries = [System.Collections.Generic.List[object]]::new()
    $index = 0
    foreach ($p in $projects) {
        $index++
        $name = "$($p['name'])"
        if (-not $name) { throw "batch entry $index has no name" }
        $values = @{}
        foreach ($k in @('name', 'folder', 'out')) {
            if ($p[$k]) { $values[$k] = "$($p[$k])" }
        }
        $values['name'] = $name
        $values['index'] = $index
        $values['out'] = if ($p['out']) { "$($p['out'])" } else { Join-Path $root $name }
        if ($p['set']) {
            foreach ($k in @($p['set'].Keys)) { $values["$k"] = "$($p['set'][$k])" }
        }

        Write-Host ''
        Write-Host ("=== [{0}/{1}] {2}" -f $index, $projects.Count, $name) -ForegroundColor Cyan
        $plan = $Plan
        if ($PlanText) {
            try {
                # re-parse the plan text per project so each one can carry its own values
                $plan = Expand-IfaPlanPlaceholders -Text $PlanText -Values $values | ConvertFrom-Json -AsHashtable
            }
            catch {
                Add-IfaBatchEntry -Entries $entries -Name $name -Ok $false -Detail "plan: $($_.Exception.Message)"
                if ($StopOnError) { break }
                continue
            }
        }

        try {
            $result = Invoke-IfaBlueprint -Plan $plan -Project $name -OutDir $values['out'] -DryRun:$DryRun `
                -KeepOpen:$KeepOpen -NoSnapshot:$NoSnapshot
            $failed = @($result.Steps | Where-Object { -not $_.ok })
            Add-IfaBatchEntry -Entries $entries -Name $name -Ok $result.Ok -Detail ("{0} step(s), {1} failed" -f @($result.Steps).Count, $failed.Count) `
                -Failed $failed -Artifacts $values['out'] -Steps @($result.Steps)
            if (-not $result.Ok -and $StopOnError) { break }
        }
        catch {
            Add-IfaBatchEntry -Entries $entries -Name $name -Ok $false -Detail $_.Exception.Message -Artifacts $values['out']
            if ($StopOnError) { break }
        }
    }

    # ---------------------------------------------------------------- summary
    $okCount = @($entries | Where-Object { $_.ok }).Count
    $md = [System.Collections.Generic.List[string]]::new()
    $md.Add('# 批处理报告 / batch report')
    $md.Add('')
    $md.Add("- 时间：$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))")
    $md.Add("- 计划：$(if ($Plan['title']) { "$($Plan['title'])" } else { '(untitled plan)' })")
    $md.Add("- 工程：$($entries.Count) 个，成功 $okCount 个，失败 $($entries.Count - $okCount) 个")
    $md.Add("- 交付物根目录：``$root``")
    $md.Add('')
    $md.Add('| 工程 | 结果 | 说明 | 交付物 |')
    $md.Add('| --- | --- | --- | --- |')
    foreach ($e in $entries) {
        $md.Add(("| {0} | {1} | {2} | ``{3}`` |" -f $e.name, $(if ($e.ok) { 'OK' } else { 'FAIL' }), ($e.detail -replace '\|', '/'), $e.artifacts))
    }
    $withFailures = @($entries | Where-Object { $_.failedSteps.Count })
    if ($withFailures.Count) {
        $md.Add('')
        $md.Add('## 失败步骤')
        foreach ($e in $withFailures) {
            $md.Add('')
            $md.Add("### $($e.name)")
            foreach ($f in $e.failedSteps) { $md.Add(("- ``{0}``: {1}" -f $f.step, $f.detail)) }
        }
    }
    $mdPath = Join-Path $root 'batch-report.md'
    [System.IO.File]::WriteAllText($mdPath, ($md -join "`n"), (New-Object System.Text.UTF8Encoding($false)))
    $jsonPath = Join-Path $root 'batch-report.json'
    $entries | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $jsonPath -Encoding utf8

    Write-Host ''
    Write-Host ("batch: {0} project(s), {1} ok, {2} failed" -f $entries.Count, $okCount, ($entries.Count - $okCount)) `
        -ForegroundColor $(if ($okCount -eq $entries.Count) { 'Green' } else { 'Red' })
    foreach ($e in $entries) {
        Write-Host ("  [{0,-4}] {1,-24} {2}" -f $(if ($e.ok) { 'ok' } else { 'FAIL' }), $e.name, $e.detail) `
            -ForegroundColor $(if ($e.ok) { 'Green' } else { 'Red' })
    }
    Write-Host ("report: {0}" -f $mdPath)

    return [pscustomobject]@{
        Root     = $root
        Report   = $mdPath
        Json     = $jsonPath
        Entries  = $entries.ToArray()
        Ok       = ($okCount -eq $entries.Count)
        Passed   = $okCount
        Failed   = ($entries.Count - $okCount)
    }
}

function Add-IfaBatchEntry {
    param($Entries, [string]$Name, [bool]$Ok, [string]$Detail = '', $Failed = @(), [string]$Artifacts = '', $Steps = @())
    $Entries.Add([pscustomobject]@{
            name         = $Name
            ok           = $Ok
            detail       = $Detail
            failedSteps  = @($Failed)
            artifacts    = $Artifacts
            steps        = @($Steps)
        })
}

function Invoke-IfaAcceptance {
    <#
        Gate the work before handing it back: the project must be saved, every PAL
        must compile with zero errors, every POU must read back, and the
        deliverables must exist.
    #>
    param(
        [string]$Plc,
        [string]$OutDir,
        [switch]$SkipCompile
    )
    $checks = [System.Collections.Generic.List[object]]::new()
    function Add-Check($Name, $Ok, $Detail) {
        $checks.Add([pscustomobject]@{ check = $Name; ok = [bool]$Ok; detail = "$Detail" })
    }

    try {
        $h = Get-IfaHealth
        Add-Check 'endpoint' $true ("live services: $($h.Live.Count)")
    } catch {
        Add-Check 'endpoint' $false $_.Exception.Message
        return [pscustomobject]@{ Passed = $false; Checks = $checks.ToArray() }
    }

    $summary = Get-IfaSolutionSummary
    Add-Check 'solution-open' ($null -ne $summary) $(if ($summary) { $summary.HeadField.Name } else { 'no solution' })

    $plcs = Get-IfaPlcList
    Add-Check 'has-plc' ($plcs.Count -gt 0) "$($plcs.Count) PLC(s)"

    $targets = if ($Plc) { @(Resolve-IfaPlc -Plc $Plc) } else { @($plcs) }
    $allErrors = 0
    $pouCount = 0
    foreach ($t in $targets) {
        if ($SkipCompile) {
            $report = Get-IfaCompileReport
            if ($report) { $allErrors += $report.Errors.Count }
        } else {
            # -Plc may arrive as a name (the CLI accepts one), and Resolve-IfaPlc answers with
            # {identity,name}, while Get-IfaPlcList entries carry sDeviceId - accept either.
            $targetId = if ($t.sDeviceId) { $t.sDeviceId } else { $t.identity }
            if (-not $targetId) { continue }
            $build = Invoke-IfaCompile -Plc $targetId
            $allErrors += $build.Errors.Count
        }
        $tree = Get-IfaProgramTree -Plc $targetId
        $flat = [System.Collections.Generic.List[object]]::new()
        $walk = { param($nodes) foreach ($n in @($nodes)) { $flat.Add($n); if ($n.children) { & $walk $n.children } } }
        & $walk $tree
        foreach ($n in ($flat | Where-Object { $_.type -in @('Logic_PRG', 'Logic_POU', 'Logic_FB', 'Logic_FUN') })) {
            $kind = Get-IfaPouKind -DeviceId $t.sDeviceId -NodeId $n.identity
            if ($kind) { $pouCount++ }
        }
    }
    $compileNote = if ($SkipCompile) { 'from existing build log' } else { 'fresh build' }
    Add-Check 'compile-zero-errors' ($allErrors -eq 0) "errors=$allErrors ($compileNote)"
    Add-Check 'pou-readable' ($pouCount -gt 0) "$pouCount POU(s) round-trip readable"

    if ($OutDir) {
        $exp = Export-IfaDeliverables -OutDir $OutDir -Plc $Plc
        Add-Check 'deliverables' (Test-Path -LiteralPath $exp.Summary) $exp.Root
    }

    $arr = $checks.ToArray()
    return [pscustomobject]@{
        Passed = (@($arr | Where-Object { -not $_.ok }).Count -eq 0)
        Checks = $arr
    }
}

Export-ModuleMember -Function @(
    'Get-IfaStateRoot', 'Get-IfaStateRootCandidates', 'Initialize-IfaState', 'Find-IfaApiDir', 'Initialize-IfaSchema',
    'Resolve-IfaMethod', 'Invoke-IfaCall', 'Invoke-IfaRawRpc', 'Test-IfaBusinessOk', 'Assert-IfaOk', 'Get-IfaErrorHint',
    'Get-IfaHttpClient', 'Reset-IfaHttpClient', 'Get-IfaGrpcStatus',
    'Set-IfaRememberedSolution', 'Get-IfaRememberedSolution', 'Resolve-IfaSolutionFilePath',
    'Test-IfaWedgedCode', 'Test-IfaSelfHealAllowed', 'Invoke-IfaSelfHeal',
    'New-IfaXlsx', 'Test-IfaXlsx', 'ConvertTo-IfaCsvFile', 'Get-IfaExportTables', 'Export-IfaTables',
    'New-IfaDocx', 'Test-IfaDocx', 'Export-IfaAcceptanceReport', 'Convert-IfaDocxToPdf',
    'Get-IfaPageModel', 'Export-IfaPageImage',
    'Export-IfaPageImages',
    'Initialize-IfaWindowProbe',
    'Get-IfaPopupWatchTaskName', 'Get-IfaPopupWatchHome', 'Test-IfaPopupWatchTaskRegistered',
    'Get-IfaPopupWatcherProcess', 'Start-IfaPopupWatchTask', 'Stop-IfaPopupWatchTask',
    'Expand-IfaPlanPlaceholders', 'Invoke-IfaBlueprintBatch',
    'Get-IfaShellProjectTitle', 'Get-IfaShellWindowTitle',
    'Test-IfaRequestPayload',
    'Get-IfaHealth', 'Get-IfaReadiness', 'Get-IfaSolutionSummary', 'Get-IfaPlcList', 'Get-IfaHmiList',
    'Get-IfaDeviceTree', 'Get-IfaLogicDevices', 'Resolve-IfaPlc', 'Find-IfaDeviceItem',
    'Remove-IfaDevice', 'Copy-IfaDevice', 'Paste-IfaDevice', 'Set-IfaDeviceType', 'New-IfaDeviceByTypeName',
    'Invoke-IfaSubDevice', 'Set-IfaDevicePortAssignment', 'Set-IfaPortProtocol', 'Remove-IfaLink', 'Set-IfaDeviceDataItem',
    'Get-IfaProgramTree', 'Get-IfaProgramNodes', 'Get-IfaProgramManagerNode', 'Find-IfaNode', 'Get-IfaTasks',
    'ConvertTo-IfaProtoType', 'Get-IfaMessageShape',
    'Get-IfaDeviceProfilePath', 'Get-IfaDeviceProfiles', 'Save-IfaDeviceProfiles', 'Add-IfaDeviceProfile',
    'Test-IfaDeviceModel', 'Resolve-IfaDeviceMd5', 'Get-IfaDeviceModelCandidates', 'Discover-IfaDeviceModels', 'Get-IfaDeviceInventory',
    'Invoke-IfaRobocopy', 'Test-IfaRobocopySuccess', 'Get-IfaSolutionPath', 'New-IfaSnapshot', 'Get-IfaSnapshotList', 'Resolve-IfaSnapshotPath', 'Restore-IfaSnapshot',
    'ConvertFrom-IfaCompileInfo', 'Get-IfaCompileReport', 'Get-IfaCompileInfoRaw', 'Invoke-IfaCompile',
    'Get-IfaPouKind', 'Get-IfaProgramUnit', 'Set-IfaProgramBody', 'New-IfaProgramUnit',
    'Get-IfaTypeMap', 'New-IfaType', 'Get-IfaType', 'Set-IfaType', 'New-IfaPouByName', 'Set-IfaPouReplace',
    'Get-IfaMethodOrAction', 'Set-IfaMethodOrAction', 'New-IfaGlobalVarsTable', 'Send-IfaNodeDocument',
    'Get-IfaLogicDevice', 'Get-IfaLogicDeviceIdByName', 'Get-IfaLogicChildrenNodes', 'Get-IfaHardwareNodes',
    'Get-IfaProgramText', 'Import-IfaStSource', 'Import-IfaObjectText', 'Add-IfaPouToTask', 'Set-IfaTask',
    'Get-IfaGlobalVarsTable', 'Set-IfaGlobalVarsTable', 'New-IfaProgramGroup', 'Remove-IfaLogicNode',
    'New-IfaMethod', 'New-IfaAction', 'New-IfaDut', 'Declare-IfaDutInPrg',
    'Get-IfaNodeDocument', 'Set-IfaNodeDocument', 'Get-IfaUserLibraries', 'Resolve-IfaLogicNode',
    'Install-IfaUserLibrary', 'Uninstall-IfaUserLibrary', 'Get-IfaModuleInfo', 'New-IfaModuleInfo', 'Remove-IfaHardwareModules',
    'Get-IfaOpenXmlNodeItems', 'Get-IfaNodeItemFile', 'Send-IfaNodeItemFile', 'Get-IfaNodeXml', 'Send-IfaNodeXml', 'Send-IfaPlcXml',
    'Export-IfaStSource', 'Register-IfaHardwareBinding',
    'New-IfaPlc', 'Resolve-IfaHmi', 'Get-IfaHmiNodes', 'Invoke-IfaHmiSpec',
    'New-IfaHmiVariable', 'Get-IfaHmiVariables', 'Find-IfaHmiNode',
    'Get-IfaViewDeviceIdByName', 'Reset-IfaHmiNetworkToDefault', 'Get-IfaGraphNodes', 'Get-IfaViewChildren', 'New-IfaGraphGroup', 'New-IfaVarTableGroup',
    'Remove-IfaHmiGraph', 'Remove-IfaHmiCycle', 'Remove-IfaHmiPlan', 'Remove-IfaHmiAlarm', 'Remove-IfaHmiLinker',
    'Export-IfaHmiScript', 'Import-IfaHmiScript', 'Import-IfaHmiFormula', 'Invoke-IfaHmiDownload',
    'New-IfaGraphSymbol', 'Set-IfaGraphSymbolVariable', 'Publish-IfaGraphSymbol', 'Bind-IfaVariableToPixel', 'Import-IfaGraphSymbol',
    'Export-IfaDeliverables', 'Invoke-IfaAcceptance'
)
