<#
.SYNOPSIS
    Dynamic gRPC client for the iFA Evolution OpenApi service.

.DESCRIPTION
    Talks to the gRPC endpoint that iFA Evolution exposes on the local machine
    (default http://127.0.0.1:9000, cleartext HTTP/2, no authentication).

    The message schema is read straight out of the protocol assemblies that ship
    with the PLC software, so request/response payloads are built from plain JSON
    and there is no code generation step to keep in sync with the installed
    version of iFA.

.PARAMETER Command
    health    Probe the endpoint and list the services the server actually exposes.
    services  List every service found in the protocol assemblies.
    methods   List the RPCs of one service (accepts a full name or a substring).
    describe  Show a single RPC plus the field layout of its request/response.
    call      Invoke an RPC with a JSON request body.
    schema    Dump the complete API surface (all services, RPCs and messages).

.EXAMPLE
    ./ifa-grpc.ps1 health

.EXAMPLE
    ./ifa-grpc.ps1 methods Project.v1.IProjectService

.EXAMPLE
    ./ifa-grpc.ps1 describe Project.v1.IProjectService/Open

.EXAMPLE
    ./ifa-grpc.ps1 call Project.v1.IProjectService/HasActiveProject

.EXAMPLE
    ./ifa-grpc.ps1 call OpenApiLogic.v1.ILogicDeviceService/GetAllLogicDevices --json '{}'
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0, Mandatory = $true)]
    [ValidateSet('health', 'services', 'methods', 'describe', 'call', 'schema')]
    [string]$Command,

    [Parameter(Position = 1)]
    [string]$Target,

    [string]$Json,

    [string]$JsonFile,

    [string]$ApiDir,

    [string]$Endpoint = 'http://127.0.0.1:9000',

    [int]$TimeoutSec = 120,

    [string]$OutFile
)

$ErrorActionPreference = 'Stop'

if ($PSVersionTable.PSVersion.Major -lt 7) {
    throw 'This tool requires PowerShell 7 or newer (it loads .NET 5+ assemblies). Run it with pwsh.'
}

# ---------------------------------------------------------------- locate iFA
function Find-IfaApiDir {
    param([string]$Explicit)
    if ($Explicit) {
        if (Test-Path -LiteralPath $Explicit) { return (Resolve-Path -LiteralPath $Explicit).Path }
        throw "ApiDir not found: $Explicit"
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
    # Last resort: search the usual install roots one level deep.
    foreach ($root in @('D:\', 'C:\Inovance', 'C:\Program Files', 'C:\Program Files (x86)')) {
        if (-not (Test-Path -LiteralPath $root)) { continue }
        $hit = Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue |
            ForEach-Object { Join-Path $_.FullName 'Bin\Api' } |
            Where-Object { Test-Path -LiteralPath (Join-Path $_ 'FA.Platform.OpenApi.Protocol.dll') } |
            Select-Object -First 1
        if ($hit) { return $hit }
    }
    throw 'Could not locate the iFA Evolution Api directory. Pass -ApiDir explicitly.'
}

$script:ApiDir = Find-IfaApiDir -Explicit $ApiDir
$script:ProtocolAssemblies = @(
    'FA.Platform.OpenApi.Protocol.dll',
    'FA.View.OpenApi.Protocol.dll',
    'FA.Logic.OpenApi.Protocol.dll'
)

function Initialize-IfaSchema {
    if ($script:Schema) { return $script:Schema }

    [System.Reflection.Assembly]::LoadFrom((Join-Path $script:ApiDir 'Google.Protobuf.dll')) | Out-Null

    $files = [System.Collections.Generic.List[object]]::new()
    $byService = @{}
    $byMessage = @{}
    $byEnum = @{}

    $flags = [System.Reflection.BindingFlags]'Public,NonPublic,Static'
    foreach ($asmName in $script:ProtocolAssemblies) {
        $path = Join-Path $script:ApiDir $asmName
        if (-not (Test-Path -LiteralPath $path)) { continue }
        $asm = [System.Reflection.Assembly]::LoadFrom($path)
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

    try {
        $registry = [Google.Protobuf.Reflection.TypeRegistry]::FromFiles([Google.Protobuf.Reflection.FileDescriptor[]]$files.ToArray())
    } catch {
        $registry = $null
    }

    $script:Schema = [pscustomobject]@{
        Files     = $files.ToArray()
        Services   = $byService
        Messages   = $byMessage
        Enums      = $byEnum
        Registry   = $registry
        ApiDir     = $script:ApiDir
    }
    return $script:Schema
}

function Get-JsonParser {
    $schema = Initialize-IfaSchema
    if ($schema.Registry) {
        $settings = [Google.Protobuf.JsonParser+Settings]::new(100, $schema.Registry)
        return [Google.Protobuf.JsonParser]::new($settings)
    }
    return [Google.Protobuf.JsonParser]::new()
}

function Get-JsonFormatter {
    $schema = Initialize-IfaSchema
    if ($schema.Registry) {
        $settings = [Google.Protobuf.JsonFormatter+Settings]::new($true, $schema.Registry)
        return [Google.Protobuf.JsonFormatter]::new($settings)
    }
    return [Google.Protobuf.JsonFormatter]::new()
}

# ------------------------------------------------------------- proto printing
function Convert-FieldTypeName($fieldType) {
    $map = @{
        'Double' = 'double'; 'Float' = 'float'; 'Int64' = 'int64'; 'UInt64' = 'uint64'
        'Int32' = 'int32'; 'Fixed64' = 'fixed64'; 'Fixed32' = 'fixed32'; 'Bool' = 'bool'
        'String' = 'string'; 'Group' = 'group'; 'Message' = 'message'; 'Bytes' = 'bytes'
        'UInt32' = 'uint32'; 'Enum' = 'enum'; 'SFixed32' = 'sfixed32'
        'SFixed64' = 'sfixed64'; 'SInt32' = 'sint32'; 'SInt64' = 'sint64'
    }
    $key = $fieldType.ToString()
    if ($map.ContainsKey($key)) { return $map[$key] }
    return "unknown($key)"
}

function Format-MessageShape {
    param([Google.Protobuf.Reflection.MessageDescriptor]$Descriptor, [int]$Depth = 0)
    $indent = '  ' * $Depth
    $lines = [System.Collections.Generic.List[string]]::new()
    foreach ($f in $Descriptor.Fields.InDeclarationOrder()) {
        $kind = Convert-FieldTypeName $f.FieldType
        if ($kind -eq 'message') { $kind = $f.MessageType.FullName }
        elseif ($kind -eq 'enum') { $kind = $f.EnumType.FullName }
        $label = 'singular'
        if ($f.IsRepeated) { $label = 'repeated' }
        if ($f.IsMap) {
            $k = $f.MessageType.Fields.InDeclarationOrder()[0]
            $v = $f.MessageType.Fields.InDeclarationOrder()[1]
            $kt = Convert-FieldTypeName $k.FieldType
            if ($kt -eq 'message') { $kt = $k.MessageType.FullName }
            elseif ($kt -eq 'enum') { $kt = $k.EnumType.FullName }
            $vt = Convert-FieldTypeName $v.FieldType
            if ($vt -eq 'message') { $vt = $v.MessageType.FullName }
            elseif ($vt -eq 'enum') { $vt = $v.EnumType.FullName }
            $lines.Add(("{0}map<{1}, {2}> {3} = {4};" -f $indent, $kt, $vt, $f.Name, $f.FieldNumber))
            continue
        }
        $lines.Add(("{0}{1} {2} {3} = {4};" -f $indent, $label, $kind, $f.Name, $f.FieldNumber))
    }
    return $lines
}

# --------------------------------------------------------------- target utils
function Resolve-IfaMethod {
    param([string]$Selector)
    if (-not $Selector) { throw 'A service or service/method selector is required.' }
    $schema = Initialize-IfaSchema

    if ($Selector -match '/') {
        $parts = $Selector -split '/', 2
    } else {
        $idx = $Selector.LastIndexOf('.')
        if ($idx -lt 1) { throw "Cannot parse selector '$Selector'. Use Service.FullName/MethodName." }
        $parts = @($Selector.Substring(0, $idx), $Selector.Substring($idx + 1))
    }
    $svcName = $parts[0]; $methodName = $parts[1]

    $svc = $schema.Services[$svcName]
    if (-not $svc) {
        $matches = $schema.Services.Keys | Where-Object { $_ -like "*$svcName*" }
        if ($matches.Count -eq 1) { $svcName = $matches[0]; $svc = $schema.Services[$svcName] }
        else { throw "Unknown service '$svcName'. Known services: $($schema.Services.Keys -join ', ')" }
    }
    $method = $svc.Methods | Where-Object { $_.Name -eq $methodName } | Select-Object -First 1
    if (-not $method) {
        $method = $svc.Methods | Where-Object { $_.Name -ieq $methodName } | Select-Object -First 1
    }
    if (-not $method) {
        throw "Service '$svcName' has no method '$methodName'. Methods: $(($svc.Methods | ForEach-Object { $_.Name }) -join ', ')"
    }
    return [pscustomobject]@{ Service = $svc; Method = $method }
}

# ------------------------------------------------------------ gRPC transport
function New-GrpcFrame([byte[]]$Payload) {
    $len = $Payload.Length
    $frame = New-Object byte[] ($len + 5)
    $frame[1] = [byte](($len -shr 24) -band 0xFF)
    $frame[2] = [byte](($len -shr 16) -band 0xFF)
    $frame[3] = [byte](($len -shr 8) -band 0xFF)
    $frame[4] = [byte]($len -band 0xFF)
    [Array]::Copy($Payload, 0, $frame, 5, $len)
    return ,$frame
}

function Read-GrpcFrames([byte[]]$Data) {
    $messages = [System.Collections.Generic.List[byte[]]]::new()
    $pos = 0
    while ($pos + 5 -le $Data.Length) {
        $compressed = $Data[$pos]
        $len = ([int]$Data[$pos + 1] -shl 24) -bor ([int]$Data[$pos + 2] -shl 16) -bor ([int]$Data[$pos + 3] -shl 8) -bor [int]$Data[$pos + 4]
        $pos += 5
        if ($len -lt 0 -or $pos + $len -gt $Data.Length) { break }
        if ($compressed -ne 0) {
            throw 'Server responded with a compressed gRPC message; re-run without compression negotiation is not supported by this client.'
        }
        $msg = New-Object byte[] $len
        [Array]::Copy($Data, $pos, $msg, 0, $len)
        $messages.Add($msg)
        $pos += $len
    }
    return $messages
}

function Invoke-IfaGrpc {
    param(
        [string]$ServiceFullName,
        [string]$MethodName,
        [byte[]]$RequestBody,
        [string]$Endpoint,
        [int]$TimeoutSec
    )
    $handler = [System.Net.Http.SocketsHttpHandler]::new()
    $handler.UseProxy = $false
    $handler.ConnectTimeout = [TimeSpan]::FromSeconds([Math]::Min($TimeoutSec, 30))
    $client = [System.Net.Http.HttpClient]::new($handler)
    $client.Timeout = [TimeSpan]::FromSeconds($TimeoutSec)

    $uri = "$($Endpoint.TrimEnd('/'))/$ServiceFullName/$MethodName"
    $content = [System.Net.Http.ByteArrayContent]::new((New-GrpcFrame $RequestBody))
    $content.Headers.ContentType = [System.Net.Http.Headers.MediaTypeHeaderValue]::Parse('application/grpc')

    $request = [System.Net.Http.HttpRequestMessage]::new([System.Net.Http.HttpMethod]::Post, $uri)
    $request.Version = [System.Net.HttpVersion]::Version20
    $request.VersionPolicy = [System.Net.Http.HttpVersionPolicy]::RequestVersionExact
    $request.Content = $content
    $request.Headers.Add('TE', 'trailers')
    $request.Headers.Add('grpc-timeout', "$([Math]::Max(1, $TimeoutSec * 1000))m")

    try {
        $response = $client.SendAsync($request).GetAwaiter().GetResult()
    } catch {
        $client.Dispose()
        throw "Could not reach the iFA gRPC endpoint at $Endpoint. Is iFA Evolution running? ($($_.Exception.Message))"
    }

    $body = $response.Content.ReadAsByteArrayAsync().GetAwaiter().GetResult()
    $client.Dispose()

    $status = $null; $message = $null
    foreach ($bag in @($response.TrailingHeaders, $response.Headers)) {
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
    if ($message) { $message = [System.Uri]::UnescapeDataString($message) }

    return [pscustomobject]@{
        HttpStatus = [int]$response.StatusCode
        GrpcStatus = [int]$status
        GrpcMessage = $message
        Body = $body
    }
}

# -------------------------------------------------------------------- output
function Write-Result {
    param([string]$Text)
    if ($OutFile) {
        $dir = Split-Path -Parent $OutFile
        if ($dir) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
        Set-Content -LiteralPath $OutFile -Value $Text -Encoding utf8
        Write-Host "Wrote $OutFile"
    } else {
        Write-Output $Text
    }
}

# ------------------------------------------------------------------ commands
function Get-ApiDirInfo { $script:ApiDir }

switch ($Command) {
    'health' {
        $schema = Initialize-IfaSchema
        Write-Output "iFA Api directory : $($schema.ApiDir)"
        Write-Output "gRPC endpoint     : $Endpoint"
        $svcNames = @($schema.Services.Keys | Sort-Object)
        $lines = [System.Collections.Generic.List[string]]::new()
        $lines.Add('')
        $lines.Add('Registered service names')
        $lines.Add("  $Endpoint/<package>.<Service>/<Method>")
        $lines.Add('')
        foreach ($n in $svcNames) {
            $lines.Add(("  {0}  ({1} rpcs)" -f $n, $schema.Services[$n].Methods.Count))
        }

        # Probe the live server with the standard gRPC reflection call.
        $live = [System.Collections.Generic.List[string]]::new()
        $probe = $null
        try {
            $reflectionDll = Join-Path (Split-Path -Parent $schema.ApiDir) 'Grpc.Reflection.dll'
            if (-not (Test-Path -LiteralPath $reflectionDll)) { throw "Missing $reflectionDll" }
            [System.Reflection.Assembly]::LoadFrom($reflectionDll) | Out-Null

            $request = [Grpc.Reflection.V1Alpha.ServerReflectionRequest]::new()
            $request.ListServices = ''

            $probe = Invoke-IfaGrpc -ServiceFullName 'grpc.reflection.v1alpha.ServerReflection' `
                -MethodName 'ServerReflectionInfo' -RequestBody ([Google.Protobuf.MessageExtensions]::ToByteArray($request)) `
                -Endpoint $Endpoint -TimeoutSec ([Math]::Min($TimeoutSec, 15))

            if ($probe.GrpcStatus -eq 0) {
                foreach ($message in @(Read-GrpcFrames $probe.Body)) {
                    $parsed = [Grpc.Reflection.V1Alpha.ServerReflectionResponse]::Parser.ParseFrom($message)
                    foreach ($entry in $parsed.ListServicesResponse.Service) { $live.Add($entry.Name) }
                }
            }
        } catch {
            $lines.Add('')
            $lines.Add("LIVE PROBE FAILED: $($_.Exception.Message)")
            $lines | ForEach-Object { Write-Output $_ }
            exit 2
        }

        $lines.Add('')
        $lines.Add("LIVE on $Endpoint (gRPC reflection, status $($probe.GrpcStatus))")
        foreach ($n in ($live | Sort-Object -Unique)) { $lines.Add("  $n") }
        if ($live.Count -eq 0) { $lines.Add('  (server did not advertise any service)') }
        $lines | ForEach-Object { Write-Output $_ }
    }

    'services' {
        $schema = Initialize-IfaSchema
        $text = [System.Collections.Generic.List[string]]::new()
        foreach ($name in ($schema.Services.Keys | Sort-Object)) {
            $svc = $schema.Services[$name]
            $text.Add(("{0}  ({1} rpcs)" -f $name, $svc.Methods.Count))
        }
        Write-Result ($text -join [Environment]::NewLine)
    }

    'methods' {
        $schema = Initialize-IfaSchema
        $sel = $Target
        $matches = if ($sel) { $schema.Services.Keys | Where-Object { $_ -like "*$sel*" } } else { $schema.Services.Keys }
        if (-not $matches) { throw "No service matches '$sel'." }
        $lines = [System.Collections.Generic.List[string]]::new()
        foreach ($name in ($matches | Sort-Object)) {
            $svc = $schema.Services[$name]
            $lines.Add("service $name")
            foreach ($m in $svc.Methods) {
                $lines.Add(("  rpc {0,-32} {1} -> {2}" -f $m.Name, $m.InputType.Name, $m.OutputType.Name))
            }
            $lines.Add('')
        }
        Write-Result ($lines -join [Environment]::NewLine)
    }

    'describe' {
        $schema = Initialize-IfaSchema
        $messageDescriptor = $null
        if ($Target -notmatch '/') {
            if ($schema.Messages.ContainsKey($Target)) {
                $messageDescriptor = $schema.Messages[$Target]
            } else {
                $candidate = @($schema.Messages.Keys | Where-Object { $_ -like "*$Target" })
                if ($candidate.Count -eq 1) { $messageDescriptor = $schema.Messages[$candidate[0]] }
            }
        }

        $lines = [System.Collections.Generic.List[string]]::new()
        if ($messageDescriptor) {
            $lines.Add("message $($messageDescriptor.FullName) {")
            $lines.AddRange([string[]]@(Format-MessageShape -Descriptor $messageDescriptor -Depth 1))
            $lines.Add('}')
        } else {
            $r = Resolve-IfaMethod -Selector $Target
            $lines.Add("service $($r.Service.FullName)")
            $lines.Add("  rpc $($r.Method.Name)($($r.Method.InputType.FullName)) returns ($($r.Method.OutputType.FullName));")
            $lines.Add("  full path : /$($r.Service.FullName)/$($r.Method.Name)")
            $lines.Add('')
            $lines.Add("request  $($r.Method.InputType.FullName) {")
            $lines.AddRange([string[]]@(Format-MessageShape -Descriptor $r.Method.InputType -Depth 1))
            $lines.Add('}')
            $lines.Add('')
            $lines.Add("response $($r.Method.OutputType.FullName) {")
            $lines.AddRange([string[]]@(Format-MessageShape -Descriptor $r.Method.OutputType -Depth 1))
            $lines.Add('}')
        }
        Write-Result ($lines -join [Environment]::NewLine)
    }

    'call' {
        $r = Resolve-IfaMethod -Selector $Target
        $parser = Get-JsonParser
        $formatter = Get-JsonFormatter

        $payload = '{}'
        if ($JsonFile) { $payload = Get-Content -LiteralPath $JsonFile -Raw }
        elseif ($Json) { $payload = $Json }

        $requestMessage = $parser.Parse($payload, $r.Method.InputType)
        $bytes = [Google.Protobuf.MessageExtensions]::ToByteArray($requestMessage)

        $response = Invoke-IfaGrpc -ServiceFullName $r.Service.FullName -MethodName $r.Method.Name `
            -RequestBody $bytes -Endpoint $Endpoint -TimeoutSec $TimeoutSec

        if ($response.GrpcStatus -ne 0) {
            $detail = if ($response.GrpcMessage) { " - $($response.GrpcMessage)" } else { '' }
            throw "gRPC call failed: status $($response.GrpcStatus)$detail  (/$(($r.Service.FullName))/$($r.Method.Name))"
        }

        $messages = @(Read-GrpcFrames $response.Body)
        $texts = [System.Collections.Generic.List[string]]::new()
        foreach ($m in $messages) {
            $msg = $r.Method.OutputType.Parser.ParseFrom($m)
            $texts.Add($formatter.Format($msg))
        }
        if ($texts.Count -eq 0) { $texts.Add('(empty response)') }
        Write-Result ($texts -join ([Environment]::NewLine + [Environment]::NewLine))
    }

    'schema' {
        # Regenerate the full protocol dump from the installed assemblies.
        $dump = Join-Path $PSScriptRoot 'dump-descriptors.ps1'
        if (-not (Test-Path -LiteralPath $dump)) { throw "Missing helper: $dump" }
        $outDir = if ($OutFile) { Split-Path -Parent $OutFile } else { Join-Path $PSScriptRoot '..\references' }
        & $dump -ApiDir $script:ApiDir -OutDir $outDir
        Write-Host "Schema written to $outDir"
    }
}
