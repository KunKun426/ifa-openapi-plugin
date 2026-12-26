<#
.SYNOPSIS
    Re-extract the iFA Evolution OpenApi schema from the installed protocol assemblies.

.DESCRIPTION
    Reads every embedded protobuf FileDescriptor out of FA.Platform.OpenApi.Protocol.dll,
    FA.View.OpenApi.Protocol.dll and FA.Logic.OpenApi.Protocol.dll and writes:

      ifa_grpc_api.txt         full proto text (services, enums, messages with fields)
      ifa_grpc_methods.csv     one row per RPC (service, method, request, response)
      07-method-index.md       RPC index grouped by service
      08-message-catalog.md    full proto text wrapped as a reference document

    Run this after an iFA upgrade, then point -OutDir at the skill's references folder.

.EXAMPLE
    pwsh -NoProfile -File dump-descriptors.ps1

.EXAMPLE
    pwsh -NoProfile -File dump-descriptors.ps1 -ApiDir 'D:\iFA Evolution\Bin\Api' -OutDir '.\out'
#>
param(
    [string]$ApiDir = $(if ($env:IFA_OPENAPI_API_DIR) { $env:IFA_OPENAPI_API_DIR } else { 'D:\iFA Evolution\Bin\Api' }),
    [string]$OutDir = (Join-Path $PSScriptRoot '..\skills\ifa-openapi\references')
)

$ErrorActionPreference = 'Stop'

if (-not (Test-Path -LiteralPath (Join-Path $ApiDir 'FA.Platform.OpenApi.Protocol.dll'))) {
    throw "ApiDir does not look like an iFA Api folder: $ApiDir"
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$protoAssemblies = @(
    'FA.Platform.OpenApi.Protocol.dll',
    'FA.View.OpenApi.Protocol.dll',
    'FA.Logic.OpenApi.Protocol.dll'
)

[System.Reflection.Assembly]::LoadFrom((Join-Path $ApiDir 'Google.Protobuf.dll')) | Out-Null

function Convert-FieldType($fieldType) {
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

function Dump-MessageFields($msg, $depth, $sb) {
    $indent = '  ' * $depth
    foreach ($f in $msg.Fields.InDeclarationOrder()) {
        $label = 'singular'
        if ($f.IsRepeated) { $label = 'repeated' }
        if ($f.IsMap) { $label = 'map' }

        $typeName = Convert-FieldType $f.FieldType
        if ($typeName -eq 'message') { $typeName = $f.MessageType.FullName }
        elseif ($typeName -eq 'enum') { $typeName = $f.EnumType.FullName }

        if ($label -eq 'map') {
            $entry = $f.MessageType
            $k = $entry.Fields.InDeclarationOrder()[0]
            $v = $entry.Fields.InDeclarationOrder()[1]
            $kt = Convert-FieldType $k.FieldType
            if ($kt -eq 'message') { $kt = $k.MessageType.FullName }
            elseif ($kt -eq 'enum') { $kt = $k.EnumType.FullName }
            $vt = Convert-FieldType $v.FieldType
            if ($vt -eq 'message') { $vt = $v.MessageType.FullName }
            elseif ($vt -eq 'enum') { $vt = $v.EnumType.FullName }
            [void]$sb.AppendLine(("{0}map<{1}, {2}> {3} = {4};" -f $indent, $kt, $vt, $f.Name, $f.FieldNumber))
            continue
        }
        [void]$sb.AppendLine(("{0}{1} {2} {3} = {4};" -f $indent, $label, $typeName, $f.Name, $f.FieldNumber))
    }
    foreach ($o in $msg.Oneofs) {
        if ($o.IsSynthetic) { continue }
        [void]$sb.AppendLine(("{0}oneof {1} {{ {2} }}" -f $indent, $o.Name, (($o.Fields | ForEach-Object { $_.Name }) -join ', ')))
    }
}

function Dump-Enum($e, $depth, $sb) {
    $indent = '  ' * $depth
    [void]$sb.AppendLine(("{0}enum {1} {{" -f $indent, $e.Name))
    foreach ($v in $e.Values) { [void]$sb.AppendLine(("{0}  {1} = {2};" -f $indent, $v.Name, $v.Number)) }
    [void]$sb.AppendLine(("{0}}}" -f $indent))
}

function Dump-Message($msg, $depth, $sb) {
    if ($msg.Options -and $msg.Options.MapEntry) { return }
    $indent = '  ' * $depth
    [void]$sb.AppendLine(("{0}message {1} {{" -f $indent, $msg.Name))
    Dump-MessageFields $msg ($depth + 1) $sb
    foreach ($e in $msg.EnumTypes) { Dump-Enum $e ($depth + 1) $sb }
    foreach ($n in $msg.NestedTypes) { Dump-Message $n ($depth + 1) $sb }
    [void]$sb.AppendLine(("{0}}}" -f $indent))
}

$report = New-Object System.Text.StringBuilder
$summary = [System.Collections.Generic.List[object]]::new()
$flags = [System.Reflection.BindingFlags]'Public,NonPublic,Static'

foreach ($asmName in $protoAssemblies) {
    $path = Join-Path $ApiDir $asmName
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

        [void]$report.AppendLine('================================================================')
        [void]$report.AppendLine("FILE      : $($fd.Name)")
        [void]$report.AppendLine("PACKAGE   : $($fd.Package)")
        [void]$report.AppendLine("ASSEMBLY  : $asmName")
        [void]$report.AppendLine('================================================================')
        [void]$report.AppendLine('')
        [void]$report.AppendLine("syntax = `"$($fd.Syntax)`";")
        [void]$report.AppendLine("package $($fd.Package);")
        [void]$report.AppendLine('')
        if ($fd.Dependencies.Count -gt 0) {
            foreach ($d in $fd.Dependencies) { [void]$report.AppendLine("import `"$($d.Name)`";") }
            [void]$report.AppendLine('')
        }

        foreach ($svc in $fd.Services) {
            [void]$report.AppendLine("// service: $($svc.FullName)")
            [void]$report.AppendLine("service $($svc.Name) {")
            foreach ($m in $svc.Methods) {
                [void]$report.AppendLine("  rpc $($m.Name)($($m.InputType.FullName)) returns ($($m.OutputType.FullName));")
                $summary.Add([pscustomobject]@{
                    Assembly = $asmName
                    File     = $fd.Name
                    Service  = $svc.FullName
                    Method   = $m.Name
                    Input    = $m.InputType.FullName
                    Output   = $m.OutputType.FullName
                })
            }
            [void]$report.AppendLine('}')
            [void]$report.AppendLine('')
        }

        foreach ($e in $fd.EnumTypes) { Dump-Enum $e 0 $report; [void]$report.AppendLine('') }
        foreach ($m in $fd.MessageTypes) { Dump-Message $m 0 $report; [void]$report.AppendLine('') }
        [void]$report.AppendLine('')
    }
}

$apiText = $report.ToString()
[System.IO.File]::WriteAllText((Join-Path $OutDir 'ifa_grpc_api.txt'), $apiText, (New-Object System.Text.UTF8Encoding($false)))
$summary | Export-Csv -Path (Join-Path $OutDir 'ifa_grpc_methods.csv') -NoTypeInformation -Encoding UTF8

# 07-method-index.md
$index = New-Object System.Text.StringBuilder
[void]$index.AppendLine('# Module 7 — Method index')
[void]$index.AppendLine('')
[void]$index.AppendLine("All $($summary.Count) RPCs found in the protocol assemblies, grouped by service.")
[void]$index.AppendLine('Services that the live server advertises are listed by ``health``; the ones that are absent from')
[void]$index.AppendLine('the live list are defined but not implemented — see `05-general-and-app.md`.')
[void]$index.AppendLine('')
[void]$index.AppendLine('| Service | RPC | Request | Response |')
[void]$index.AppendLine('| --- | --- | --- | --- |')
foreach ($row in ($summary | Sort-Object Service, Method)) {
    [void]$index.AppendLine("| ``$($row.Service)`` | ``$($row.Method)`` | ``$($row.Input)`` | ``$($row.Output)`` |")
}
[void]$index.AppendLine('')
[System.IO.File]::WriteAllText((Join-Path $OutDir '07-method-index.md'), $index.ToString(), (New-Object System.Text.UTF8Encoding($false)))

# 08-message-catalog.md
$catalog = New-Object System.Text.StringBuilder
[void]$catalog.AppendLine('# Module 8 — Message catalog')
[void]$catalog.AppendLine('')
[void]$catalog.AppendLine('Generated locally from your installed iFA Evolution protocol assemblies. Do NOT commit this')
[void]$catalog.AppendLine('generated file to public repositories (it is listed in .gitignore). This is the authoritative')
[void]$catalog.AppendLine('field reference for every service, RPC, enum and message the OpenApi defines. Regenerate it')
[void]$catalog.AppendLine('after an iFA upgrade with `scripts/dump-descriptors.ps1`.')
[void]$catalog.AppendLine('')
[void]$catalog.AppendLine('**Do not read this end to end** (~95 KB). For one message, `ifa-grpc.ps1 describe <message>`')
[void]$catalog.AppendLine('answers from the live schema in milliseconds. Search this file instead - `Select-String')
[void]$catalog.AppendLine('-Path 08-message-catalog.md -Pattern ''message V1CreateGraphRequest'' -Context 0,25` - and read only')
[void]$catalog.AppendLine('that block. It is here for offline reference and for whole-service sweeps.')
[void]$catalog.AppendLine('')
[void]$catalog.AppendLine('```proto')
[void]$catalog.Append($apiText)
[void]$catalog.AppendLine('```')
[System.IO.File]::WriteAllText((Join-Path $OutDir '08-message-catalog.md'), $catalog.ToString(), (New-Object System.Text.UTF8Encoding($false)))

Write-Output "Api directory : $ApiDir"
Write-Output "Output        : $OutDir"
Write-Output "RPCs found    : $($summary.Count)"
$summary | Group-Object Service | Sort-Object Name | ForEach-Object { Write-Output ("  {0,-45} {1,3}" -f $_.Name, $_.Count) }
