<#
.SYNOPSIS
    iFA Evolution OpenAPI automation CLI.

.DESCRIPTION
    One entry point for the whole iFA OpenAPI surface plus the higher level
    automation built on top of it.

    Discovery
      health                               endpoint + services that are actually live
      services                             every service found in the assemblies
      methods <service>                    RPCs of a service
      describe <service/method|message>    signature and field layout
      call <service/method> [-Json/-JsonFile]
      schema                               re-extract the protocol from the install
      env                                  full environment snapshot as JSON

    Project
      project summary | list | open <path> | save | close [-Force] | new | new-lib
      project tree [-RawJson] | resource-groups [-RawJson] | folder-add | resource-group-add
      project refresh      (probe: the six "Load…" RPCs answer UNIMPLEMENTED on this build)

    Devices
      devices tree | inventory | models | validate | add

    Safety
      snapshot create | list | restore

    PLC logic
      compile -Plc <name|guid>
      logic tree | pou | read | new | body | import | bulk | attach | gv-get | gv-set | group

    HMI
      hmi nodes | apply -Spec <file|json>

    Delivery
      export -Out <dir> | accept [-Out <dir>]

.EXAMPLE
    pwsh -File ifa.ps1 health

.EXAMPLE
    pwsh -File ifa.ps1 compile -Plc PLC_1

.EXAMPLE
    pwsh -File ifa.ps1 logic bulk -Plc PLC_1 -File .\main.st -AttachTask PRG_Main

.EXAMPLE
    pwsh -File ifa.ps1 accept -Out .\deliverables
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0, Mandatory = $true)][string]$Command,
    [Parameter(Position = 1)][string]$SubCommand,
    [Parameter(Position = 2)][string]$Argument,

    [string]$Json,
    [string]$JsonFile,
    [string]$File,
    [string]$Text,
    [string]$Spec,
    [string]$Out,
    [string]$Name,
    [string]$Plc,
    [string]$Hmi,
    [string]$Node,
    [string]$Model,
    [string]$Note,
    [string]$Id,
    [string]$Parent,
    [string]$ReturnType = 'BOOL',
    [string]$Access = 'mPublic',
    [string]$Format = 'ST',
    [string[]]$AttachTask = @(),
    [int]$DeviceType = 1,
    [int]$TimeoutSec = 900,
    [string]$Ep = 'http://127.0.0.1:9000',
    [string]$ApiDir,
    [switch]$Force,
    [switch]$WithRelated,
    [switch]$Refresh,
    [switch]$SkipCompile,
    [switch]$DryRun,
    # hmi page-new -Blank : start from the plugin's built-in empty screen instead
    # of a page folder exported from a project.
    [switch]$Blank,
    # ---- HMI object commands (alarms / records / text lists / plans / cycles /
    # variable tables / linker). Defaults mirror what the 2026-09-15 probe runs
    # proved the server accepts - see references/17-documented-vs-api-coverage.md.
    [string]$Variable,
    [string]$Group,
    [string]$Value,
    [string]$TextList,
    # alarm levels 1-3 are built into iFA (creating one answers 30014 新增的项已存在,
    # and GetAllAlarmLevels does not even list them), so the first usable number is 4.
    [int]$Level = 4,
    [int]$TriggerBit = 0,
    # alarm-analog-add: the comparison value (named LimitValue because -Limit is the
    # hit count of `docs search`).
    [string]$LimitValue,
    [int]$Capacity = 1000,
    [int]$RecordType = 1,
    [int]$Strategy = 1,
    [string]$Trigger = 'day',
    # hmi delete: which kind of object to remove (node, variable, textlist, record, ...).
    [string]$Kind,
    [int]$Hour = 8,
    [int]$Minute = 0,
    [string]$Frequency = '1',
    [string]$PeriodUnitId = '1',
    # hmi template-build / template-apply: parameter overrides as key=value pairs.
    [string[]]$Set = @(),
    # hmi template-build / template-apply: template id (or path to a template json).
    [string]$Template,
    # docs : which bundled manual to search, how many hits, and an optional filter.
    [ValidateSet('ifa', 'it9000')][string]$Pdf = 'ifa',
    [int]$Limit = 30,
    [string]$Match,
    # project close: discard instead of saving.
    [switch]$Discard,
    # skip the read-back that every write command performs to prove iFA kept the object.
    [switch]$NoVerify,
    # project tree / resource-groups: print the raw node JSON instead of a text tree.
    # The name matters: PowerShell variable names are case-insensitive, so a switch called
    # `-Raw` collided with the explain branch's `$raw` and turned it into a string. Any new
    # parameter must be checked against every local variable name in this file.
    [switch]$RawJson,
    # blueprint: run a whole job from a plan; -Project replays it into an existing project,
    # -ContinueOnError keeps going after a failed step instead of stopping at the first one.
    [string]$Project,
    [switch]$ContinueOnError,
    [switch]$KeepOpen,
    # blueprint: skip the pre-write snapshot, and (opt-in) roll the snapshot back automatically
    # when a step fails.
    [switch]$NoSnapshot,
    [switch]$RollbackOnFailure,
    # do NOT start the popup watcher around compile / blueprint (see scripts/popup-watch.ps1)
    [switch]$NoWatchPopups,
    # turn off the transport retry and the wedge self-heal for one command (they are also available
    # as $env:IFA_NO_RETRY / $env:IFA_NO_SELF_HEAL, which the self-test uses)
    [switch]$NoRetry,
    [switch]$NoSelfHeal,
    # accept: also write a PDF next to the .docx report (needs Word; the .docx is written either way).
    # Named -ReportPdf because -Pdf already selects the manual for `docs`.
    [switch]$ReportPdf,
    # export: skip the per-page PNG images (they cost one page export + one render per screen)
    [switch]$NoPageImages,
    # hmi page-shot: image scale (1 = the page's own pixel size)
    [double]$Scale = 1,
    # blueprint: run the same plan over N projects (see the -Batch branch)
    [string]$Batch,
    # selftest: run the offline and read-only groups only (no scratch objects are created).
    [switch]$SkipWrites,
    # selftest: also skip live endpoint checks (for CI or machines without iFA running).
    [switch]$SkipLive,
    # project open/new: do NOT pre-close the current project.
    [switch]$NoCloseCurrent,
    # skip the automatic save that follows every mutating command.
    [switch]$NoSave,
    # save and then close the project when the command finishes, so iFA is left
    # with nothing open (also enabled with $env:IFA_CLOSE_WHEN_DONE = '1').
    [switch]$CloseWhenDone
)

$ErrorActionPreference = 'Stop'

if ($PSVersionTable.PSVersion.Major -lt 7) {
    throw 'This tool requires PowerShell 7 or newer. Run it with pwsh.'
}

# --- paths the caller wrote down ---------------------------------------------------------------
# -Out / -File / -Spec / -JsonFile are filesystem paths, and half a dozen commands hand them
# straight to iFA (ExportNodeDataToFile, ImportNodeDataFromFile, ExportGraphPage, ImportGraphPage,
# ExportSTSourceFile, ...). iFA resolves a *relative* path against its OWN working directory, not
# the shell that started this script: measured 2026-09-16, a run started in the workspace with
# `-Out .\analysis\p7\fulltest\x.item` produced the file under
# `D:\iFA Evolution\Bin\analysis\p7\fulltest\x.item`, the follow-up import failed the CLI's own
# Test-Path, and `hmi page-import` answered `30009 导入文件不可用` for a page folder it had just
# exported. Absolutising at the boundary makes the local read, the iFA write and the read-back all
# point at the same place, whatever directory the caller happens to be in.
$script:ifaCallerDir = (Get-Location).ProviderPath
function Resolve-IfaCliPath {
    param([string]$Path)
    if (-not $Path) { return $Path }
    # already rooted (drive letter, UNC or a POSIX-style root): leave it exactly as given
    if ($Path -match '^[A-Za-z]:[\\/]' -or $Path -match '^\\\\' -or $Path -match '^/') { return $Path }
    return [System.IO.Path]::GetFullPath((Join-Path $script:ifaCallerDir $Path))
}
$Out = Resolve-IfaCliPath $Out
$File = Resolve-IfaCliPath $File
$Spec = Resolve-IfaCliPath $Spec
$JsonFile = Resolve-IfaCliPath $JsonFile

# Recovery switches, applied before any module call: the module reads the environment.
if ($NoRetry) { $env:IFA_NO_RETRY = '1' }
if ($NoSelfHeal) { $env:IFA_NO_SELF_HEAL = '1' }

# --- lazy module load ------------------------------------------------------------------------
# Binding the 94 KB / ~100-function module costs ~110 ms, which is a quarter of the ~440 ms
# fixed cost of *every* invocation (measured 2026-09-16, tools/prof.ps1). Commands that never
# talk to iFA - docs, explain, batch, and the offline page/template builders - skip it; every
# other branch loads it on its first line of work.
$script:ifaModuleLoaded = $false
function Import-IfaModule {
    if ($script:ifaModuleLoaded) { return }
    Import-Module (Join-Path $PSScriptRoot 'IfaOpenApi.psm1') -Force -DisableNameChecking
    $script:ifaModuleLoaded = $true
}

$offlineOnly =
    $Command -in @('docs', 'explain', 'batch') -or
    ($Command -eq 'hmi' -and $SubCommand -in @('templates', 'template-build', 'page-build'))
if (-not $offlineOnly -or $ApiDir -or $Refresh) { Import-IfaModule }

# The schema lives in memory for the life of the process, so for a one-shot `pwsh -File` run
# both switches are only a way to fail fast on a bad -ApiDir. They matter for a long-lived host
# that imports this script's module and calls it repeatedly.
if ($ApiDir -or $Refresh) { Initialize-IfaSchema -ApiDir $ApiDir -Refresh:$Refresh | Out-Null }

# Any command that changes project data sets this, and the project is saved once
# the command finishes. iFA asks "项目已修改 - 是否保存对当前项目所做的更改?"
# whenever a dirty project is closed or switched away from, and that dialog
# cannot be answered from outside, so the project must never be left dirty.
# Commands that change project data. Kept in one place so nothing is forgotten.
$script:mutatingSubcommands = @{
    'devices' = @('add', 'discover')
    'logic'   = @('new', 'body', 'fun', 'method', 'action', 'dut', 'dut-declare',
                  'doc-set', 'import', 'bulk', 'attach', 'task-set', 'gv-set', 'group')
    'hmi'     = @('apply')
    'project' = @('new')
}
$script:mutated = $false
if (-not $DryRun) {
    $subs = $script:mutatingSubcommands[$Command.ToLowerInvariant()]
    if ($subs -and ($subs -contains $SubCommand)) { $script:mutated = $true }
}

# Set by `project new`, where an empty model is legitimate and expected.
$script:projectCreatedHere = $false

function Get-IfaModelGuard {
    <#
        Saving a project whose device / logic / view model is empty writes that
        empty model back to disk — which DELETES the devices and screens that are
        already there. That is not hypothetical: it wiped the HMI device of
        `主显示屏demo` on 2026-09-15 after the project had been opened
        programmatically (Project.Open does not initialise the business modules)
        and then saved by this CLI.

        So: never save in that state.
    #>
    if ($script:projectCreatedHere) { return [pscustomobject]@{ Ok = $true; Reason = 'created by this command' } }
    $r = Get-IfaReadiness
    if (-not $r.SolutionOpen) { return [pscustomobject]@{ Ok = $false; Reason = 'no project is open' } }
    if ($r.Ready) {
        return [pscustomobject]@{ Ok = $true; Reason = "model loaded (devices=$($r.Devices) plcs=$($r.Plcs) hmis=$($r.Hmis) logic=$($r.LogicDevices))" }
    }
    return [pscustomobject]@{
        Ok     = $false
        Reason = "the open project's device/logic/view model is empty, which means iFA did not initialise the business modules (this happens when a project is opened programmatically). Saving now would write that empty model to disk and can delete existing devices and screens."
    }
}

function Assert-IfaSafeToSave {
    $guard = Get-IfaModelGuard
    if ($guard.Ok) { return $true }
    if ($Force) {
        Write-Warning "saving anyway (-Force): $($guard.Reason)"
        return $true
    }
    throw "Refusing to save: $($guard.Reason)"
}

function Resolve-IfaSolutionFile {
    <#
        Accepts either the .fasln file or the folder that holds exactly one.

        Why this exists: `Project.Open` wants the .fasln path. Handing it a bare
        folder (an easy mistake - the folder and the .fasln usually share a name)
        makes iFA pop a modal "项目未找到或不存在" and answer 10014 获取资源失败, and
        it can leave the IDE sitting on an empty project, after which EVERY later
        project call fails with 10014 as well. Verified 2026-09-15.
    #>
    param([Parameter(Mandatory)][string]$Path)

    $full = [IO.Path]::GetFullPath($Path)
    if (Test-Path -LiteralPath $full -PathType Container) {
        $files = @(Get-ChildItem -LiteralPath $full -Filter *.fasln -File -ErrorAction SilentlyContinue)
        if ($files.Count -eq 0) { throw "no .fasln file inside '$full'" }
        if ($files.Count -gt 1) {
            throw "'$full' holds $($files.Count) .fasln files ($(($files.Name) -join ', ')); pass the one you mean"
        }
        return $files[0].FullName
    }
    if (-not (Test-Path -LiteralPath $full)) { throw "no such file or folder: '$full'" }
    return $full
}

function Close-IfaCurrentProject {
    <#
        Close whatever is open, choosing the save policy from the model guard:

          model loaded   -> isSave=true  (persist the work)
          model empty    -> isSave=false (NEVER write an empty model over good data)
          -Discard       -> isSave=false (explicit user choice)

        Always verifies the project really closed; a false "success" used to hide
        the fact that iFA had raised an unanswerable save prompt instead.
    #>
    param([string]$Why = 'switching projects')

    $has = Invoke-IfaCall -Method 'Project.v1.IProjectService/HasActiveProject' -Body @{}
    if (-not ((Test-IfaBusinessOk $has) -and $has.Data.data)) { return $false }

    $guard = Get-IfaModelGuard
    $saveFlag = 'true'
    if ($Discard) {
        $saveFlag = 'false'
    } elseif (-not $guard.Ok) {
        $saveFlag = 'false'
        Write-Warning "not saving the current project before $Why - $($guard.Reason)"
    }

    $c = Invoke-IfaCall -Method 'Project.v1.IProjectService/CloseProject' -Body @{ isSave = $saveFlag } -TimeoutSec 300
    Assert-IfaOk -Result $c -What "Close the current project before $Why" | Out-Null
    Start-Sleep -Milliseconds 800
    $still = Invoke-IfaCall -Method 'Project.v1.IProjectService/HasActiveProject' -Body @{}
    if ((Test-IfaBusinessOk $still) -and $still.Data.data) {
        throw "Could not close the current project (isSave=$saveFlag); iFA still has it open. Refusing to continue - switching now would raise an unanswerable save prompt."
    }
    Write-Host "closed current project (isSave=$saveFlag), verified"
    return $true
}

function Resolve-IfaMd5OrModel {
    <# Device RPCs want a 32-hex md5; humans know model names. Accept either. #>
    param([Parameter(Mandatory)][string]$Value, [int]$DeviceType = 1)
    if ($Value -match '^[0-9a-fA-F]{32}$') { return $Value }
    $md5 = Resolve-IfaDeviceMd5 -Model $Value -DeviceType $DeviceType
    if (-not $md5) {
        throw "iFA does not recognise model '$Value' for device type $DeviceType. Try 'ifa.ps1 devices models' for candidates, or pass the md5 directly."
    }
    return $md5
}

function Read-IfaList {
    <#
        Read one of the HMI "list everything" RPCs (cycles, plans, records, text lists, ...).

        Measured 2026-09-16: once the last entry has been deleted, the server's export strategy
        throws instead of returning an empty array -

            code=2 ExImportStrategy::exportAPI: execute fail. errorInfo:Execute export failed.

        - so an empty list is reported as an empty list here. That is what it is, and the caller
        cannot do anything about the server's serialiser.
    #>
    param([Parameter(Mandatory)][string]$Method, [Parameter(Mandatory)][string]$DeviceId, [string]$What = 'list')
    $r = Invoke-IfaCall -Method "OpenApiView.v1.IViewDeviceProtoService/$Method" -Body @{ deviceId = $DeviceId } -TimeoutSec 60
    # `,` keeps a one-element (or empty) array from being unwrapped by the pipeline
    if (Test-IfaBusinessOk -Result $r) { return , @($r.Data.data) }
    if ("$($r.Message)" -match 'ExImportStrategy|Execute export failed') { return , @() }
    throw "Read $What failed: code=$($r.Code) message=$($r.Message)"
}

function Test-IfaTreeHasName {
    <#
        Does a node tree contain a node with this name? Depth-first, and it checks every node -
        stringifying the root object ("$($tree.Data.data)") does NOT include the children, which
        silently turned every "is it gone?" read-back into a pass.
    #>
    param($Nodes, [string]$Name)
    foreach ($n in @($Nodes)) {
        if ("$($n.name)" -eq $Name) { return $true }
        if ($n.children -and (Test-IfaTreeHasName -Nodes $n.children -Name $Name)) { return $true }
    }
    return $false
}

function Remove-IfaHmiObject {
    <#
        Delete an HMI object. The View service has a whole delete family that the CLI never
        wrapped, so every automation run used to leak objects into the project (and the HMI
        verifier reported them as errors forever). Kinds:

          node          a page / folder / template node   (-Node name or guid)
          vartable      a variable table node             (-Node name or guid)
          variable      one variable in a table           (-Name, optional -Node = table)
          textlist-item every item of one text list       (-Name = the list)
          textlist      ALL text lists in the device      (-Force)
          record        ALL data/alarm records            (-Force)
          alarm-level   one alarm level                   (-Value = the level number)
          alarm-group   one alarm group                   (-Name)
    #>
    param(
        [string]$Hmi,
        [Parameter(Mandatory)][string]$Kind,
        [string]$Name,
        [string]$Node,
        [string]$Value,
        [switch]$Force,
        [switch]$NoVerify
    )
    $target = if ($Hmi) { $Hmi } else { (Get-IfaHmiList)[0].sName }
    $d = Resolve-IfaHmi -Hmi $target
    $isGuid = '^[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$'
    $base = 'OpenApiView.v1.IViewDeviceProtoService'

    switch ("$Kind".ToLowerInvariant()) {
        'node' {
            $nodeKey = if ($Node) { $Node } else { $Name }
            if (-not $nodeKey) { throw 'hmi delete -Kind node needs -Node (or -Name)' }
            $nodeId = if ($nodeKey -match $isGuid) { $nodeKey } else { (Find-IfaHmiNode -Hmi $target -Name $nodeKey).identity }
            $r = Invoke-IfaCall -Method "$base/DeleteViewNode" -Body @{ deviceId = $d.sDeviceId; nodeId = $nodeId } -TimeoutSec 120
            Assert-IfaOk -Result $r -What "Delete HMI node '$nodeKey'" | Out-Null
            Write-Output "deleted HMI node '$nodeKey' ($nodeId)"
        }
        'vartable' {
            $nodeKey = if ($Node) { $Node } else { $Name }
            if (-not $nodeKey) { throw 'hmi delete -Kind vartable needs -Node (or -Name)' }
            $nodeId = if ($nodeKey -match $isGuid) { $nodeKey } else { (Find-IfaHmiNode -Hmi $target -Name $nodeKey).identity }
            $r = Invoke-IfaCall -Method "$base/DeleteVarTableNode" -Body @{ deviceId = $d.sDeviceId; nodeId = $nodeId } -TimeoutSec 120
            Assert-IfaOk -Result $r -What "Delete variable table '$nodeKey'" | Out-Null
            if (-not $NoVerify) {
                # Measured 2026-09-16: DeleteVarTableNode answers 成功 and the table is still in the
                # tree; DeleteViewNode on the same node does nothing either. Report that instead of
                # claiming the table is gone.
                $nodes = Invoke-IfaCall -Method "$base/GetExportNodeItems" -Body @{ deviceId = $d.sDeviceId } -TimeoutSec 60
                if (Test-IfaTreeHasName -Nodes @($nodes.Data.data) -Name $nodeKey) {
                    throw "iFA answered success but variable table '$nodeKey' is still there (both DeleteVarTableNode and DeleteViewNode accept and drop this write). Remove it in the IDE - see references/10-known-limitations.md."
                }
            }
            Write-Output "deleted variable table '$nodeKey' ($nodeId)"
        }
        'variable' {
            if (-not $Name) { throw 'hmi delete -Kind variable needs -Name' }
            $table = if ($Node) { @{ identity = $Node } } else { Find-IfaHmiNode -Hmi $target -Name '默认变量表' }
            $r = Invoke-IfaCall -Method "$base/DeleteVariable" -Body @{ deviceId = $d.sDeviceId; nodeId = $table.identity; name = $Name } -TimeoutSec 120
            Assert-IfaOk -Result $r -What "Delete variable '$Name'" | Out-Null
            if (-not $NoVerify) {
                $still = @(Get-IfaHmiVariables -Hmi $target -Table $table.identity | Where-Object { $_.name -eq $Name })
                if ($still.Count) { throw "iFA answered success but '$Name' is still in the variable table." }
            }
            Write-Output "deleted variable '$Name' from $($d.sName)"
        }
        'textlist-item' {
            if (-not $Name) { throw 'hmi delete -Kind textlist-item needs -Name <text list> (removes every item of that list)' }
            # the field really is spelled testListName in the proto
            try {
                $r = Invoke-IfaCall -Method "$base/DeleteTextListItems" -Body @{ deviceId = $d.sDeviceId; testListName = $Name } -TimeoutSec 120
            }
            catch {
                if ("$($_.Exception.Message)" -match '30013') {
                    throw "$($_.Exception.Message)`n  hint: on this iFA build DeleteTextListItems (and DeleteTextLists) answer 30013 even for lists that exist and have items,`n        so text lists cannot be removed through the API - use the IDE. Background: references/10-known-limitations.md"
                }
                throw
            }
            Assert-IfaOk -Result $r -What "Delete items of text list '$Name'" | Out-Null
            Write-Output "deleted every item of text list '$Name'"
        }
        'textlist' {
            if (-not $Force) { throw 'hmi delete -Kind textlist removes EVERY text list in the device; pass -Force to confirm' }
            try {
                $r = Invoke-IfaCall -Method "$base/DeleteTextLists" -Body @{ deviceId = $d.sDeviceId } -TimeoutSec 120
            }
            catch {
                if ("$($_.Exception.Message)" -match '30013') {
                    throw "$($_.Exception.Message)`n  hint: DeleteTextLists is broken on this iFA build (30013 for lists that exist) - remove text lists in the IDE."
                }
                throw
            }
            Assert-IfaOk -Result $r -What 'Delete all text lists' | Out-Null
            Write-Output "deleted every text list of $($d.sName)"
        }
        'record' {
            if (-not $Force) { throw 'hmi delete -Kind record removes EVERY record in the device; pass -Force to confirm' }
            $r = Invoke-IfaCall -Method "$base/DeleteRecords" -Body @{ deviceId = $d.sDeviceId } -TimeoutSec 120
            Assert-IfaOk -Result $r -What 'Delete all records' | Out-Null
            Write-Output "deleted every record of $($d.sName)"
        }
        'alarm-level' {
            if (-not $Value) { throw 'hmi delete -Kind alarm-level needs -Value <level number>' }
            $r = Invoke-IfaCall -Method "$base/DeleteAlarmLevel" -Body @{ deviceId = $d.sDeviceId; level = [int]$Value } -TimeoutSec 120
            Assert-IfaOk -Result $r -What "Delete alarm level $Value" | Out-Null
            Write-Output "deleted alarm level $Value"
        }
        'alarm-group' {
            if (-not $Name) { throw 'hmi delete -Kind alarm-group needs -Name' }
            $r = Invoke-IfaCall -Method "$base/DeleteAlarmGroup" -Body @{ deviceId = $d.sDeviceId; name = $Name } -TimeoutSec 120
            Assert-IfaOk -Result $r -What "Delete alarm group '$Name'" | Out-Null
            Write-Output "deleted alarm group '$Name'"
        }
        'graph' { Write-Json (Remove-IfaHmiGraph -Hmi $target -Node $(if ($Node) { $Node } else { $Name }) -NoVerify:$NoVerify) }
        'cycle' { Write-Json (Remove-IfaHmiCycle -Hmi $target -Name $Name) }
        'plan' { Write-Json (Remove-IfaHmiPlan -Hmi $target -Name $Name) }
        'discrete-alarm' {
            if (-not $Name) { throw 'hmi delete -Kind discrete-alarm needs -Name <variable> [-TriggerBit n] [-Level <triggerMode>]' }
            # only forward triggerMode when the caller really set -Level: the enum rejects values the
            # IDE never uses, and the unset default (4) is one of them
            $tm = if ($PSBoundParameters.ContainsKey('Level')) { $Level } else { -1 }
            Write-Json (Remove-IfaHmiAlarm -Hmi $target -Kind discrete -Variable $Name -TriggerBit $TriggerBit -TriggerMode $tm)
        }
        'analog-alarm' {
            if (-not $Name -or -not $Value) { throw 'hmi delete -Kind analog-alarm needs -Name <variable> and -Value <limitValue> [-Level <triggerMode>]' }
            $tm = if ($PSBoundParameters.ContainsKey('Level')) { $Level } else { -1 }
            Write-Json (Remove-IfaHmiAlarm -Hmi $target -Kind analog -Variable $Name -LimitValue $Value -TriggerMode $tm)
        }
        'linker' { if (-not $Name) { throw 'hmi delete -Kind linker needs -Name' }; Write-Json (Remove-IfaHmiLinker -Hmi $target -Name $Name) }
        default { throw "hmi delete -Kind needs one of: node, vartable, variable, textlist, textlist-item, record, alarm-level, alarm-group, graph, cycle, plan, discrete-alarm, analog-alarm, linker (got '$Kind')" }
    }
}

function Get-IfaElementTemplates {
    param([string]$AssetPath)
    if (-not $AssetPath) { $AssetPath = Join-Path $PSScriptRoot '..\skills\ifa-openapi\assets\element-templates\templates.json' }
    if (-not (Test-Path -LiteralPath $AssetPath)) { throw "element template library missing: $AssetPath (run tools/harvest-element-templates.py)" }
    return (Get-Content -LiteralPath $AssetPath -Raw | ConvertFrom-Json -AsHashtable)
}

function New-IfaPageFolder {
    <#
        Build a screen *folder* from a declarative spec - no reference project, no
        sample page. Element bodies are cloned from the harvested template library
        (assets/element-templates/templates.json), so every control carries the full
        iFA-authored property set; only the interesting fields are overridden.

        Spec:
        {
          "name": "按钮灯",
          "elements": [
            { "type": 103, "name": "指示灯", "position": "760,270", "size": "120,120",
              "brush": { "color": "FF0000", "transparency": 0 },
              "animation": { "variable": "d:0,i:49,n:bLamp", "expression": "bLamp",
                             "states": [ {"value":"0","color":"FF0000"},
                                         {"value":"1","color":"008000"} ] } },
            { "type": 109, "name": "按钮_切换", "position": "420,300", "size": "140,60",
              "text": "按下切换", "fontSize": 18, "textColor": "000000",
              "event": { "trigger": "MouseLeftBtnRelease", "func": "invertBit",
                         "variable": "d:0,i:49,n:bLamp" } }
          ]
        }

        Supported overrides: name/position/size/zOrder/text/fontSize/textColor/brush/
        animation/readVariable/writeVariable/event. Anything else keeps the template's
        value, which is what you want for a first draft.
    #>
    param(
        [Parameter(Mandatory)]$Spec,
        [Parameter(Mandatory)][string]$OutDir
    )
    $lib = Get-IfaElementTemplates
    # Mutable table: iFA extends the property table whenever an element carries a
    # property it has not seen (we watched it grow 104 -> 106 names on import), so the
    # builder appends unknown names instead of refusing them. Appending keeps every
    # existing index valid, which is what the harvested element templates rely on.
    $kList = [System.Collections.Generic.List[string]]::new()
    foreach ($n in @($lib['propertyTable'])) { $kList.Add("$n") }
    $idxOf = @{}
    for ($i = 0; $i -lt $kList.Count; $i++) { $idxOf[$kList[$i]] = $i + 1 }
    $setProp = {
        param($Obj, [string]$Name, $Value)
        if (-not $idxOf.ContainsKey($Name)) {
            $kList.Add($Name)
            $idxOf[$Name] = $kList.Count
        }
        $Obj["$($idxOf[$Name])"] = $Value
    }
    $k = $kList

    $elements = [System.Collections.Generic.List[hashtable]]::new()
    $events = [System.Collections.Generic.List[hashtable]]::new()
    $nextEventId = 1
    $nextElmId = 100

    foreach ($specEl in @($Spec.elements)) {
        $code = "$($specEl.type)"
        $tpl = $lib['templates'][$code]
        if (-not $tpl) {
            throw "no element template for EleType $code - see references/13-hmi-control-catalogue.md for the code table"
        }
        $el = $tpl['element'].Clone()
        $elmId = $nextElmId++
        & $setProp $el 'ElmId' "$elmId"
        & $setProp $el 'id' "$elmId"
        if ($specEl.name) { & $setProp $el 'Name' "$($specEl.name)" }
        if ($specEl.position) { & $setProp $el 'Position' "$($specEl.position)"; & $setProp $el 'AbsoluteCenter' "$($specEl.position)" }
        if ($specEl.size) { & $setProp $el 'Size' "$($specEl.size)" }
        if ($null -ne $specEl.zOrder) { & $setProp $el 'ZOrder' "$($specEl.zOrder)" }
        if ($specEl.text) { & $setProp $el 'TextContent' "$($specEl.text)" }
        if ($null -ne $specEl.fontSize -and "$($specEl.fontSize)") { & $setProp $el 'FontSize' "$($specEl.fontSize)" }
        if ($specEl.textColor) {
            & $setProp $el 'ForegroundColor' "$($specEl.textColor)"
            & $setProp $el 'Font' (@{ FontColor = "$($specEl.textColor)"; FontFamily = 'Droid Sans Fallback'; FontSize = "$(if ($specEl.fontSize) { $specEl.fontSize } else { 18 })"; FontStyle = 0 } | ConvertTo-Json -Compress)
        }
        if ($specEl.brush) {
            $brush = @{ BrushColor = "$($specEl.brush.color)"; BrushType = 1; PureColorTransparency = $(if ($null -ne $specEl.brush.transparency) { [int]$specEl.brush.transparency } else { 0 }) }
            & $setProp $el 'Brush' $brush
            & $setProp $el 'BrushFillPercentage' $brush
        }
        if ($specEl.readVariable) { & $setProp $el 'ReadVariableTagId' "$($specEl.readVariable)" }
        if ($specEl.writeVariable) { & $setProp $el 'WriteVariableTagId' "$($specEl.writeVariable)" }
        if ($specEl.animation) {
            $a = $specEl.animation
            $fill = @()
            $order = 1
            foreach ($state in @($a.states)) {
                $fill += @{ Order = $order++; ValueNumber = "$($state.value)"; MoveNumber = @{ BrushColor = "$($state.color)"; BrushType = 1; PureColorTransparency = 0 } }
            }
            & $setProp $el 'PropertyAnimation_Brush' @{
                IsConfig = $true
                AnimationInfo = @{
                    ActiveState = $true; DataType = 1; ElmId = $elmId
                    Expression = "$($a.expression)"; ExpressionType = 1; Variable = "$($a.variable)"
                    VariableExpression = @(@{ Desc = 'DefaultData'; Expression = "$($a.expression)"; Variable = "$($a.variable)" })
                    FillList = $fill; TriggerType = 0
                }
            }
            & $setProp $el 'ReadVariableTagId' "$($a.variable)"
        }
        if ($specEl.event) {
            $ev = $specEl.event
            $id = $nextEventId++
            # Mirror the IDE-authored record exactly: without the second OperationLog
            # parameter (and without the id in the events file's index list) iFA
            # silently drops the event on import.
            $funcs = @(@{
                    displayName = ''
                    func = "$(if ($ev.func) { $ev.func } else { 'invertBit' })"
                    funcType = 1
                    id = [guid]::NewGuid().ToString()
                    isCustom = $false
                    parameters = @(
                        @{ isVariable = $true; name = 'Variable'; type = 'Boolean'; value = "$($ev.variable)"; varNeededValueOf = $false },
                        @{ isVariable = $false; name = 'OperationLog'; type = 'BoolReset'; value = 'false'; varNeededValueOf = $false }
                    )
                    relationInfo = '0'; scriptId = -1
                }) | ConvertTo-Json -Depth 12 -Compress
            # [ordered] so the record serialises 1..7 exactly like the IDE's own file
            $events.Add([ordered]@{
                    '1' = [guid]::NewGuid().ToString(); '2' = '1'; '3' = $funcs; '4' = "$id"
                    '5' = "$(if ($ev.trigger) { $ev.trigger } else { 'MouseLeftBtnRelease' })"; '6' = ''; '7' = '-1'
                })
            # MUST be an array (the IDE writes [1]); a scalar string makes iFA drop the
            # whole event on import even though the events file looks perfect.
            & $setProp $el 'GraphicsEventIDList' @([int]$id)
        }
        $elements.Add($el)
    }

    # page attributes / layers come straight from the harvested page
    $attrs = @{}
    foreach ($pair in $lib['pageAttributes'].GetEnumerator()) { $attrs[$pair.Key] = $pair.Value }
    $page = @{ k = $k; v = @{ a = $attrs; d = @($elements); l = $lib['layers']; t = @() } }
    if ($Spec.name) {
        & $setProp $attrs 'Name' "$($Spec.name)"
        & $setProp $attrs 'Id' 1
        & $setProp $attrs 'id' 1
        & $setProp $attrs 'PageNum' 1
    }

    $blank = Join-Path $PSScriptRoot '..\skills\ifa-openapi\assets\blank-page'
    New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
    ($page | ConvertTo-Json -Depth 100 -Compress) | Set-Content -LiteralPath (Join-Path $OutDir 'page') -NoNewline -Encoding utf8
    $eventFile = @{ k = @('GUID', 'enable', 'functions', 'id', 'trigger', 'value', 'varId'); v = @{ e = @($events); i = @() } }
    # `i` lists the event ids that are live; an empty list makes iFA drop every record.
    $eventFile['v']['i'] = @($events | ForEach-Object { [int]$_['4'] })
    ($eventFile | ConvertTo-Json -Depth 100 -Compress) | Set-Content -LiteralPath (Join-Path $OutDir 'events') -NoNewline -Encoding utf8
    foreach ($f in 'common', 'resources', 'type', 'textResource') {
        Copy-Item -LiteralPath (Join-Path $blank $f) -Destination (Join-Path $OutDir $f) -Force
    }
    return [pscustomobject]@{
        Path = $OutDir; Name = "$($Spec.name)"; Elements = $elements.Count
        Events = $events.Count; Page = (Join-Path $OutDir 'page')
    }
}

function Get-IfaTextLines {
    <#
        Stream the lines of a shipped text asset. The bulky ones (the 5.6 MB help cache, the
        fault-code table, the help outline) ship gzipped as `foo.tsv.gz`, which keeps the plugin
        at ~3 MB instead of ~7; this resolves either form so nothing else has to care. Both
        `foo` and `foo.gz` are accepted, and a plain path is sniffed for the gzip magic number
        so a mis-named archive can never be silently read as text.
    #>
    param([Parameter(Mandatory)][string]$Path)
    $file = $null
    if (Test-Path -LiteralPath $Path) { $file = $Path }
    elseif (Test-Path -LiteralPath "$Path.gz") { $file = "$Path.gz" }
    else { throw "text asset not found: $Path (or $Path.gz)" }

    $fs = [IO.File]::OpenRead($file)
    try {
        $head = [byte[]]::new(2)
        $probe = $fs.Read($head, 0, 2)
        $fs.Position = 0
        $isGzip = ($probe -eq 2 -and $head[0] -eq 0x1F -and $head[1] -eq 0x8B)
        $stream = if ($isGzip) { [IO.Compression.GZipStream]::new($fs, [IO.Compression.CompressionMode]::Decompress) } else { $fs }
        $sr = [IO.StreamReader]::new($stream, [Text.Encoding]::UTF8, $true)
        try {
            $lines = [System.Collections.Generic.List[string]]::new()
            while ($null -ne ($line = $sr.ReadLine())) { $lines.Add($line) }
            return $lines
        }
        finally {
            $sr.Dispose()
            if ($stream -ne $fs) { $stream.Dispose() }
        }
    }
    finally { $fs.Dispose() }
}

function Get-IfaTemplateDir {
    return (Join-Path $PSScriptRoot '..\skills\ifa-openapi\assets\templates')
}

function ConvertTo-IfaOverrideMap {
    <#
        -Set takes "key=value" pairs separated by ';' (commas are not split when the
        CLI is invoked with `pwsh -File`, and repeating -Set is rejected), e.g.
        -Set 'variable=bRun;page=启停控制'
    #>
    param([string[]]$Set = @())
    $map = @{}
    foreach ($chunk in @($Set)) {
        foreach ($pair in "$chunk".Split(';')) {
            if (-not $pair.Trim()) { continue }
            $parts = $pair.Split('=', 2)
            if ($parts.Count -ne 2) { throw "-Set expects key=value pairs separated by ';', got '$pair'" }
            $map[$parts[0].Trim()] = $parts[1].Trim()
        }
    }
    return $map
}

function Get-IfaTemplateList {
    $dir = Get-IfaTemplateDir
    if (-not (Test-Path -LiteralPath $dir)) { return @() }
    return @(Get-ChildItem -LiteralPath $dir -Filter *.json -File | ForEach-Object {
            (Get-Content -LiteralPath $_.FullName -Raw | ConvertFrom-Json -AsHashtable)
        } | Sort-Object { $_['id'] })
}

function Resolve-IfaTemplate {
    param([Parameter(Mandatory)][string]$Template)
    if (Test-Path -LiteralPath $Template) {
        return (Get-Content -LiteralPath $Template -Raw | ConvertFrom-Json -AsHashtable)
    }
    $path = Join-Path (Get-IfaTemplateDir) "$Template.json"
    if (-not (Test-Path -LiteralPath $path)) {
        throw "unknown template '$Template'. Available: $((Get-IfaTemplateList | ForEach-Object { $_['id'] }) -join ', ')"
    }
    return (Get-Content -LiteralPath $path -Raw | ConvertFrom-Json -AsHashtable)
}

function Expand-IfaTemplateText {
    param([string]$Text, [hashtable]$Vars)
    # $textOut, not $out: `$Out` is a script parameter and assignment walks up the scope chain.
    $textOut = $Text
    # Iterate the entries, NOT $Vars.Keys: a template parameter literally named "Keys" (or Values,
    # Count, ...) becomes a hashtable entry that shadows the property, and `.Keys` then returns that
    # entry instead of the key collection - the expansion silently does nothing. Measured 2026-09-16.
    foreach ($pair in $Vars.GetEnumerator()) { $textOut = $textOut.Replace("{{$($pair.Key)}}", "$($pair.Value)") }
    return $textOut
}

function Expand-IfaTemplateValue {
    param($Value, [hashtable]$Vars)
    if ($null -eq $Value) { return $null }
    if ($Value -is [string]) { return (Expand-IfaTemplateText -Text $Value -Vars $Vars) }
    if ($Value -is [System.Collections.IDictionary]) {
        $obj = @{}
        foreach ($pair in $Value.GetEnumerator()) { $obj["$($pair.Key)"] = (Expand-IfaTemplateValue -Value $pair.Value -Vars $Vars) }
        return $obj
    }
    if ($Value -is [System.Collections.IEnumerable]) {
        $list = @()
        foreach ($item in $Value) { $list += (Expand-IfaTemplateValue -Value $item -Vars $Vars) }
        return $list
    }
    return $Value
}

function Expand-IfaTemplate {
    <#
        Turn a template + parameter overrides into (a) the HMI variables to create and
        (b) a page spec for New-IfaPageFolder. `itemsFrom` repeats `itemElements` once
        per comma-separated entry, filling {{item}}, {{itemIndex}}, {{itemX}} and
        {{itemLabelY}}.
    #>
    param([Parameter(Mandatory)]$Template, [hashtable]$Overrides = @{})

    $vars = @{}
    foreach ($pair in $Template['parameters'].GetEnumerator()) { $vars["$($pair.Key)"] = "$($pair.Value)" }
    foreach ($pair in $Overrides.GetEnumerator()) { $vars["$($pair.Key)"] = "$($pair.Value)" }

    $toCreate = @()
    foreach ($v in @($Template['variables'])) {
        $names = if ($v['nameFrom']) {
            @("$($vars[$v['nameFrom']])".Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        }
        else { @("$($v['name'])") }
        $dataType = if ($v['dataTypeFrom']) { [int]$vars[$v['dataTypeFrom']] } else { [int]$v['dataType'] }
        foreach ($n in $names) { $toCreate += @{ name = $n; dataType = $dataType; note = "$($v['note'])" } }
    }

    $page = $Template['page']
    $elements = @()
    foreach ($el in @($page['elements'])) { if ($el) { $elements += (Expand-IfaTemplateValue -Value $el -Vars $vars) } }
    if ($page['itemsFrom']) {
        $items = @("$($vars[$page['itemsFrom']])".Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        $i = 1
        foreach ($item in $items) {
            $local = @{}
            foreach ($pair in $vars.GetEnumerator()) { $local[$pair.Key] = $pair.Value }
            $local['item'] = $item
            $local['itemIndex'] = "$i"
            $local['itemX'] = "$([int]$vars['startX'] + ([int]$vars['step'] * ($i - 1)))"
            $local['itemLabelY'] = "$([int]$vars['topY'] + 130)"
            foreach ($el in @($page['itemElements'])) { $elements += (Expand-IfaTemplateValue -Value $el -Vars $local) }
            $i++
        }
    }

    return [pscustomobject]@{
        Name      = (Expand-IfaTemplateText -Text "$($page['name'])" -Vars $vars)
        PageSpec  = @{ name = (Expand-IfaTemplateText -Text "$($page['name'])" -Vars $vars); elements = $elements }
        Variables = $toCreate
        Notes     = @($Template['notes'])
    }
}

function Invoke-IfaBlueprintStepReport {
    param([Parameter(Mandatory)]$Result)
    $failed = @($Result.Steps | Where-Object { -not $_.ok })
    $warned = @($Result.Steps | Where-Object { $_.warn })
    Write-Output ''
    Write-Output ("blueprint: {0} step(s), {1} failed" -f @($Result.Steps).Count, $failed.Count)
    if ($failed.Count) { $failed | ForEach-Object { Write-Output ("  FAIL {0}: {1}" -f $_.step, $_.detail) } }
    if ($warned.Count) { $warned | ForEach-Object { Write-Output ("  warn {0}: {1}" -f $_.step, $_.detail) } }
    if ($Result.Snapshot) { Write-Output ("  rollback point: {0}" -f $Result.Snapshot) }
}

function Invoke-IfaBlueprint {
    <#
        "Requirement in, deliverable out." A blueprint is a JSON document that describes a whole
        job - solution, devices, PLC logic, HMI recipes, compile and deliverables - and this runs it
        step by step, reporting what each step did. Every step is idempotent: re-running a blueprint
        against the same project skips what already exists instead of failing on "已存在".

        Schema (all sections optional):

          solution  { mode: new|open|current, name, folder, path }
          devices   [ { model, name, deviceType } ]
          logic     { globals: [{name,type,initial,documentation}],
                      units:   [{kind:PRG|FB|FUN, name, body, variables:[{name,type,initial}]}],
                      tasks:   [{name, pous:[...]}] }
          hmi       { device, networkDefault: bool, recipes: [{template, set:{k=v}}] }
          compile   { plc: bool, hmi: bool }
          deliver   { out, export: bool, accept: bool }

        -Project overrides solution (mode current) so a blueprint can be replayed into an existing
        scratch project. -DryRun validates and prints the plan without touching iFA.
        Replaying into a project that already existed takes a snapshot before the first write
        (-NoSnapshot skips it); on failure the run prints how to roll back, and -RollbackOnFailure
        does the restore itself. A project this run created is not snapshotted - there is nothing
        to protect, and the close+reopen a snapshot needs is what wedges iFA.
    #>
    param(
        [Parameter(Mandatory)]$Plan,
        [string]$Project = '',
        # -Plc / -Hmi from the CLI: replay into a project whose devices are not named the way the
        # plan says (a plan describes a product; a scratch project may call them something else).
        [string]$PlcName = '',
        [string]$HmiName = '',
        [string]$OutDir = '',
        [switch]$DryRun,
        [switch]$KeepOpen,
        [switch]$ContinueOnError,
        [switch]$NoSnapshot,
        [switch]$RollbackOnFailure
    )

    $steps = [System.Collections.Generic.List[object]]::new()
    function Add-Step($name, $ok = $true, $detail = '', $warn = $false) {
        # $warn marks a step that did not do what it wanted but must not fail the run (there was no
        # snapshot to take, say). Kept out of the failure count, shown in yellow so it is not read
        # as success either.
        $steps.Add([pscustomobject]@{ step = $name; ok = [bool]$ok; warn = [bool]$warn; detail = "$detail" })
        $colour = if ($warn) { 'Yellow' } elseif ($ok) { 'Green' } else { 'Red' }
        $tag = if ($warn) { 'warn' } elseif ($ok) { 'ok' } else { 'FAIL' }
        Write-Host ("  [{0,-4}] {1,-34} {2}" -f $tag, $name, $detail) -ForegroundColor $colour
    }
    function Step-Failed($name, $error) {
        Add-Step $name $false $error
        if (-not $ContinueOnError) { throw "blueprint step failed: $name - $error" }
    }

    # ------------------------------------------------------------------ plan validation
    <#
        A plan only has to describe what it *wants*: a PLC-only job has no `hmi` section, a job that
        does not deliver anything has no `deliver` section, and so on. Missing ones become empty
        maps here, because every later `$Plan['logic']['units']`-style lookup would otherwise index
        into $null and die with "Cannot index into a null array" before the run even starts.
    #>
    foreach ($section in @('solution', 'logic', 'hmi', 'compile', 'deliver')) {
        if (-not $Plan.ContainsKey($section) -or -not $Plan[$section]) { $Plan[$section] = @{} }
    }
    foreach ($section in @('devices', 'notes')) {
        if (-not $Plan.ContainsKey($section) -or -not $Plan[$section]) { $Plan[$section] = @() }
    }
    <#
        `@($x).Count` is 1 when $x is $null (the array subexpression wraps the null), so counting a
        section that was not there read as "one entry" and made the model guard ask for an HMI on a
        PLC-only plan. Anything counted below goes through this.
    #>
    function Get-PlanItemCount($value) {
        if ($null -eq $value) { return 0 }
        return @($value | Where-Object { $null -ne $_ }).Count
    }
    $problems = [System.Collections.Generic.List[string]]::new()
    if (-not $Plan) { $problems.Add('plan is empty') }
    $sol = $Plan['solution']
    if ($sol) {
        $mode = "$($sol['mode'])"
        if ($mode -and $mode -notin @('new', 'open', 'current')) { $problems.Add("solution.mode '$mode' is not new|open|current") }
        if ($mode -eq 'new' -and -not $sol['name']) { $problems.Add('solution.mode=new needs solution.name') }
        if ($mode -eq 'open' -and -not $sol['path']) { $problems.Add('solution.mode=open needs solution.path') }
    }
    foreach ($d in @($Plan['devices'])) {
        if ($d -and (-not $d['model'] -or -not $d['name'])) { $problems.Add('each device needs model and name') }
    }
    foreach ($u in @($Plan['logic']['units'])) {
        if ($u -and -not $u['name']) { $problems.Add('each logic unit needs a name') }
        if ($u -and "$($u['kind'])" -and "$($u['kind'])" -notin @('PRG', 'FB', 'FUN')) { $problems.Add("logic unit '$($u['name'])' has kind '$($u['kind'])' (PRG|FB|FUN)") }
    }
    foreach ($r in @($Plan['hmi']['recipes'])) {
        if ($r -and -not $r['template']) { $problems.Add('each hmi recipe needs a template id') }
        elseif ($r -and -not (Test-Path -LiteralPath (Join-Path (Get-IfaTemplateDir) "$($r['template']).json")) -and -not (Test-Path -LiteralPath "$($r['template'])")) {
            $problems.Add("hmi recipe '$($r['template'])' is not a shipped template")
        }
    }
    if ($problems.Count) {
        Add-Step 'plan.validate' $false ($problems -join '; ')
        return [pscustomobject]@{ Ok = $false; Steps = @($steps); Problems = @($problems) }
    }
    Add-Step 'plan.validate' $true ("$(Get-PlanItemCount $Plan['devices']) device(s), $(Get-PlanItemCount $Plan['logic']['units']) unit(s), $(Get-PlanItemCount $Plan['hmi']['recipes']) recipe(s)")

    if ($DryRun) {
        Add-Step 'dry-run' $true 'plan is valid - nothing was touched'
        return [pscustomobject]@{ Ok = $true; Steps = @($steps); DryRun = $true }
    }

    <#
        Where new projects go. The plan may name a folder that does not exist on THIS machine - the
        examples ship with iFA's usual `D:\iFA Evolution Data\Solutions`, and a colleague whose iFA
        lives on another drive (or who keeps solutions somewhere else) would otherwise get a
        path error on their first blueprint. Fall back in this order:

          1. the plan's folder, when its drive/UNC root exists (iFA creates the remaining folders),
          2. $env:IFA_SOLUTIONS_ROOT,
          3. the folder of the project that is open / was last opened,
          4. the built-in default.
    #>
    function Resolve-IfaSolutionsRoot($Configured) {
        if ($Configured) {
            $qualifier = ''
            try { $qualifier = Split-Path -Qualifier "$Configured" } catch { }
            if (-not $qualifier) { return "$Configured" }
            if (Test-Path -LiteralPath "$qualifier\") { return "$Configured" }
        }
        if ($env:IFA_SOLUTIONS_ROOT) { return $env:IFA_SOLUTIONS_ROOT }
        <#
            A solution lives at <roots>\<project>\<project>.fasln, so the roots directory is TWO
            levels above the .fasln, not one. Taking one level put the next project *inside* the
            previous one - `...\Solutions\_ifa_p5check\_ifa_p5check\_ifa_p5check.fasln` - which the
            test suite caught on 2026-09-19 (the replay steps failed with "no PLC device" because
            that nested project was empty).
        #>
        function Get-RootsFromSolution([string]$slnPath) {
            if (-not $slnPath) { return $null }
            $projectDir = Split-Path -Parent $slnPath
            if (-not $projectDir) { return $null }
            $roots = Split-Path -Parent $projectDir
            if (-not $roots -or -not (Test-Path -LiteralPath $roots)) { return $null }
            return $roots
        }
        try { $current = Get-IfaSolutionPath } catch { $current = $null }
        $fromCurrent = Get-RootsFromSolution $current
        if ($fromCurrent) { return $fromCurrent }
        $fromRemembered = Get-RootsFromSolution (Get-IfaRememberedSolution)
        if ($fromRemembered) { return $fromRemembered }
        return 'D:\iFA Evolution Data\Solutions'
    }
    $solutionsRoot = Resolve-IfaSolutionsRoot $null
    # A project this run created has nothing worth protecting, and snapshotting it would mean the
    # close+reopen churn that wedges iFA - so the guard below is for pre-existing projects only.
    $createdNew = $false

    # ------------------------------------------------------------------ solution
    try {
        if ($Project) {
            $openPath = Join-Path (Join-Path $solutionsRoot $Project) "$Project.fasln"
            $current = Get-IfaSolutionPath
            <#
                Compare with GetFullPath, not Resolve-Path: Resolve-Path on a path that does not exist
                yet (the common case - the project is about to be created) throws
                "Cannot find path ... because it does not exist" as a *terminating* error that
                -ErrorAction SilentlyContinue does not suppress, and the whole solution step failed
                whenever another project happened to be open at the time (measured 2026-09-17, in the
                batch step of the test suite - the same code worked whenever nothing was open).
            #>
            $samePath = $false
            if ($current) {
                try { $samePath = ([IO.Path]::GetFullPath($current) -ieq [IO.Path]::GetFullPath($openPath)) }
                catch { $samePath = $false }
            }
            if ($samePath) {
                Add-Step 'solution' $true "'$Project' is already open"
            }
            elseif (Test-Path -LiteralPath (Split-Path -Parent $openPath)) {
                & $PSCommandPath project open $openPath -TimeoutSec 300 | Out-Null
                Add-Step 'solution' $true "opened $Project"
            }
            else {
                & $PSCommandPath project new -Name $Project -Argument $solutionsRoot | Out-Null
                $createdNew = $true
                Add-Step 'solution' $true "created $Project"
            }
        }
        elseif ("$($sol['mode'])" -eq 'new') {
            $folder = Resolve-IfaSolutionsRoot $(if ($sol['folder']) { "$($sol['folder'])" } else { $null })
            if ($sol['folder'] -and "$($sol['folder'])" -ne $folder) {
                Write-Warning "the plan's folder '$($sol['folder'])' is not usable on this machine - using '$folder' instead (set `$env:IFA_SOLUTIONS_ROOT to pin one)"
            }
            & $PSCommandPath project new -Name "$($sol['name'])" -Argument $folder | Out-Null
            $createdNew = $true
            Add-Step 'solution' $true "created '$($sol['name'])'"
        }
        elseif ("$($sol['mode'])" -eq 'open') {
            & $PSCommandPath project open "$($sol['path'])" -TimeoutSec 300 | Out-Null
            Add-Step 'solution' $true "opened $($sol['path'])"
        }
        else {
            $s = Get-IfaSolutionSummary
            if (-not $s) { throw 'no project is open - set solution.mode to new/open, or pass -Project' }
            Add-Step 'solution' $true "using the open project '$($s.HeadField.Name)'"
        }
    }
    catch { Step-Failed 'solution' $_.Exception.Message }

    # A project that was just created is not ready for its first device: measured 2026-09-17 on a
    # cold iFA, `CreateDevice` answered `10003 设备创建失败` for all three built-in attempts of the
    # very first project of a batch (the second project, seconds later, was fine). iFA is still
    # settling; give it a moment instead of burning the retries.
    if ($createdNew) { Start-Sleep -Seconds 3 }

    # ------------------------------------------------------------------ guard: snapshot before writing
    # A blueprint that replays into a project somebody already has (the -Project form, or
    # solution.mode=current/open) is about to mutate it. Take a snapshot first so a failed step can
    # be rolled back - there is no transaction and no undo through the API.
    $snapshotId = ''
    if (-not $createdNew -and -not $DryRun -and -not $NoSnapshot) {
        try {
            $snap = New-IfaSnapshot -Note "blueprint $(Split-Path -Leaf $PSCommandPath)"
            $snapshotId = "$($snap.id)"
            Add-Step 'snapshot' $true "took '$snapshotId' before the first write"
        }
        catch {
            # not fatal: the plan may be a pure read/compile run, and -NoSnapshot exists for that
            Add-Step 'snapshot' $true "no rollback point: $($_.Exception.Message)" $true
        }
    }

    # ------------------------------------------------------------------ devices
    foreach ($d in @($Plan['devices'])) {
        if (-not $d) { continue }
        $label = "devices: $($d['name'])"
        try {
            if (Find-IfaDeviceItem -Name "$($d['name'])") { Add-Step $label $true 'already present - skipped' ; continue }
            $kind = if ($null -ne $d['deviceType']) { [int]$d['deviceType'] } else { 0 }
            $created = New-IfaPlc -Model "$($d['model'])" -Name "$($d['name'])" -DeviceType $kind
            Add-Step $label $true "created $($d['model']) (md5 $($created.Md5))"
        }
        catch { Step-Failed $label $_.Exception.Message }
    }

    $plcList = @(Get-IfaPlcList)
    $plc = if ($PlcName) { $PlcName } elseif ($plcList.Count) { $plcList[0].sName } else { '' }

    # A project opened through the API has been seen with an uninitialised business model
    # (devices=0 plcs=0 hmis=0 while the data sat untouched on disk), and every step below would
    # then skip itself and the run would report success having written nothing. Say so instead.
    $wantsLogic = (Get-PlanItemCount $Plan['logic']['globals']) -or (Get-PlanItemCount $Plan['logic']['units']) -or (Get-PlanItemCount $Plan['logic']['tasks'])
    $wantsHmi = (Get-PlanItemCount $Plan['hmi']['recipes']) -or $Plan['hmi']['networkDefault']
    if (($wantsLogic -or ($Plan['compile'] -and $Plan['compile']['plc'])) -and -not $plc) {
        Step-Failed 'models' 'no PLC is visible in this project - the business model is not loaded; open the project in the iFA UI (or run doctor) and retry'
    }
    elseif ($wantsHmi -and -not @(Get-IfaHmiList).Count) {
        Step-Failed 'models' 'no HMI device is visible in this project - the business model is not loaded; open the project in the iFA UI (or run doctor) and retry'
    }
    elseif ($plc) { Add-Step 'models' $true "PLC '$plc', HMI '$(if (@(Get-IfaHmiList).Count) { (@(Get-IfaHmiList)[0]).sName } else { '-' })'" }

    # ------------------------------------------------------------------ logic: global variables
    # same $null-counts-as-1 trap: filter the nulls out first
    $globals = @(@($Plan['logic']['globals']) | Where-Object { $null -ne $_ })
    if ($globals.Count -and $plc) {
        try {
            $gvl = $null
            $walkGv = { param($nodes) foreach ($n in @($nodes)) {
                    if ($n.type -eq 'Logic_GV') { return $n }
                    if ($n.children) { $r = & $walkGv $n.children; if ($r) { return $r } } } }
            $gvl = & $walkGv (Get-IfaProgramTree -Plc $plc)
            if (-not $gvl) { throw 'no global variable table (Logic_GV) in this PLC' }
            $current = Get-IfaGlobalVarsTable -Plc $plc -Node $gvl.identity
            $existing = @($current.variablesGroups[0].variables)
            $merged = [System.Collections.Generic.List[object]]::new()
            foreach ($v in $existing) {
                # gv-set replaces the whole table, so the merge has to carry the existing variables
                # over - but never a placeholder row (iFA keeps one in a fresh table, and writing it
                # back renders `: ;` in the declaration area and breaks the next compile).
                if (-not $v.name -or -not $v.type) { continue }
                $o = [ordered]@{ name = $v.name; type = $v.type }
                if ($v.documentation) { $o.documentation = "$($v.documentation)" }
                if ($v.initialvalue.simpleValue.value) { $o.initial = "$($v.initialvalue.simpleValue.value)" }
                if ($v.symbol) { $o.symbol = "$($v.symbol)" }
                $merged.Add([pscustomobject]$o)
            }
            $added = 0
            foreach ($v in $globals) {
                if (@($merged | Where-Object { $_.name -eq "$($v['name'])" }).Count) { continue }
                $o = [ordered]@{ name = "$($v['name'])"; type = "$($v['type'])" }
                if ($v['documentation']) { $o.documentation = "$($v['documentation'])" }
                if ($null -ne $v['initial']) { $o.initial = "$($v['initial'])" }
                $merged.Add([pscustomobject]$o)
                $added++
            }
            if ($added) {
                $spec = Join-Path (Get-IfaStateRoot) ('bp-gvl-' + (Get-Date -Format 'HHmmss') + '.json')
                @($merged) | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $spec -Encoding utf8
                Set-IfaGlobalVarsTable -Plc $plc -Node $gvl.identity -Variables @($merged) | Out-Null
                Add-Step 'logic.globals' $true "added $added variable(s) to '$($gvl.name)'"
            }
            else { Add-Step 'logic.globals' $true 'all global variables already exist' }
        }
        catch { Step-Failed 'logic.globals' $_.Exception.Message }
    }

    # ------------------------------------------------------------------ logic: units
    foreach ($u in @($Plan['logic']['units'])) {
        if (-not $u) { continue }
        $label = "logic.unit: $($u['name'])"
        try {
            $kind = if ("$($u['kind'])") { "$($u['kind'])" } else { 'PRG' }
            <#
                `$null | ForEach-Object` runs the block ONCE (the pipeline carries the null), so a plan
                without a `variables` list produced one declaration with an empty name and type - which
                iFA renders as `: ;` in the declaration area and then refuses to compile
                ("发现非预期的记号':'"). Filter the nulls out first, and only set `initial` when the
                plan actually has one (an empty string would be written as `:= ;`).
            #>
            $vars = @(
                @($u['variables']) | Where-Object { $null -ne $_ } | ForEach-Object {
                    $v = [ordered]@{ name = "$($_.name)"; type = "$($_.type)" }
                    if ($null -ne $_.initial -and "$($_.initial)" -ne '') { $v.initial = "$($_.initial)" }
                    if ($_.documentation) { $v.documentation = "$($_.documentation)" }
                    [pscustomobject]$v
                }
            )
            $existing = Find-IfaNode -Nodes (Get-IfaProgramTree -Plc $plc) -Name "$($u['name'])"
            if (-not $existing) {
                $created = New-IfaProgramUnit -Plc $plc -Name "$($u['name'])" -Kind $kind -Body "$($u['body'])" -Variables $vars
                Add-Step $label $true "created $kind ($($created.NodeId))"
            }
            elseif ("$($u['body'])" -or $vars.Count) {
                # The plan describes the *product*, so an existing POU is brought in line with it
                # instead of being skipped: a brand-new iFA project ships an empty `Main` whose
                # declaration area does not even compile until something writes it, and a blueprint
                # that skipped it produced a project that failed its own acceptance run.
                Set-IfaProgramBody -Plc $plc -Node $existing.identity -Body "$($u['body'])" -Variables $vars | Out-Null
                Add-Step $label $true "wrote body and declarations ($($vars.Count) variable(s))"
            }
            else { Add-Step $label $true 'already present - nothing in the plan to write' }
        }
        catch { Step-Failed $label $_.Exception.Message }
    }

    # ------------------------------------------------------------------ logic: tasks
    foreach ($t in @($Plan['logic']['tasks'])) {
        if (-not $t) { continue }
        $label = "logic.task: $($t['name'])"
        try {
            $existing = @(Get-IfaTasks -Plc $plc | Where-Object { $_.name -eq "$($t['name'])" })
            $before = @(if ($existing) { $existing[0].pous | ForEach-Object { $_.pouName } })
            $wanted = @($before + @($t['pous'])) | Where-Object { $_ } | Select-Object -Unique
            if (($before -join ',') -eq ($wanted -join ',')) { Add-Step $label $true "already runs [$($wanted -join ',')]"; continue }
            Set-IfaTask -Plc $plc -Name "$($t['name'])" -Pous $wanted | Out-Null
            Add-Step $label $true "task runs [$($wanted -join ',')]"
        }
        catch { Step-Failed $label $_.Exception.Message }
    }

    # ------------------------------------------------------------------ hmi
    $hmiPlan = $Plan['hmi']
    $hmiName = if ($HmiName) { $HmiName }
    elseif ($hmiPlan -and $hmiPlan['device']) { "$($hmiPlan['device'])" }
    elseif (@(Get-IfaHmiList).Count) { (@(Get-IfaHmiList)[0]).sName }
    else { '' }
    if ($hmiPlan -and @($hmiPlan['recipes']).Count) {
        foreach ($r in @($hmiPlan['recipes'])) {
            if (-not $r) { continue }
            $label = "hmi.recipe: $($r['template'])"
            try {
                $overrides = @{}
                # iterate the entries of the plan's `set` map - .PSObject.Properties on a hashtable
                # walks the hashtable's own properties (Count/Keys/Values/...), which both loses the
                # real parameters and poisons the expansion with a key named "Keys"
                if ($r['set'] -is [System.Collections.IDictionary]) {
                    foreach ($k in $r['set'].Keys) { $overrides["$k"] = "$($r['set'][$k])" }
                }
                elseif ($r['set']) {
                    foreach ($pair in $r['set'].PSObject.Properties) { $overrides[$pair.Name] = "$($pair.Value)" }
                }
                $tpl = Resolve-IfaTemplate -Template "$($r['template'])"
                $expanded = Expand-IfaTemplate -Template $tpl -Overrides $overrides
                $table = Find-IfaHmiNode -Hmi $hmiName -Name '默认变量表'
                $madeVars = 0
                foreach ($v in $expanded.Variables) {
                    if (@(Get-IfaHmiVariables -Hmi $hmiName -Table $table.identity | Where-Object { $_.name -eq $v.name }).Count) { continue }
                    $null = New-IfaHmiVariable -Hmi $hmiName -Table $table.identity -Name $v.name -DataType $v.dataType -Description $v.note
                    $madeVars++
                }
                # Find-IfaHmiNode *throws* when the node is missing - probe with try/catch
                $pageExists = $false
                try { $null = Find-IfaHmiNode -Hmi $hmiName -Name $expanded.Name; $pageExists = $true } catch { }
                if ($pageExists) { Add-Step $label $true "page '$($expanded.Name)' already exists ($madeVars variable(s) added)"; continue }
                $folder = Join-Path (Get-IfaStateRoot) ('bp-page-' + [guid]::NewGuid().ToString('n').Substring(0, 8))
                $null = New-IfaPageFolder -Spec $expanded.PageSpec -OutDir $folder
                New-IfaPageWithContent -Hmi $hmiName -Name $expanded.Name -Folder $folder | Out-Null
                Add-Step $label $true "page '$($expanded.Name)' created ($($expanded.Variables.Count) variable(s))"
            }
            catch { Step-Failed $label $_.Exception.Message }
        }
    }
    if ($hmiPlan -and $hmiPlan['networkDefault']) {
        try {
            Reset-IfaHmiNetworkToDefault -Hmi $hmiName | Out-Null
            Add-Step 'hmi.networkDefault' $true "network configuration reset for '$hmiName'"
        }
        catch { Step-Failed 'hmi.networkDefault' $_.Exception.Message }
    }

    # ------------------------------------------------------------------ compile
    if ($Plan['compile'] -and $Plan['compile']['plc'] -and $plc) {
        try {
            $c = Invoke-IfaCompile -Plc $plc -TimeoutSec 600
            Add-Step 'compile.plc' $c.Ok "errors=$($c.ErrorCount) warnings=$($c.WarningCount)"
        }
        catch { Step-Failed 'compile.plc' $_.Exception.Message }
    }
    if ($Plan['compile'] -and $Plan['compile']['hmi']) {
        try {
            # hmi compile already knows the shapes: exit 0 = clean, exit 8 = the verifier reported
            # issues (start page / LAN / ...). The blueprint treats 8 as a failed step unless the
            # plan says those are acceptable, because "deliverable" means a clean build.
            $checkOut = & $PSCommandPath hmi compile -Hmi $hmiName 2>&1
            $rc = $LASTEXITCODE
            $text = (($checkOut | Out-String) -replace '\s+', ' ').Trim()
            $issues = [regex]::Match($text, 'issues:\s*(\d+)').Groups[1].Value
            if ($rc -eq 0) { Add-Step 'compile.hmi' $true 'no verifier issues' }
            elseif ($rc -eq 8 -and $Plan['compile']['allowHmiIssues']) { Add-Step 'compile.hmi' $true "verifier reported $issues issue(s) (allowed by the plan)" }
            else { Step-Failed 'compile.hmi' "exit=$rc issues=$issues" }
        }
        catch { Step-Failed 'compile.hmi' $_.Exception.Message }
    }

    # ------------------------------------------------------------------ deliverables
    $deliver = $Plan['deliver']
    if ($deliver) {
        $target = if ($OutDir) { $OutDir } elseif ($deliver['out']) { "$($deliver['out'])" } else { (Join-Path (Get-Location).Path 'deliverables') }
        if ($deliver['export']) {
            try {
                $x = Export-IfaDeliverables -OutDir $target -Plc $plc
                Add-Step 'deliver.export' $true "wrote $($x.Root)"
            }
            catch { Step-Failed 'deliver.export' $_.Exception.Message }
        }
        if ($deliver['accept']) {
            try {
                # no -Plc: the acceptance run covers every PLC of the project, which is what a
                # blueprint wants (and the CLI's own `accept` does the same)
                $a = Invoke-IfaAcceptance -OutDir $target -SkipCompile:(-not ($Plan['compile'] -and $Plan['compile']['plc']))
                $bad = @($a.Checks | Where-Object { -not $_.ok })
                Add-Step 'deliver.accept' $a.Passed "$(@($a.Checks).Count) check(s), failed: $(($bad | ForEach-Object { $_.check }) -join ', ')"
            }
            catch { Step-Failed 'deliver.accept' $_.Exception.Message }
        }
    }

    # ------------------------------------------------------------------ finish
    if (-not $KeepOpen) {
        try {
            & $PSCommandPath project finish | Out-Null
            Add-Step 'finish' $true 'project saved and closed'
        }
        catch { Step-Failed 'finish' $_.Exception.Message }
    }

    $failed = @($steps | Where-Object { -not $_.ok })
    if ($failed.Count -and $snapshotId) {
        # The snapshot is the only way back: there is no undo through the API.
        if ($RollbackOnFailure) {
            try {
                Restore-IfaSnapshot -Id $snapshotId -NoReopen:(-not $KeepOpen) | Out-Null
                Add-Step 'rollback' $true "restored '$snapshotId'"
            }
            catch { Add-Step 'rollback' $false $_.Exception.Message }
        }
        else {
            Write-Host ''
            Write-Host ("  the run failed - the project is untouched except for the steps above; the" +
                " rollback point is '$snapshotId'.") -ForegroundColor Yellow
            Write-Host ("  roll back with:  ifa.ps1 snapshot restore -Id $snapshotId -Force") -ForegroundColor Yellow
            Write-Host ("  or next time:    blueprint ... -RollbackOnFailure") -ForegroundColor Yellow
        }
    }
    return [pscustomobject]@{
        Ok        = ($failed.Count -eq 0)
        Steps     = @($steps)
        Failed    = $failed.Count
        Snapshot  = $snapshotId
        Warnings  = @($steps | Where-Object { $_.warn }).Count
    }
}

function New-IfaPageWithContent {
    <#
        Create a page with CreateGraph (which also initialises 运行配置\常规\起始画面)
        and optionally fill it from a page folder. Same body as `hmi page-new`; shared
        with `hmi template-apply`.
    #>
    param(
        [string]$Hmi,
        [Parameter(Mandatory)][string]$Name,
        [string]$Folder
    )
    $target = if ($Hmi) { $Hmi } else { (Get-IfaHmiList)[0].sName }
    $d = Resolve-IfaHmi -Hmi $target
    $graphGroup = Find-IfaHmiNode -Hmi $target -Name '画面'
    $r = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/CreateGraph' `
        -Body @{ deviceId = $d.sDeviceId; parentId = $graphGroup.identity; name = $Name } -TimeoutSec 300
    Assert-IfaOk -Result $r -What "Create page $Name" | Out-Null
    $pageNode = $r.Data.data
    Write-Output "created page '$Name' ($pageNode)"

    if ($Folder) {
        if (-not (Test-Path -LiteralPath (Join-Path $Folder 'page'))) { throw "$Folder is not a page folder (no 'page' file)" }
        $tmp = Join-Path (Get-IfaStateRoot) ('page-fill-' + [guid]::NewGuid().ToString('n').Substring(0, 8))
        New-Item -ItemType Directory -Force -Path $tmp | Out-Null
        $meta = Join-Path $tmp $Name
        $e = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/ExportNodeDataToFile' `
            -Body @{ deviceId = $d.sDeviceId; nodeId = $pageNode; filePath = $meta } -TimeoutSec 300
        Assert-IfaOk -Result $e -What 'Export the new page node' | Out-Null
        $graphDir = Join-Path $tmp "$Name-Graph\$Name"
        $fresh = Get-Content -LiteralPath (Join-Path $graphDir 'page') -Raw | ConvertFrom-Json -AsHashtable
        $fk = @($fresh['k'])
        $freshId = $fresh['v']['a']["$([array]::IndexOf($fk, 'Id') + 1)"]
        Copy-Item -Path (Join-Path $Folder '*') -Destination $graphDir -Recurse -Force
        $pageFile = Join-Path $graphDir 'page'
        $pj = Get-Content -LiteralPath $pageFile -Raw | ConvertFrom-Json -AsHashtable
        $pk = @($pj['k'])
        $iName = [array]::IndexOf($pk, 'Name')
        if ($iName -ge 0) { $pj['v']['a']["$($iName + 1)"] = $Name }
        if ($null -ne $freshId) {
            foreach ($prop in 'Id', 'id') {
                $idx = [array]::IndexOf($pk, $prop)
                if ($idx -ge 0) { $pj['v']['a']["$($idx + 1)"] = $freshId }
            }
        }
        ($pj | ConvertTo-Json -Depth 100 -Compress) | Set-Content -LiteralPath $pageFile -NoNewline -Encoding utf8
        $i = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/ImportNodeDataFromFile' `
            -Body @{ deviceId = $d.sDeviceId; nodeId = $pageNode; filePath = $meta } -TimeoutSec 300
        Assert-IfaOk -Result $i -What "Fill page $Name from $Folder" | Out-Null
        Write-Output "filled '$Name' from $Folder ($(@($pj['v']['d']).Count) element(s), page Id kept at $freshId)"
    }
    return [pscustomobject]@{ Page = $Name; Node = $pageNode }
}

function Get-IfaCallStatus {
    <#
        Run one RPC and reduce it to a status string the self-test compares against an
        expectation: 'ok', 'business-fail:<code>', 'unimplemented' or 'exception:<msg>'.
    #>
    param([Parameter(Mandatory)][string]$Method, $Body, [int]$TimeoutSec = 60)
    try {
        $r = Invoke-IfaCall -Method $Method -Body $Body -TimeoutSec $TimeoutSec
        if (Test-IfaBusinessOk -Result $r) { return 'ok' }
        return "business-fail:$($r.Code)"
    }
    catch {
        $msg = $_.Exception.Message
        if ($msg -match 'status 12|UNIMPLEMENTED|Unimplemented') { return 'unimplemented' }
        return "exception:$($msg)"
    }
}

function Invoke-IfaSelfInvoke {
    <# Run another CLI command in a fresh process; returns its exit code. #>
    param([Parameter(Mandatory)][string[]]$Arguments)
    $exe = (Get-Process -Id $PID).Path
    $argumentList = @('-NoProfile', '-NonInteractive', '-File', $PSCommandPath) + $Arguments
    $null = & $exe @argumentList 2>&1
    return $LASTEXITCODE
}

function Invoke-IfaSelftest {
    <#
        Capability regression suite: after an iFA upgrade this answers "did anything change?".
        Every check carries the result measured on 2026-09-15, so a mismatch is either a
        regression or a fix worth recording before the new behaviour is trusted.
    #>
    param(
        [string]$Out,
        [switch]$SkipWrites
    )
    $tag = Get-Date -Format 'HHmmss'
    $checks = [System.Collections.Generic.List[hashtable]]::new()
    function Add-Check($group, $id, $expect, $body, [string]$note = '') {
        $checks.Add(@{ group = $group; id = $id; expect = "$expect"; body = $body; note = $note })
    }

    $assets = Join-Path $PSScriptRoot '..\skills\ifa-openapi\assets'
    $helpDir = Join-Path $PSScriptRoot '..\skills\ifa-openapi\references\help'
    $skillDir = Join-Path $PSScriptRoot '..\skills\ifa-openapi'

    # 1-3 are iFA's built-in alarm levels and every later number can be used **once**, so a
    # timestamp is not a safe source: two runs inside the same minute collided and made
    # `write-commands` report CHANGED. Ask the server which numbers are taken and pick a free one.
    $levelNo = 4
    try {
        $hmiForLevels = @(Get-IfaHmiList)
        if ($hmiForLevels.Count) {
            $lv = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/GetAllAlarmLevels' `
                -Body @{ deviceId = $hmiForLevels[0].sDeviceId } -TimeoutSec 30
            if (Test-IfaBusinessOk -Result $lv) {
                $used = @($lv.Data.data | ForEach-Object { [int]$_.level })
                while ($used -contains $levelNo) { $levelNo++ }
            }
        }
    }
    catch { $levelNo = 4 }

    Add-Check 'offline' 'templates' 'ok' { $t = @(Get-IfaTemplateList); if ($t.Count -ge 4) { 'ok' } else { "missing:$($t.Count)" } }
    Add-Check 'offline' 'element-templates' 'ok' {
        $lib = Get-IfaElementTemplates
        $n = $lib['templates'].Keys.Count
        if ($n -ge 50) { 'ok' } else { "missing:$n" }
    }
    Add-Check 'offline' 'error-codes' 'ok' {
        $n = @([IO.File]::ReadLines((Join-Path $assets 'error-codes.tsv')) | Where-Object { $_ -and -not $_.StartsWith('#') }).Count
        if ($n -ge 15) { 'ok' } else { "missing:$n" }
    }
    # Every business code the shipped documents talk about has to carry a hint, or a reader who hits
    # it gets a number and nothing else. The codes are harvested from the references that discuss
    # them (not from the manual extracts, which are full of unrelated numbers).
    Add-Check 'offline' 'error-code-hints' 'ok' {
        $hinted = @{}
        foreach ($line in [IO.File]::ReadLines((Join-Path $assets 'error-codes.tsv'))) {
            if (-not $line.Trim() -or $line.StartsWith('#')) { continue }
            $parts = $line.Split("`t")
            if ($parts.Count -ge 3 -and $parts[2].Trim()) { $hinted[$parts[0].Trim()] = $true }
        }
        $mentioned = @{}
        foreach ($doc in @('10-known-limitations.md', '17-documented-vs-api-coverage.md', '19-error-codes.md')) {
            $path = Join-Path $skillDir "references\$doc"
            if (-not (Test-Path -LiteralPath $path)) { continue }
            foreach ($m in [regex]::Matches((Get-Content -LiteralPath $path -Raw), '\b[123]0\d{3}\b')) {
                $mentioned[$m.Value] = $true
            }
        }
        $missing = @($mentioned.Keys | Where-Object { -not $hinted.ContainsKey($_) } | Sort-Object)
        # The verdict has to be a *stable* string or every run reports CHANGED; the counts go to the
        # console instead of into the compared value.
        Write-Host ("             {0} hint(s), {1} code(s) referenced by the references" -f $hinted.Count, $mentioned.Count)
        if (-not $missing.Count) { 'ok' }
        else { "no hint for: $($missing -join ', ')" }
    }
    Add-Check 'offline' 'fault-codes' 'ok' {
        $faultPath = Join-Path $assets 'fault-codes.tsv.gz'
        if (-not (Test-Path -LiteralPath $faultPath) -and -not (Test-Path -LiteralPath (Join-Path $assets 'fault-codes.tsv'))) {
            Write-Host '             skipped (fault-codes.tsv.gz not bundled in OSS build)'
            return 'skipped'
        }
        $n = @(Get-IfaTextLines -Path $faultPath | Where-Object { $_ -and -not $_.StartsWith('#') }).Count
        if ($n -ge 2000) { 'ok' } else { "missing:$n" }
    }
    Add-Check 'offline' 'help-cache' 'ok' {
        $helpCachePath = Join-Path $helpDir 'ifa.tsv'
        if (-not (Test-Path -LiteralPath $helpCachePath) -and -not (Test-Path -LiteralPath "$helpCachePath.gz")) {
            Write-Host '             skipped (local help cache not bundled in OSS build)'
            return 'skipped'
        }
        $n = @(Get-IfaTextLines -Path $helpCachePath).Count
        if ($n -ge 4900) { 'ok' } else { "missing:$n" }
    }
    # Guard the failure mode that shipped once: an asset whose extension lies about its content
    # (the fault-code table was gzipped but still named .tsv, so `explain` read binary as text and
    # silently fell back to a manual search). Anything the plugin reads as text must be text.
    Add-Check 'offline' 'assets-readable' 'ok' {
        $root = Join-Path $PSScriptRoot '..\skills\ifa-openapi'
        $bad = [System.Collections.Generic.List[string]]::new()
        foreach ($f in Get-ChildItem -Path $root -Recurse -File) {
            # Everything the skill ships is text except the archives themselves and the scripts;
            # extensionless assets (the blank page folder) count too.
            if ($f.Extension -in @('.gz', '.zip', '.png', '.jpg', '.dll', '.exe')) { continue }
            $fs = [IO.File]::OpenRead($f.FullName)
            try {
                $head = [byte[]]::new(2)
                $probe = $fs.Read($head, 0, 2)
                if ($probe -eq 2 -and $head[0] -eq 0x1F -and $head[1] -eq 0x8B) {
                    $bad.Add("$($f.Name):gzip-behind-a-text-name")
                }
            }
            catch { $bad.Add("$($f.Name):unreadable") }
            finally { $fs.Dispose() }
        }
        if ($bad.Count -eq 0) { 'ok' } else { $bad -join ',' }
    }
    # The generated manual extracts are deduplicated: each cached page is emitted once, by its
    # deepest section. Regenerating with the old subtree logic duplicated pages 2-3.4x, so this
    # keeps the shipped references honest when optional local manual extracts are present.
    Add-Check 'offline' 'references' 'ok' {
        $refDir = Join-Path $PSScriptRoot '..\skills\ifa-openapi\references'
        $md = @(Get-ChildItem -Path $refDir -Filter '*.md' -File)
        $hmiRefs = @($md | Where-Object { $_.Name -like '1[2-6]-*' })
        $hmiKb = if ($hmiRefs.Count) { [math]::Round((($hmiRefs | Measure-Object Length -Sum).Sum) / 1KB) } else { 0 }
        # Open-source builds omit vendor manual extracts (12, 14-16) and local protocol dumps (07, 08),
        # leaving 17 authored markdown references (including the table-only 13-hmi-control-catalogue.md).
        if ($md.Count -lt 13) { "missing-refs:$($md.Count)" }
        elseif ($hmiKb -gt 400) { "bloated:${hmiKb}KB" }
        else { 'ok' }
    }
    Add-Check 'offline' 'explain-business' 'ok' {
        $checkOut = & $PSCommandPath explain 30014 2>&1
        if ("$checkOut" -match 'business code 30014') { 'ok' } else { 'no-answer' }
    }
    Add-Check 'offline' 'explain-fault' 'ok' {
        if (-not (Test-Path -LiteralPath (Join-Path $assets 'fault-codes.tsv.gz')) -and -not (Test-Path -LiteralPath (Join-Path $assets 'fault-codes.tsv'))) {
            return 'skipped'
        }
        $checkOut = & $PSCommandPath explain 0xA0331006 2>&1
        if ("$checkOut" -match 'fault code 0xA0331006') { 'ok' } else { 'no-answer' }
    }
    # `docs`, `explain` and the offline page builders run in a child process that deliberately
    # does NOT import the OpenApi module (it would be dead weight - they never call iFA). This
    # check goes through that exact path, so adding a module call to one of them fails here
    # instead of in a user's session.
    Add-Check 'offline' 'docs-cache' 'ok' {
        if (-not (Test-Path -LiteralPath (Join-Path $helpDir 'ifa.tsv')) -and -not (Test-Path -LiteralPath (Join-Path $helpDir 'ifa.tsv.gz'))) {
            return 'skipped'
        }
        $hit = & $PSCommandPath docs search '起始画面' -Limit 1 2>&1
        $page = & $PSCommandPath docs page 4669 2>&1
        if ("$hit" -notmatch 'p\d+:') { 'no-search-hit' }
        elseif ("$page" -notmatch 'smartTags') { 'no-page-text' }
        else { 'ok' }
    }
    Add-Check 'offline' 'templates-offline' 'ok' {
        $checkOut = & $PSCommandPath hmi templates 2>&1
        if ("$checkOut" -match 'button-lamp') { 'ok' } else { 'no-templates' }
    }
    # PowerShell variable names are case-insensitive, so `$spec = ... | ConvertFrom-Json` writes
    # into the [string]$Spec parameter - the object is stringified and the JSON parser rejects it -
    # and a switch parameter (`$raw` vs `-Raw`) turns into a string. Three separate bugs came from
    # this pattern on 2026-09-16, so it is now a hard gate on this very file.
    Add-Check 'offline' 'param-shadowing' 'ok' {
        $src = Get-Content -LiteralPath $PSCommandPath -Raw
        $parts = $src -split '\$ErrorActionPreference', 2
        if ($parts.Count -lt 2) { return 'cannot-split' }
        $head = $parts[0]
        # Only the dispatch body is script scope. An assignment inside `function` creates a local,
        # so flagging those would be noise (e.g. New-IfaPageFolder has its own `$blank`).
        $dispatch = $parts[1] -split '(?m)^switch \(\$Command', 2
        if ($dispatch.Count -lt 2) { return 'cannot-find-dispatch' }
        $body = $dispatch[1]
        $switchNames = @([regex]::Matches($head, '\[switch\]\$([A-Za-z][A-Za-z0-9_]*)') | ForEach-Object { $_.Groups[1].Value.ToLowerInvariant() })
        $stringNames = @([regex]::Matches($head, '\[string(?:\[\])?\]\$([A-Za-z][A-Za-z0-9_]*)') | ForEach-Object { $_.Groups[1].Value.ToLowerInvariant() })
        $suspect = [System.Collections.Generic.List[string]]::new()
        foreach ($m in [regex]::Matches($body, '(?m)^\s*\$([A-Za-z_][A-Za-z0-9_]*)\s*=(?!=)(.*)$')) {
            $varName = $m.Groups[1].Value
            $rhs = $m.Groups[2].Value
            $lower = $varName.ToLowerInvariant()
            if ($switchNames -contains $lower) { $suspect.Add("$varName->switch"); continue }
            $objectish = ($rhs -match 'ConvertFrom-Json|@\(|\[pscustomobject\]|&\s+\$PSCommandPath|Get-ChildItem') -or
                         (($rhs -match 'Find-Ifa') -and ($rhs -notmatch '\.(identity|sName|sDeviceId|name)\b'))
            if (($stringNames -contains $lower) -and $objectish) {
                $suspect.Add("$varName->object")
            }
        }
        $unique = @($suspect | Select-Object -Unique)
        if ($unique.Count -eq 0) { 'ok' } else { $unique -join ',' }
    }
    # P0 regression guard for the worst bug found in the 2026-09-16 sweep: robocopy returns exit
    # code 0 while printing "Access is denied", so `snapshot restore` used to report success while
    # copying nothing. The decision now lives in Test-IfaRobocopySuccess and is unit-tested here
    # with the two outputs actually observed, plus the success cases.
    Add-Check 'offline' 'robocopy-detection' 'ok' {
        $denied = "2026/09/16 13:04:01 ERROR 5 (0x00000005) Accessing Destination Directory D:\x\`nAccess is denied."
        $clean = "2026/09/16 13:05:00`n               Total    Copied   Skipped  Mismatch    FAILED    Extras`n    Files :        62        62         0         0         0         0"
        $bad = @()
        if (Test-IfaRobocopySuccess -Output $denied -ExitCode 0) { $bad += 'denied-with-exit-0-accepted' }
        if (Test-IfaRobocopySuccess -Output $clean -ExitCode 1) { } else { $bad += 'clean-run-rejected' }
        if (Test-IfaRobocopySuccess -Output $clean -ExitCode 16) { $bad += 'fatal-16-accepted' }
        if (Test-IfaRobocopySuccess -Output 'ERROR 32 (0x00000020) The process cannot access the file' -ExitCode 0) { $bad += 'locked-file-accepted' }
        if ($bad.Count -eq 0) { 'ok' } else { $bad -join ',' }
    }

    $live = $false
    if (-not $SkipLive) { try { $null = Get-IfaHealth -TimeoutSec 10; $live = $true } catch { } }
    # Checks that need a *solution* (not just a live endpoint) report 'skipped' when the
    # IDE has nothing open, so an empty IDE does not look like a regression.
    $projectOpen = $false
    if ($live) { try { $projectOpen = $null -ne (Get-IfaSolutionSummary) } catch { $projectOpen = $false } }

    Add-Check 'live' 'endpoint' 'ok' {
        if ($SkipLive) { return 'skipped' }
        if ($live) { 'ok' } else { 'no-endpoint' }
    }
    Add-Check 'live' 'registered-services' 'ok' {
        if (-not $live) { return 'skipped' }
        $h = Get-IfaHealth
        $want = @('DeviceSystem.v1.IDeviceSystemService', 'General.v1.IGeneralService',
            'OpenApiLogic.v1.ILogicDeviceService', 'OpenApiView.v1.IViewDeviceProtoService',
            'Project.v1.IProjectService', 'grpc.reflection.v1alpha.ServerReflection')
        $missing = @($want | Where-Object { $_ -notin @($h.Live) })
        if ($missing.Count -eq 0) { 'ok' } else { "missing:$($missing -join ',')" }
    }
    # This package is meant to be handed to another machine, where iFA may sit somewhere
    # unusual, so the documented escape hatch has to actually work.
    Add-Check 'live' 'api-dir-env' 'ok' {
        if ($SkipLive -or -not $live) { return 'skipped' }
        $apiDir = (Initialize-IfaSchema).ApiDir
        $previous = $env:IFA_OPENAPI_API_DIR
        try {
            $env:IFA_OPENAPI_API_DIR = $apiDir
            $checkOut = & $PSCommandPath health 2>&1
            if ("$checkOut" -match ('Api directory\s*:\s*' + [regex]::Escape($apiDir))) { 'ok' } else { 'env-var-ignored' }
        }
        finally {
            if ($null -eq $previous) { Remove-Item Env:\IFA_OPENAPI_API_DIR -ErrorAction SilentlyContinue }
            else { $env:IFA_OPENAPI_API_DIR = $previous }
        }
    }
    Add-Check 'live' 'schema-drift' 'ok' {
        if (-not $live) { return 'skipped' }
        $shipped = Join-Path $PSScriptRoot '..\skills\ifa-openapi\references\ifa_grpc_methods.csv'
        if (-not (Test-Path -LiteralPath $shipped)) {
            Write-Host '             skipped (run scripts/dump-descriptors.ps1 locally to generate baseline CSV)'
            return 'skipped'
        }
        $tmp = Join-Path (Get-IfaStateRoot) ('schema-' + [guid]::NewGuid().ToString('n').Substring(0, 6))
        New-Item -ItemType Directory -Force -Path $tmp | Out-Null
        & (Join-Path $PSScriptRoot 'dump-descriptors.ps1') -OutDir $tmp | Out-Null
        $fresh = Join-Path $tmp 'ifa_grpc_methods.csv'
        if (-not (Test-Path -LiteralPath $fresh)) { return 'no-csv' }
        $f = @(Import-Csv $fresh | ForEach-Object { "$($_.Service)/$($_.Method)" })
        $s = @(Import-Csv $shipped | ForEach-Object { "$($_.Service)/$($_.Method)" })
        $added = @($f | Where-Object { $_ -notin $s })
        $removed = @($s | Where-Object { $_ -notin $f })
        if (-not $added.Count -and -not $removed.Count) { 'ok' } else { "drift:+$($added.Count)/-$($removed.Count)" }
    }
    Add-Check 'live' 'solution-summary' 'ok' { if ($projectOpen) { Get-IfaCallStatus 'Project.v1.IProjectService/GetSolutionSummary' @{} } else { 'skipped' } }
    Add-Check 'live' 'device-tree' 'ok' { if ($projectOpen) { Get-IfaCallStatus 'DeviceSystem.v1.IDeviceSystemService/GetDeviceItems' @{} } else { 'skipped' } }
    Add-Check 'live' 'hmi-nodes' 'ok' {
        if (-not $projectOpen) { return 'skipped' }
        $h = @(Get-IfaHmiList); if (-not $h.Count) { return 'skipped' }
        Get-IfaCallStatus 'OpenApiView.v1.IViewDeviceProtoService/GetExportNodeItems' @{ deviceId = $h[0].sDeviceId }
    }
    foreach ($pair in @(
            @('alarms-read', 'GetAllAlarmGroups'), @('records-read', 'GetAllRecords'),
            @('textlists-read', 'GetAllTextLists'), @('plans-read', 'GetAllPlans'),
            @('cycles-read', 'GetAllCycles'), @('linkers-read', 'GetAllLinkers'))) {
        $checkId = $pair[0]; $checkMethod = $pair[1]
        Add-Check 'live' $checkId 'ok' {
            if (-not $projectOpen) { return 'skipped' }
            $h = @(Get-IfaHmiList); if (-not $h.Count) { return 'skipped' }
            # Read-IfaList tolerates the server's "empty list throws" behaviour (ExImportStrategy)
            $null = Read-IfaList -Method $checkMethod -DeviceId $h[0].sDeviceId -What $checkMethod
            'ok'
        }
    }
    Add-Check 'live' 'networks-read' 'ok' { if ($live) { Get-IfaCallStatus 'DeviceSystem.v1.IDeviceSystemService/GetNetworkInterfaces' @{} } else { 'skipped' } }
    Add-Check 'live' 'diagnostics-read' 'ok' { if ($live) { Get-IfaCallStatus 'DeviceSystem.v1.IDeviceSystemService/GetDeviceList' @{} } else { 'skipped' } }
    Add-Check 'live' 'plc-reads' 'ok' {
        if (-not $projectOpen) { return 'skipped' }
        $p = @(Get-IfaPlcList); if (-not $p.Count) { return 'skipped' }
        Get-IfaCallStatus 'OpenApiLogic.v1.ILogicDeviceService/GetAllTasks' @{ deviceId = $p[0].sDeviceId }
    }
    Add-Check 'live-write' 'write-commands' 'ok' {
        if (-not $projectOpen -or $SkipWrites) { return 'skipped' }
        $h = @(Get-IfaHmiList); if (-not $h.Count) { return 'skipped' }
        $hmi = $h[0].sName
        $cmds = @(
            @('hmi', 'var-add', '-Hmi', $hmi, '-Name', "bSelf$tag", '-DeviceType', '1'),
            @('hmi', 'alarm-group-add', '-Hmi', $hmi, '-Name', "AG_$tag"),
            @('hmi', 'alarm-level-add', '-Hmi', $hmi, '-Name', "AL_$tag", '-Level', "$levelNo"),
            @('hmi', 'record-add', '-Hmi', $hmi, '-Name', "Rec_$tag", '-RecordType', '1'),
            @('hmi', 'textlist-add', '-Hmi', $hmi, '-Name', "TL_$tag", '-Value', '0'),
            @('hmi', 'plan-add', '-Hmi', $hmi, '-Name', "Plan_$tag"),
            @('hmi', 'cycle-add', '-Hmi', $hmi, '-Name', "Cy_$tag"),
            @('hmi', 'vartable-add', '-Hmi', $hmi, '-Name', "VT_$tag"),
            @('hmi', 'script-group-add', '-Hmi', $hmi, '-Name', "SG_$tag")
        )
        # one process for all nine commands (see the `batch` command for why)
        $batchFile = Join-Path (Get-IfaStateRoot) ("selftest-batch-{0}.json" -f $tag)
        (@($cmds) | ConvertTo-Json -Depth 6) | Set-Content -LiteralPath $batchFile -Encoding utf8
        $rc = Invoke-IfaSelfInvoke -Arguments @('batch', '-JsonFile', $batchFile)
        if ($rc -eq 0) { 'ok' } else { "failed:batch=$rc" }
    }
    Add-Check 'live-write' 'known-drop-alarms' 'ok' {
        if (-not $projectOpen -or $SkipWrites) { return 'skipped' }
        $h = @(Get-IfaHmiList); if (-not $h.Count) { return 'skipped' }
        $hmi = $h[0].sName
        $d = Invoke-IfaSelfInvoke -Arguments @('hmi', 'alarm-discrete-add', '-Hmi', $hmi, '-Name', "DA_$tag", '-Variable', "bSelf$tag")
        $a = Invoke-IfaSelfInvoke -Arguments @('hmi', 'alarm-analog-add', '-Hmi', $hmi, '-Name', "AA_$tag", '-Variable', "bSelf$tag", '-LimitValue', '1')
        if ($d -eq 5 -and $a -eq 5) { 'ok' } else { "changed:discrete=$d analog=$a" }
    }
    # Creating is only half a capability: this round trip proves the delete commands work on the
    # objects the write group above just created, and stops the suite from leaking them into the
    # project it runs against. Two of the nine objects stay behind on purpose - see the note.
    Add-Check 'live-write' 'delete-roundtrip' 'ok' {
        if (-not $projectOpen -or $SkipWrites) { return 'skipped' }
        $h = @(Get-IfaHmiList); if (-not $h.Count) { return 'skipped' }
        $hmi = $h[0].sName
        $plan = @(
            @(@('hmi', 'delete', '-Hmi', $hmi, '-Kind', 'variable', '-Name', "bSelf$tag"), 'variable bSelf'),
            @(@('hmi', 'delete', '-Hmi', $hmi, '-Kind', 'alarm-group', '-Name', "AG_$tag"), 'alarm group'),
            @(@('hmi', 'delete', '-Hmi', $hmi, '-Kind', 'alarm-level', '-Value', "$levelNo"), 'alarm level')
        )
        $failed = [System.Collections.Generic.List[string]]::new()
        foreach ($step in $plan) {
            $rc = Invoke-IfaSelfInvoke -Arguments $step[0]
            if ($rc -ne 0) { $failed.Add("$($step[1])=$rc") }
        }
        # read back the variable: it is the one the write group created that really can be removed.
        # (Plans, cycles, records, text lists and variable tables cannot: those deletes are either
        # device-wide bulk calls or accept-and-drop - see the known-broken checks below.)
        $left = @(Get-IfaHmiVariables -Hmi $hmi -Table (Find-IfaHmiNode -Hmi $hmi -Name '默认变量表').identity | Where-Object { $_.name -eq "bSelf$tag" })
        if ($left.Count) { $failed.Add('variable-still-there') }
        if ($failed.Count) { "failed:$($failed -join ',')" } else { 'ok' }
    }
    # Name-or-guid resolution is documented for the logic commands and was broken for half of them
    # until 2026-09-16, so it gets its own guard: create by name, exercise the name-based reads and
    # writes, then delete by name and prove it is gone.
    Add-Check 'live-write' 'logic-name-roundtrip' 'ok' {
        if (-not $projectOpen -or $SkipWrites) { return 'skipped' }
        $p = @(Get-IfaPlcList); if (-not $p.Count) { return 'skipped' }
        $plc = $p[0].sName
        $pou = "ZT_Name$tag"
        $failed = [System.Collections.Generic.List[string]]::new()
        if ((Invoke-IfaSelfInvoke -Arguments @('logic', 'new', '-Plc', $plc, '-Name', $pou)) -ne 0) { $failed.Add('create') }
        if ((Invoke-IfaSelfInvoke -Arguments @('logic', 'pou', '-Plc', $plc, '-Node', $pou)) -ne 0) { $failed.Add('pou-by-name') }
        if ((Invoke-IfaSelfInvoke -Arguments @('logic', 'body', '-Plc', $plc, '-Node', $pou, '-Text', '(* name path *);')) -ne 0) { $failed.Add('body-by-name') }
        $tree = Get-IfaProgramTree -Plc $plc
        $gvl = $null
        $findGv = { param($nodes) foreach ($n in @($nodes)) {
                if ($n.type -eq 'Logic_GV') { return $n }
                if ($n.children) { $r = & $findGv $n.children; if ($r) { return $r } }
            } }
        $gvl = & $findGv $tree
        if ($gvl -and (Invoke-IfaSelfInvoke -Arguments @('logic', 'gv-get', '-Plc', $plc, '-Node', $gvl.name)) -ne 0) { $failed.Add('gv-get-by-name') }
        if ((Invoke-IfaSelfInvoke -Arguments @('logic', 'delete', '-Plc', $plc, '-Node', $pou)) -ne 0) { $failed.Add('delete') }
        if (Find-IfaNode -Nodes (Get-IfaProgramTree -Plc $plc) -Name $pou) { $failed.Add('pou-still-there') }
        if ($failed.Count) { "failed:$($failed -join ',')" } else { 'ok' }
    }
    Add-Check 'live-write' 'hmi-page-roundtrip' 'ok' {
        if (-not $projectOpen -or $SkipWrites) { return 'skipped' }
        $h = @(Get-IfaHmiList); if (-not $h.Count) { return 'skipped' }
        $hmi = $h[0].sName
        $page = "ZT_Page$tag"
        $failed = [System.Collections.Generic.List[string]]::new()
        if ((Invoke-IfaSelfInvoke -Arguments @('hmi', 'page-new', '-Hmi', $hmi, '-Name', $page, '-Blank')) -ne 0) { $failed.Add('create') }
        if ((Invoke-IfaSelfInvoke -Arguments @('hmi', 'node-delete', '-Hmi', $hmi, '-Node', $page)) -ne 0) { $failed.Add('delete') }
        $nodes = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/GetExportNodeItems' -Body @{ deviceId = $h[0].sDeviceId } -TimeoutSec 60
        if (Test-IfaTreeHasName -Nodes @($nodes.Data.data) -Name $page) { $failed.Add('page-still-there') }
        if ($failed.Count) { "failed:$($failed -join ',')" } else { 'ok' }
    }
    # snapshot create/list only touch the state directory, so this is safe to run anywhere. The
    # restore path cannot be tested here: it writes into the solutions folder, which a sandbox
    # cannot do - that case is covered by the unit test of Test-IfaRobocopySuccess instead.
    Add-Check 'live' 'snapshot-create-list' 'ok' {
        if (-not $projectOpen -or $SkipWrites) { return 'skipped' }
        $checkOut = & $PSCommandPath snapshot create -Note 'selftest' 2>&1
        $id = ([regex]::Match(($checkOut | Out-String), '"Id"\s*:\s*"([^"]+)"')).Groups[1].Value
        if (-not $id) {
            # keep the child's own words in the report: "no-id" alone hides the reason
            $why = (($checkOut | Out-String) -replace '\s+', ' ').Trim()
            if ($why.Length -gt 90) { $why = $why.Substring(0, 90) }
            return "no-id:$why"
        }
        $list = & $PSCommandPath snapshot list 2>&1
        if ("$list" -match [regex]::Escape($id)) { 'ok' } else { 'not-listed' }
    }
    Add-Check 'known-broken' 'export-formula' 'business-fail' {
        if ($SkipLive -or -not $projectOpen) { return 'skipped' }
        $h = @(Get-IfaHmiList); if (-not $h.Count) { return 'skipped' }
        Get-IfaCallStatus 'OpenApiView.v1.IViewDeviceProtoService/ExportFormula' @{ deviceId = $h[0].sDeviceId; filePath = (Join-Path (Get-IfaStateRoot) 'selftest-formula.dat') }
    }
    Add-Check 'known-broken' 'plcopenxml-path' 'unimplemented' {
        if ($SkipLive -or -not $projectOpen) { return 'skipped' }
        $p = @(Get-IfaPlcList); if (-not $p.Count) { return 'skipped' }
        Get-IfaCallStatus 'DeviceSystem.v1.IDeviceSystemService/GetPLCopenXmlPath' @{ deviceId = $p[0].sDeviceId }
    }
    # Measured 2026-09-16: DeleteTextListItems answers 30013 删除的项不存在 for a list that exists and
    # has items (same for DeleteTextLists), so text lists cannot be removed through the API at all.
    # This uses the suite's own throwaway list, so if iFA ever fixes the RPC the worst case is that
    # our test list loses its items - and the check reports CHANGED, which is exactly the signal.
    Add-Check 'known-broken' 'textlist-item-delete' 'business-fail' {
        if (-not $projectOpen -or $SkipWrites) { return 'skipped' }
        $h = @(Get-IfaHmiList); if (-not $h.Count) { return 'skipped' }
        Get-IfaCallStatus 'OpenApiView.v1.IViewDeviceProtoService/DeleteTextListItems' @{ deviceId = $h[0].sDeviceId; testListName = "TL_$tag" }
    }
    # DeleteVarTableNode looked like an accept-and-drop RPC (成功, table still in the tree) until the
    # snapshot step started flushing the project (save + close + reopen). On a *persisted* node the
    # delete works; what failed before was a table that only existed in iFA's memory. So this is a
    # positive check now: the table the write group created must really be gone.
    Add-Check 'live-write' 'vartable-delete' 'deleted' {
        if (-not $projectOpen -or $SkipWrites) { return 'skipped' }
        $h = @(Get-IfaHmiList); if (-not $h.Count) { return 'skipped' }
        # $vtNode, not $node: `$Node` is a [string] parameter, so a node object assigned to it is
        # silently stringified and `$node.identity` came out empty - the check then "passed" for
        # the wrong reason.
        $vtNode = Find-IfaHmiNode -Hmi $h[0].sName -Name "VT_$tag"
        if (-not $vtNode) { return 'skipped' }
        try {
            $null = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/DeleteVarTableNode' `
                -Body @{ deviceId = $h[0].sDeviceId; nodeId = $vtNode.identity } -TimeoutSec 60
        }
        catch { }
        $nodes = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/GetExportNodeItems' -Body @{ deviceId = $h[0].sDeviceId } -TimeoutSec 60
        if (Test-IfaTreeHasName -Nodes @($nodes.Data.data) -Name "VT_$tag") { 'no-effect' } else { 'deleted' }
    }

    $results = [System.Collections.Generic.List[hashtable]]::new()
    foreach ($c in $checks) {
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $actual = 'unknown'
        try {
            $actual = "$(& $c.body)"
            if (-not $actual) { $actual = 'ok' }
        }
        catch { $actual = "exception:$($_.Exception.Message)" }
        $sw.Stop()
        $expect = $c.expect
        $verdict = if ($actual -eq 'skipped') { 'SKIP' }
        elseif ($actual -eq $expect -or ($expect -eq 'business-fail' -and $actual -like 'business-fail*')) { 'PASS' }
        else { 'CHANGED' }
        $results.Add(@{ group = $c.group; id = $c.id; expect = $expect; actual = $actual
                verdict = $verdict; ms = $sw.ElapsedMilliseconds; note = $c.note })
        $colour = switch ($verdict) { 'PASS' { 'Green' } 'SKIP' { 'DarkGray' } default { 'Red' } }
        Write-Host ("  [{0,-7}] {1,-11} {2,-18} {3}" -f $verdict, $c.group, $c.id, $actual) -ForegroundColor $colour
    }

    $changed = @($results | Where-Object { $_.verdict -eq 'CHANGED' })
    $md = [System.Collections.Generic.List[string]]::new()
    $md.Add("# iFA capability self-test - $(Get-Date -Format 'yyyy-MM-dd HH:mm')")
    $md.Add("")
    $md.Add("endpoint live: $live   checks: $($results.Count)   changed: $($changed.Count)")
    $md.Add("")
    $md.Add("| verdict | group | check | expected | actual | ms |")
    $md.Add("| --- | --- | --- | --- | --- | --- |")
    foreach ($r in $results) {
        $a = "$($r.actual)" -replace '\|', '/'
        if ($a.Length -gt 70) { $a = $a.Substring(0, 70) + '...' }
        $md.Add("| **$($r.verdict)** | $($r.group) | $($r.id) | $($r.expect) | $a | $($r.ms) |")
    }
    $md.Add("")
    $md.Add("Expectations were measured on 2026-09-15 (references/17). A CHANGED row is either a")
    $md.Add("regression or a fix - record it before trusting the new behaviour.")
    $md.Add("")
    $md.Add("The live-write group creates real objects in the open project (variable ``bSelf$tag``,")
    $md.Add("and ``AG_``/``AL_``/``Rec_``/``TL_``/``Plan_``/``Cy_``/``VT_``/``SG_`` suffixed with the same")
    $md.Add("stamp) so it does not collide with your own names. Point it at a scratch project,")
    $md.Add("or delete those objects afterwards.")
    $outDir = if ($Out) { $Out } else { Join-Path (Get-IfaStateRoot) 'selftest' }
    New-Item -ItemType Directory -Force -Path $outDir | Out-Null
    $path = Join-Path $outDir ("selftest-{0}.md" -f (Get-Date -Format 'yyyyMMdd-HHmm'))
    $md -join "`n" | Set-Content -LiteralPath $path -Encoding utf8
    $results | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath ([IO.Path]::ChangeExtension($path, '.json')) -Encoding utf8
    Write-Output ""
    Write-Output ("self-test: {0} pass, {1} changed, {2} skipped -> {3}" -f
        @($results | Where-Object { $_.verdict -eq 'PASS' }).Count, $changed.Count,
        @($results | Where-Object { $_.verdict -eq 'SKIP' }).Count, $path)
    return $results
}

function Assert-IfaItemPresent {
    <#
        Write-after-read verification.

        iFA's write RPCs cannot be trusted on their own:

          * CreateDiscreteAlarms / CreateAnalogAlarms answer code 0 / data true and then
            drop the object (`GetDiscreteAlarms` stays empty);
          * CreateVariable and CreateAlarmLevels dereference optional nested objects
            without checking - a minimal payload can take the whole IDE down.

        So every write command in this CLI re-reads the list it just wrote to and fails
        loudly when the item is not there. Skip with -NoVerify only when you know the
        object is stored somewhere the read RPC does not show.
    #>
    param(
        [Parameter(Mandatory)][string]$Method,
        $Body,
        [Parameter(Mandatory)][string]$Name,
        [string]$What = 'object',
        [scriptblock]$Match
    )
    $r = Invoke-IfaCall -Method $Method -Body $Body -TimeoutSec 90
    Assert-IfaOk -Result $r -What "Read back $What" | Out-Null
    $items = @($r.Data.data)
    $hit = if ($Match) {
        $items | Where-Object { & $Match $_ } | Select-Object -First 1
    } else {
        $items | Where-Object { "$($_.name)" -eq $Name } | Select-Object -First 1
    }
    if (-not $hit) {
        throw @"
$What '$Name' was accepted by iFA but is missing when read back ($Method lists $(@($items).Count) item(s)).
iFA is known to accept-and-drop some writes - treat this one as FAILED, not done.
Background: references/10-known-limitations.md
"@
    }
    return $hit
}

# --- popup watcher (see scripts/popup-watch.ps1) ------------------------------------------------
# iFA raises a modal dialog for a failed build, an un-openable project and a dirty project close.
# The dialog lives on the IDE's UI thread with nobody there to click it, so long unattended
# commands start the watcher for the duration and stop it afterwards. The watcher runs as the
# scheduled task registered with `popup-watch.ps1 -RegisterTask`, because it needs the same
# elevation as iFA; until that task exists these helpers are silent no-ops, so nothing changes for
# someone who never registered it.
function Start-IfaPopupWatch {
    if ($NoWatchPopups) { return $false }
    if ($env:IFA_NO_POPUP_WATCH -eq '1') { return $false }
    # A nested invocation (blueprint runs the CLI again for its compile step) must not start a
    # second watcher - and above all must not stop the one its parent is relying on.
    if ($env:IFA_POPUP_WATCH -eq '1') { return $false }
    # In-process: this used to spawn `pwsh` to run popup-watch.ps1 -Start, which cost ~600 ms on every
    # compile / blueprint. $false = the scheduled task was never registered; stay quiet about that.
    if (-not (Start-IfaPopupWatchTask)) { return $false }
    $env:IFA_POPUP_WATCH = '1'
    Write-Host 'popup watcher started (dismisses iFA dialogs while this command runs)' -ForegroundColor DarkGray
    return $true
}

function Stop-IfaPopupWatch {
    if ($env:IFA_POPUP_WATCH -ne '1') { return }
    $env:IFA_POPUP_WATCH = ''
    Stop-IfaPopupWatchTask | Out-Null
}

function Complete-IfaMutation {
    <#
        Runs after every command. Saves, and — when asked — closes the project so
        iFA is left with nothing open. That is the only reliable way to stop its
        "项目已修改 - 是否保存对当前项目所做的更改?" prompt from appearing later:
        Project.Save does NOT clear iFA's internal modified flag, and the prompt
        itself cannot be answered from a non-elevated process (iFA runs elevated,
        so UIPI drops synthetic input).
    #>
    if (-not $script:mutated) { return }
    if ($NoSave) { Write-Host 'auto-save skipped (-NoSave); the project is now dirty and iFA may prompt on the next switch'; return }
    $path = Get-IfaSolutionPath
    if (-not $path) { return }
    Assert-IfaSafeToSave | Out-Null
    try {
        $r = Invoke-IfaCall -Method 'Project.v1.IProjectService/Save' -Body @{ savePath = $path } -TimeoutSec 300
        if (Test-IfaBusinessOk $r) { Write-Host "auto-saved: $path" }
        else { Write-Warning "auto-save failed: code=$($r.Code) $($r.Message)"; return }
    } catch {
        Write-Warning "auto-save failed: $($_.Exception.Message)"
        return
    }

    if ($CloseWhenDone -or ($env:IFA_CLOSE_WHEN_DONE -eq '1')) {
        $c = Invoke-IfaCall -Method 'Project.v1.IProjectService/CloseProject' -Body @{ isSave = 'true' } -TimeoutSec 300
        Assert-IfaOk -Result $c -What 'Close project at the end of the command' | Out-Null
        Start-Sleep -Milliseconds 800
        $has = Invoke-IfaCall -Method 'Project.v1.IProjectService/HasActiveProject' -Body @{}
        if ((Test-IfaBusinessOk $has) -and $has.Data.data) {
            throw 'Project was saved but iFA still has it open; refusing to report success. Close it from the UI.'
        }
        Write-Host 'closed the project so iFA has nothing to prompt about later'
    }
}

function Write-Json($Value) {
    if ($null -eq $Value) { Write-Output 'null'; return }
    ConvertTo-Json -InputObject $Value -Depth 30
}

function Write-Human($Object) {
    if ($null -eq $Object) { return }
    if ($Object -is [string]) { Write-Output $Object; return }
    $Object | Format-List * | Out-String -Width 200 | Write-Output
}

switch ($Command.ToLowerInvariant()) {

    'health' {
        $h = Get-IfaHealth -Endpoint $Ep
        Write-Output "Api directory : $($h.ApiDir)"
        Write-Output "Endpoint      : $($h.Endpoint)"
        Write-Output ''
        Write-Output "LIVE services ($($h.Live.Count))"
        $h.Live | ForEach-Object { Write-Output "  $_" }
        $missing = @($h.Declared | Where-Object { $_ -notin $h.Live })
        if ($missing.Count -gt 0) {
            Write-Output ''
            Write-Output "Declared but NOT registered ($($missing.Count))"
            $missing | ForEach-Object { Write-Output "  $_" }
        }
    }

    'services' {
        $schema = Initialize-IfaSchema
        $schema.Services.Keys | Sort-Object | ForEach-Object {
            Write-Output ("{0,-45} {1,3} rpcs" -f $_, $schema.Services[$_].Methods.Count)
        }
    }

    'methods' {
        $schema = Initialize-IfaSchema
        $sel = $SubCommand
        $matches = if ($sel) { @($schema.Services.Keys | Where-Object { $_ -like "*$sel*" }) } else { @($schema.Services.Keys) }
        if ($matches.Count -eq 0) { throw "No service matches '$sel'." }
        foreach ($name in ($matches | Sort-Object)) {
            Write-Output "service $name"
            foreach ($m in $schema.Services[$name].Methods) {
                Write-Output ("  rpc {0,-34} {1} -> {2}" -f $m.Name, $m.InputType.FullName, $m.OutputType.FullName)
            }
            Write-Output ''
        }
    }

    'describe' {
        if (-not $SubCommand) { throw 'describe needs a selector, e.g. Project.v1.IProjectService/Open' }
        $schema = Initialize-IfaSchema
        $target = $SubCommand
        $messageDescriptor = $null
        if ($target -notmatch '/') {
            if ($schema.Messages.ContainsKey($target)) { $messageDescriptor = $schema.Messages[$target] }
            else {
                $cand = @($schema.Messages.Keys | Where-Object { $_ -like "*$target" })
                if ($cand.Count -eq 1) { $messageDescriptor = $schema.Messages[$cand[0]] }
            }
        }
        if ($messageDescriptor) {
            Write-Output "message $($messageDescriptor.FullName) {"
            Get-IfaMessageShape -Descriptor $messageDescriptor -Depth 1 | ForEach-Object { Write-Output $_ }
            Write-Output '}'
        } else {
            $r = Resolve-IfaMethod -Selector $target
            Write-Output "service $($r.ServiceName)"
            Write-Output "  rpc $($r.MethodName)($($r.Method.InputType.FullName)) returns ($($r.Method.OutputType.FullName))"
            Write-Output "  path /$($r.ServiceName)/$($r.MethodName)"
            Write-Output "  streaming: client=$($r.Method.IsClientStreaming) server=$($r.Method.IsServerStreaming)"
            Write-Output ''
            Write-Output "request  $($r.Method.InputType.FullName) {"
            Get-IfaMessageShape -Descriptor $r.Method.InputType -Depth 1 | ForEach-Object { Write-Output $_ }
            Write-Output '}'
            Write-Output ''
            Write-Output "response $($r.Method.OutputType.FullName) {"
            Get-IfaMessageShape -Descriptor $r.Method.OutputType -Depth 1 | ForEach-Object { Write-Output $_ }
            Write-Output '}'
        }
    }

    'call' {
        if (-not $SubCommand) { throw 'call needs a selector, e.g. Project.v1.IProjectService/HasActiveProject' }
        $payload = '{}'
        if ($JsonFile) { $payload = Get-Content -LiteralPath $JsonFile -Raw }
        elseif ($Json) { $payload = $Json }
        $r = Invoke-IfaCall -Method $SubCommand -Body $payload -Endpoint $Ep -TimeoutSec $TimeoutSec
        Write-Json $r.Data
    }

    'schema' {
        $dump = Join-Path $PSScriptRoot 'dump-descriptors.ps1'
        $outDir = if ($Out) { $Out } else { Join-Path $PSScriptRoot '..\skills\ifa-openapi\references' }
        & $dump -ApiDir (Initialize-IfaSchema).ApiDir -OutDir $outDir
    }

    'env' {
        $report = [ordered]@{ collectedAt = (Get-Date).ToString('s') }
        $report.stateRoot = Initialize-IfaState
        try {
            $h = Get-IfaHealth -Endpoint $Ep
            $report.endpoint = @{ ok = $true; url = $h.Endpoint; apiDir = $h.ApiDir; liveServices = $h.Live }
        } catch {
            $report.endpoint = @{ ok = $false; url = $Ep; error = $_.Exception.Message }
        }
        $summary = Get-IfaSolutionSummary
        $report.solution = if ($summary) {
            @{
                open = $true; name = $summary.HeadField.Name; path = $summary.HeadField.SlnPath
                author = $summary.HeadField.Auther; type = $summary.HeadField.SlnType
                products = $summary.ProductsField
            }
        } else { @{ open = $false } }
        $report.devices = @(Get-IfaDeviceInventory)
        $report.plcs = @(Get-IfaPlcList)
        $report.hmis = @(Get-IfaHmiList)
        $report.logicDevices = @(Get-IfaLogicDevices)
        $report.deviceProfiles = @(Get-IfaDeviceProfiles)
        $compile = Get-IfaCompileReport
        $report.lastBuild = if ($compile) {
            @{ errors = @($compile.Errors); warnings = @($compile.Warnings); infos = $compile.Infos.Count }
        } else { @{ errors = @(); warnings = @(); infos = 0 } }
        $jsonOut = $report | ConvertTo-Json -Depth 20
        if ($Out) {
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Out) -ErrorAction SilentlyContinue | Out-Null
            $jsonOut | Set-Content -LiteralPath $Out -Encoding utf8
            Write-Output "wrote $Out"
        } else { Write-Output $jsonOut }
    }

    'doctor' {
        $ok = $true
        Write-Output 'iFA OpenAPI readiness'
        Write-Output '---------------------'
        try {
            $h = Get-IfaHealth -Endpoint $Ep
            Write-Output "[ok]   endpoint      $($h.Endpoint)  (live services: $($h.Live.Count))"
            Write-Output "       api dir       $($h.ApiDir)"
        } catch {
            Write-Output "[FAIL] endpoint      $($_.Exception.Message)"
            return
        }
        $r = Get-IfaReadiness
        if (-not $r.SolutionOpen) {
            Write-Output '[warn] solution      no solution is open'
            Write-Output "       advice        $($r.Advice)"
            return
        }
        Write-Output "[ok]   solution      $($r.Solution)"
        Write-Output "       path          $($r.Path)"
        if ($r.Ready) {
            Write-Output "[ok]   models        devices=$($r.Devices) plcs=$($r.Plcs) hmis=$($r.Hmis) logicDevices=$($r.LogicDevices)"
        } else {
            Write-Output "[FAIL] models        devices=$($r.Devices) plcs=$($r.Plcs) hmis=$($r.Hmis) logicDevices=$($r.LogicDevices)"
            Write-Output "       advice        $($r.Advice)"
            $ok = $false
        }
        if ($r.Plcs -gt 0) {
            $c = Get-IfaCompileReport
            if ($c) { Write-Output "[ok]   build log     errors=$($c.ErrorCount) warnings=$($c.WarningCount)  $($c.Summary)" }
            else { Write-Output '[warn] build log     empty (no build yet)' }
        }
        $profiles = @(Get-IfaDeviceProfiles)
        Write-Output "[ok]   profiles      $($profiles.Count) verified device model(s)"
        Write-Output "       state dir     $(Get-IfaStateRoot)"
        if (-not $ok) { exit 7 }
    }

    'project' {
        switch ($SubCommand) {
            'summary' { Write-Json (Get-IfaSolutionSummary) }
            'list' {
                $summary = Get-IfaSolutionSummary
                if (-not $summary) { Write-Output '(no solution open)' } else { Write-Human $summary.HeadField }
            }
            'open' {
                if (-not $Argument) { throw 'project open needs a path to a .fasln file, or to the folder that contains it' }
                $slnPath = Resolve-IfaSolutionFile -Path $Argument
                # Opening the solution that is ALREADY open used to close and reopen it, and iFA
                # reacts to that churn by wedging the solution: measured twice on 2026-09-16, the
                # next open answered 10014 获取资源失败 while every other project still opened, and
                # only an IDE restart cleared it. Same path = nothing to do.
                $currentPath = Get-IfaSolutionPath
                if ($currentPath) {
                    $cur = (Resolve-Path -LiteralPath $currentPath -ErrorAction SilentlyContinue).Path
                    if ($cur -and $cur -eq $slnPath) {
                        Write-Warning "'$slnPath' is already open - leaving it alone."
                        Write-Json (Get-IfaSolutionSummary).HeadField
                        break
                    }
                }
                # Close the current project OURSELVES first, with an explicit save
                # policy. Letting iFA close it implicitly raises the modal
                # "是否要保存当前项目?" prompt, which blocks the UI thread and the
                # gRPC call with it.
                if (-not $NoCloseCurrent) { Close-IfaCurrentProject -Why "opening $slnPath" | Out-Null }
                $r = Invoke-IfaCall -Method 'Project.v1.IProjectService/Open' -Body @{ solutionPath = $slnPath } -TimeoutSec $TimeoutSec
                if (-not (Test-IfaBusinessOk -Result $r)) {
                    # 10014 on Open is the signature of the "empty project" wedge:
                    # iFA is holding an 空项目 left behind by an earlier failed open,
                    # so it refuses every new one and the IDE pops
                    # "项目未找到或不存在".
                    $hint = ''
                    if ("$($r.Message)" -match '获取资源失败') {
                        $hint = "`n`n" +
                        "iFA answered 10014 获取资源失败. The IDE shows this as a modal`n" +
                        '"项目未找到或不存在", and it normally means iFA is sitting on an`n' +
                        "empty project (空项目) left behind by an earlier failed open.`n" +
                        "Close the project in the IDE, or restart iFA, then try again."
                    }
                    throw "Open $slnPath failed: code=$($r.Code) message=$($r.Message)$hint"
                }
                # remember it for the self-heal in a later process (the wedged API cannot be asked)
                Set-IfaRememberedSolution -Path $slnPath
                Write-Json $r.Data.data
            }
            'save' {
                $path = Get-IfaSolutionPath
                if (-not $path) { throw 'No solution is open.' }
                Assert-IfaSafeToSave | Out-Null
                $r = Invoke-IfaCall -Method 'Project.v1.IProjectService/Save' -Body @{ savePath = $path } -TimeoutSec 300
                Assert-IfaOk -Result $r -What 'Save solution' | Out-Null
                Write-Output "saved: $path"
            }
            'finish' {
                # End-of-task tidy-up: save, then close, both verified. Leaves iFA
                # with no open project, which is what stops the "项目已修改" prompt
                # from ever appearing when the user switches projects afterwards.
                $path = Get-IfaSolutionPath
                if (-not $path) { Write-Output 'no project is open'; return }
                Assert-IfaSafeToSave | Out-Null
                $s = Invoke-IfaCall -Method 'Project.v1.IProjectService/Save' -Body @{ savePath = $path } -TimeoutSec 300
                Assert-IfaOk -Result $s -What "Save $path" | Out-Null
                Write-Output "saved : $path"
                $c = Invoke-IfaCall -Method 'Project.v1.IProjectService/CloseProject' -Body @{ isSave = 'true' } -TimeoutSec 300
                Assert-IfaOk -Result $c -What 'Close project' | Out-Null
                Start-Sleep -Milliseconds 800
                $has = Invoke-IfaCall -Method 'Project.v1.IProjectService/HasActiveProject' -Body @{}
                if ((Test-IfaBusinessOk $has) -and $has.Data.data) {
                    throw 'Save succeeded but the project is still open; close it from the iFA UI.'
                }
                Write-Output 'closed: iFA now has no open project, so it cannot prompt about unsaved changes'
            }
            'close' {
                if ($Discard) {
                    Write-Warning '-Discard sends isSave=false, which iFA does not honour reliably: on a modified project it raises a save prompt that blocks the IDE, and the call can return "success" without closing anything. Use it only with a human present.'
                }
                $closed = Close-IfaCurrentProject -Why 'closing'
                if (-not $closed) { Write-Output 'no project is open' }
            }
            'new' {
                if (-not $Name) { throw 'project new needs -Name' }
                # iFA creates the folder itself, so a relative one would land inside the install
                # directory - resolve it against the caller's directory first.
                $folder = if ($Argument) { $Argument } elseif ($Out) { $Out } else { 'D:\iFA Evolution Data\Solutions' }
                $folder = Resolve-IfaCliPath $folder
                # A project we create here has a legitimately empty model, so the
                # save guard must let it through.
                $script:projectCreatedHere = $true
                if (-not $NoCloseCurrent) { Close-IfaCurrentProject -Why "creating $Name" | Out-Null }
                $r = Invoke-IfaCall -Method 'Project.v1.IProjectService/CreateStandardProject' `
                    -Body @{ slnFolder = $folder; slnName = $Name; author = $env:USERNAME; description = "$Note" } -TimeoutSec 300
                Assert-IfaOk -Result $r -What "Create project $Name" | Out-Null
                Set-IfaRememberedSolution -Path (Join-Path (Join-Path $folder $Name) "$Name.fasln")
                Write-Json $r.Data.data
            }
            'new-lib' {
                if (-not $Name) { throw 'project new-lib needs -Name' }
                $folder = if ($Argument) { $Argument } elseif ($Out) { $Out } else { 'D:\iFA Evolution Data\Solutions' }
                $folder = Resolve-IfaCliPath $folder
                $script:projectCreatedHere = $true
                if (-not $NoCloseCurrent) { Close-IfaCurrentProject -Why "creating library $Name" | Out-Null }
                $r = Invoke-IfaCall -Method 'Project.v1.IProjectService/CreateLibProject' `
                    -Body @{ libSlnFolder = $folder; libSlnName = $Name; author = $env:USERNAME; description = "$Note" } -TimeoutSec 300
                Assert-IfaOk -Result $r -What "Create library project $Name" | Out-Null
                Write-Json $r.Data.data
            }
            # The whole project tree, not just devices: PLC / HMI / library / hardware nodes in one
            # object. GetProjectTreeAllNodeItem is what the IDE's project pane shows;
            # -Export gives the node set that can be exported.
            'tree' {
                $method = if ($WithRelated) { 'GetProjectTreeExportNodeItem' } else { 'GetProjectTreeAllNodeItem' }
                $r = Invoke-IfaCall -Method "Project.v1.IProjectService/$method" -Body @{} -TimeoutSec 120
                Assert-IfaOk -Result $r -What 'Read the project tree' | Out-Null
                if ($RawJson) { Write-Json $r.Data.data; break }
                Write-Output ("project tree ({0})" -f $method)
                $walkProject = { param($nodes, $indent) foreach ($n in @($nodes)) {
                        Write-Output ("{0}{1,-34} {2,-22} {3}" -f $indent, $n.name, $n.type, $n.identity)
                        if ($n.children) { & $walkProject $n.children ("$indent  ") }
                    } }
                & $walkProject @($r.Data.data) ''
            }
            # CreateFolderNode: a folder in the project tree (organisational only).
            'folder-add' {
                if (-not $Name) { throw 'project folder-add needs -Name' }
                # Measured 2026-09-16: businessId 0 answers "Succeed." and creates nothing, while
                # businessId 1 + a real parent node works. The parent defaults to the project root.
                $parentId = "$Parent"
                if (-not $parentId) {
                    $t = Invoke-IfaCall -Method 'Project.v1.IProjectService/GetProjectTreeAllNodeItem' -Body @{} -TimeoutSec 60
                    Assert-IfaOk -Result $t -What 'Read the project tree (to find the root)' | Out-Null
                    $parentId = "$($t.Data.data.identity)"
                }
                if (-not $parentId) { throw 'project folder-add could not determine the parent node; pass -Parent <nodeId>' }
                $body = @{
                    businessId   = if ($DeviceType) { $DeviceType } else { 1 }
                    deviceId     = "$Id"
                    parentNodeId = $parentId
                    folderName   = $Name
                }
                $r = Invoke-IfaCall -Method 'Project.v1.IProjectService/CreateFolderNode' -Body $body -TimeoutSec 120
                Assert-IfaOk -Result $r -What "Create folder node '$Name'" | Out-Null
                $newId = "$($r.Data.data.identity)"
                if (-not $newId) { throw "iFA answered success but returned no node for '$Name' (businessId 0 behaves that way)." }
                # read back: the folder must be in the tree (iFA drops some writes silently)
                $tree = Invoke-IfaCall -Method 'Project.v1.IProjectService/GetProjectTreeAllNodeItem' -Body @{} -TimeoutSec 60
                if (-not (Test-IfaTreeHasName -Nodes @($tree.Data.data) -Name $Name)) {
                    throw "iFA answered success but '$Name' is not in the project tree (known accept-and-drop behaviour)."
                }
                Write-Json ([pscustomobject]@{ Name = $Name; NodeId = $newId; Parent = $parentId; Verified = $true
                        Note = 'project folder nodes cannot be deleted through the API - create them deliberately' })
            }
            'resource-groups' {
                $r = Invoke-IfaCall -Method 'Project.v1.IProjectService/GetProjectResourceGroup' -Body @{} -TimeoutSec 60
                Assert-IfaOk -Result $r -What 'Read resource groups' | Out-Null
                if ($RawJson) { Write-Json $r.Data.data; break }
                $walkGroup = { param($nodes, $indent) foreach ($n in @($nodes)) {
                        Write-Output ("{0}{1,-34} {2,-22} {3}" -f $indent, $n.name, $n.type, $n.identity)
                        if ($n.children) { & $walkGroup $n.children ("$indent  ") }
                    } }
                & $walkGroup @($r.Data.data) ''
            }
            'resource-group-add' {
                if (-not $Name) { throw 'project resource-group-add needs -Name' }
                # The parent group item is NOT optional despite the proto: leaving it out (or sending
                # an empty object) makes the server throw "InoNodeItem is null". A top-level group
                # therefore needs the resource-group root, which GetProjectResourceGroup returns.
                $root = $null
                $rg = Invoke-IfaCall -Method 'Project.v1.IProjectService/GetProjectResourceGroup' -Body @{} -TimeoutSec 60
                if (Test-IfaBusinessOk -Result $rg) { $root = $rg.Data.data }
                if (-not $root) { throw 'project resource-group-add could not read the resource-group root; open a project first.' }
                $body = @{ group = $Name; pareGroupItem = @{ Identity = "$($root.identity)"; sName = "$($root.name)"; Type = [int]$root.type } }
                $r = Invoke-IfaCall -Method 'Project.v1.IProjectService/CreateResourceGroup' -Body $body -TimeoutSec 120
                Assert-IfaOk -Result $r -What "Create resource group '$Name'" | Out-Null
                Write-Json $r.Data.data
            }
            # The five "Load…" RPCs return a bare bool: they populate the server's cached project
            # data set, they do not hand data back. Anything that reads devices straight after a
            # fresh Open usually depends on this having run, so there is one command for it.
            'refresh' {
                $rows = foreach ($m in @('GetResourceSummaryreturns', 'GetDeviceDataSet', 'GetRootDevices', 'GetDevicePorts', 'GetProtocols', 'GetDeviceLogicalLinks')) {
                    $sw = [Diagnostics.Stopwatch]::StartNew()
                    $state = 'ok'
                    try {
                        $r = Invoke-IfaCall -Method "Project.v1.IProjectService/$m" -Body @{} -TimeoutSec 60
                        if (-not (Test-IfaBusinessOk -Result $r)) { $state = "business:$($r.Code)" }
                    }
                    catch { $state = "exception:$($_.Exception.Message)" }
                    $sw.Stop()
                    [pscustomobject]@{ rpc = $m; state = $state; ms = $sw.ElapsedMilliseconds }
                }
                Write-Json @($rows)
            }
            default { throw "project needs one of: summary, list, open, save, finish, close, new, new-lib, tree, folder-add, resource-groups, resource-group-add, refresh" }
        }
    }

    'devices' {
        switch ($SubCommand) {
            'tree' { Write-Json @(Get-IfaDeviceTree) }
            'inventory' { Write-Json @(Get-IfaDeviceInventory) }
            'models' {
                $candidates = Get-IfaDeviceModelCandidates -Pattern $(if ($Model) { $Model } else { '\b(EVO|AM|GL|GR|IS|SV|MD|IT|HC|CP|H5U|H1U)[0-9]{2,4}[A-Za-z0-9\-]{0,8}' })
                Write-Output "harvested $($candidates.Count) candidate tokens"
                $candidates | ForEach-Object { Write-Output "  $_" }
                Write-Output ''
                Write-Output 'Use:  ifa.ps1 devices validate -Model <model> [-DeviceType 1]'
            }
            'validate' {
                if (-not $Model) { throw 'devices validate needs -Model' }
                $md5 = Test-IfaDeviceModel -Model $Model -DeviceType $DeviceType
                if ($md5) {
                    Add-IfaDeviceProfile -Model $Model -DeviceType $DeviceType -Md5 $md5 -Source 'oracle' | Out-Null
                    Write-Output "VALID   model=$Model deviceType=$DeviceType md5=$md5"
                } else {
                    Write-Output "INVALID model=$Model deviceType=$DeviceType (iFA returned 获取Md5码失败)"
                    exit 3
                }
            }
            'profiles' { Write-Json @(Get-IfaDeviceProfiles) }
            'discover' {
                Write-Output "harvesting candidates from the iFA install and verifying each against the live oracle..."
                $extra = if ($Model) { @($Model) } else { @() }
                $result = Discover-IfaDeviceModels -DeviceType $DeviceType -Extra $extra -OnProgress {
                    param($c, $i, $n)
                    if ($i % 10 -eq 0 -or $i -eq $n) { Write-Host "  checked $i/$n" }
                }
                Write-Output ''
                Write-Output "checked  : $($result.Checked)"
                Write-Output "verified : $($result.Verified.Count)"
                $result.Verified | ForEach-Object { Write-Output ("  {0,-22} type={1} md5={2}" -f $_.model, $_.deviceType, $_.md5) }
            }
            'add' {
                if (-not $Model -or -not $Name) { throw 'devices add needs -Model and -Name' }
                Write-Json (New-IfaPlc -Model $Model -Name $Name -DeviceType $DeviceType)
            }
            'item' {
                if (-not $Name) { throw 'devices item needs -Name' }
                $r = Invoke-IfaCall -Method 'DeviceSystem.v1.IDeviceSystemService/GetDeviceItem' -Body @{ deviceName = $Name } -TimeoutSec 60
                Assert-IfaOk -Result $r -What "Read device $Name" | Out-Null
                Write-Json $r.Data.data
            }
            'rename' {
                if (-not $Id -or -not $Name) { throw 'devices rename needs -Id <guid> and -Name <new name>' }
                $r = Invoke-IfaCall -Method 'DeviceSystem.v1.IDeviceSystemService/RenameDevice' -Body @{ deviceId = $Id; name = $Name } -TimeoutSec 120
                Assert-IfaOk -Result $r -What "Rename device $Id to $Name" | Out-Null
                if (-not $NoVerify) {
                    $tree = @(Get-IfaDeviceTree)
                    $hit = $tree | Where-Object { "$($_.identity)" -eq $Id } | Select-Object -First 1
                    if (-not $hit -or "$($hit.name)" -ne $Name) {
                        throw "rename reported success but the device tree still shows '$($hit.name)'"
                    }
                }
                Write-Output "device $Id renamed to '$Name'$(if (-not $NoVerify) { ' and verified in the tree' })"
            }
            'ports' {
                if (-not $Id) { throw 'devices ports needs -Id <device guid>' }
                $r = Invoke-IfaCall -Method 'DeviceSystem.v1.IDeviceSystemService/GetDevicePortItems' -Body @{ deviceId = $Id } -TimeoutSec 60
                Assert-IfaOk -Result $r -What 'Read device ports' | Out-Null
                Write-Json @($r.Data.data)
            }
            'networks' {
                $summary = [ordered]@{}
                foreach ($pair in @(
                        @('interfaces', 'GetNetworkInterfaces'),
                        @('commuteInterfaces', 'GetCommuteInterfaces'),
                        @('selectedInterface', 'GetSelectedInterFace'),
                        @('selectedFilter', 'GetSelectedDeviceFilter'),
                        @('communicationTypes', 'GetCommunicationTypes'))) {
                    $r = Invoke-IfaCall -Method "DeviceSystem.v1.IDeviceSystemService/$($pair[1])" -Body @{} -TimeoutSec 60
                    $summary[$pair[0]] = if (Test-IfaBusinessOk -Result $r) { $r.Data } else { $null }
                }
                Write-Json $summary
            }
            # ---------------------------------------------------------------- P2 device editing
            # Deleting a device is the single most dangerous call in the API (it once took an
            # unrelated PLC with it), so it needs -Force and it verifies the tree afterwards.
            'delete' {
                if (-not $Id) { throw 'devices delete needs -Id <device guid>' }
                if (-not $Force) {
                    throw "devices delete removes a device and everything under it - and iFA has been observed to take an unrelated device with it.`n  Take a snapshot first (ifa.ps1 snapshot create) and re-run with -Force to confirm."
                }
                Write-Json (Remove-IfaDevice -DeviceId $Id -NoVerify:$NoVerify)
            }
            'copy' {
                if (-not $Id) { throw 'devices copy needs -Id <device guid>' }
                Write-Json (Copy-IfaDevice -DeviceId $Id)
            }
            'paste' {
                if (-not $Id) { throw 'devices paste needs -Id <parent device guid>' }
                Write-Json (Paste-IfaDevice -ParentDeviceId $Id)
            }
            'replace-type' {
                if (-not $Id -or -not $Model) { throw 'devices replace-type needs -Id <device guid> and -Model <model|md5>' }
                $md5 = Resolve-IfaMd5OrModel -Value $Model -DeviceType $DeviceType
                Write-Json (Set-IfaDeviceType -DeviceId $Id -Md5 $md5 -NoVerify:$NoVerify)
            }
            'create-by-type' {
                if (-not $Model -or -not $Name) { throw 'devices create-by-type needs -Model <typeName> and -Name <deviceName>' }
                $parent = if ($Parent) { $Parent } else { '00000000-0000-0000-0000-000000000000' }
                Write-Json (New-IfaDeviceByTypeName -TypeName $Model -Name $Name -Version "$Note" -ParentNodeId $parent)
            }
            'sub-add' {
                if (-not $Id -or -not $Model -or -not $Name) { throw 'devices sub-add needs -Id <portId>, -Model <model|md5> and -Name' }
                Write-Json (Invoke-IfaSubDevice -Action add -ParentId $Id -Md5 (Resolve-IfaMd5OrModel -Value $Model -DeviceType $DeviceType) -Name $Name)
            }
            'sub-insert' {
                if (-not $Id -or -not $Model) { throw 'devices sub-insert needs -Id <parentId>, -Model <model|md5> [-Level <order>] [-Name]' }
                Write-Json (Invoke-IfaSubDevice -Action insert -ParentId $Id -Md5 (Resolve-IfaMd5OrModel -Value $Model -DeviceType $DeviceType) -Name "$Name" -Order $Level)
            }
            'sub-delete' { if (-not $Id) { throw 'devices sub-delete needs -Id <subDeviceEntityId>' }; Write-Json (Invoke-IfaSubDevice -Action delete -EntityId $Id) }
            'sub-copy' { if (-not $Id) { throw 'devices sub-copy needs -Id <subDeviceEntityId>' }; Write-Json (Invoke-IfaSubDevice -Action copy -EntityId $Id) }
            'sub-paste' { if (-not $Id -or -not $Value) { throw 'devices sub-paste needs -Id <parentId> and -Value <subDeviceEntityId>' }; Write-Json (Invoke-IfaSubDevice -Action paste -ParentId $Id -EntityId $Value) }
            'sub-move' { if (-not $Id -or -not $Value) { throw 'devices sub-move needs -Id <parentId>, -Value <subDeviceEntityId> [-Level <order>]' }; Write-Json (Invoke-IfaSubDevice -Action move -ParentId $Id -EntityId $Value -Order $Level) }
            'sub-exchange' { if (-not $Id -or -not $Value -or -not $Argument) { throw 'devices sub-exchange needs -Id <parentId>, -Value <id1> and -Argument <id2>' }; Write-Json (Invoke-IfaSubDevice -Action exchange -ParentId $Id -EntityId $Value -EntityId2 $Argument) }
            'port-assign' { if (-not $Id -or -not $Parent) { throw 'devices port-assign needs -Id <portId> and -Parent <parentDeviceId>' }; Write-Json (Set-IfaDevicePortAssignment -PortId $Id -ParentDeviceId $Parent) }
            'port-unassign' { if (-not $Id -or -not $Parent) { throw 'devices port-unassign needs -Id <portId> and -Parent <parentDeviceId>' }; Write-Json (Set-IfaDevicePortAssignment -PortId $Id -ParentDeviceId $Parent -Unassign) }
            'protocol-add' { if (-not $Id) { throw 'devices protocol-add needs -Id <portId> [-DeviceType <protocolType>]' }; Write-Json (Set-IfaPortProtocol -PortId $Id -ProtocolType $DeviceType) }
            'protocol-remove' { if (-not $Id -or -not $Value) { throw 'devices protocol-remove needs -Id <portId> and -Value <protocolId>' }; Write-Json (Set-IfaPortProtocol -PortId $Id -ProtocolId $Value -Remove) }
            'links' {
                if (-not $Node) { throw 'devices links needs -Node <portId>' }
                $r = Invoke-IfaCall -Method 'DeviceSystem.v1.IDeviceSystemService/GetLinksByPort' -Body @{ portId = $Node } -TimeoutSec 60
                if (Test-IfaBusinessOk -Result $r) { Write-Json $r.Data } else { Write-Json ([pscustomobject]@{ code = $r.Code; message = $r.Message }) }
            }
            'link-delete' { if (-not $Id) { throw 'devices link-delete needs -Id <linkId>' }; Write-Json (Remove-IfaLink -LinkId $Id) }
            'data-set' { if (-not $Id -or -not $Name) { throw 'devices data-set needs -Id <device_code> -Name <item> -Text <value> [-Node <sn_code>]' }; Write-Json (Set-IfaDeviceDataItem -DeviceCode $Id -SnCode "$Node" -ItemName $Name -ItemValue "$Text") }
            'data-remove' { if (-not $Id -or -not $Name) { throw 'devices data-remove needs -Id <device_code> -Name <item> [-Node <sn_code>]' }; Write-Json (Set-IfaDeviceDataItem -DeviceCode $Id -SnCode "$Node" -ItemName $Name -Remove) }
            # ---------------------------------------------------------------- read / diagnostics
            'comm-interfaces' { $r = Invoke-IfaCall -Method 'DeviceSystem.v1.IDeviceSystemService/GetCommuteInterfaces' -Body @{} -TimeoutSec 60; Write-Json $r.Data }
            'selected-interface' { $r = Invoke-IfaCall -Method 'DeviceSystem.v1.IDeviceSystemService/GetSelectedInterFace' -Body @{} -TimeoutSec 60; Write-Json $r.Data }
            'selected-filter' {
                $flag = if ($Value) { [int]$Value -ne 0 } else { $false }
                $r = Invoke-IfaCall -Method 'DeviceSystem.v1.IDeviceSystemService/GetSelectedDeviceFilter' -Body @{ isSelectedDevice = $flag } -TimeoutSec 60
                Write-Json $r.Data
            }
            'comm-types' { $r = Invoke-IfaCall -Method 'DeviceSystem.v1.IDeviceSystemService/GetCommunicationTypes' -Body @{} -TimeoutSec 60; Write-Json $r.Data }
            'compile-filter' { $r = Invoke-IfaCall -Method 'DeviceSystem.v1.IDeviceSystemService/GetCompileInfoFilter' -Body @{} -TimeoutSec 60; Write-Json $r.Data }
            'ai-compile' {
                if (-not $Name) { throw 'devices ai-compile needs -Name <deviceName>' }
                $r = Invoke-IfaCall -Method 'DeviceSystem.v1.IDeviceSystemService/AICompile' -Body @{ deviceName = $Name } -TimeoutSec 600
                Assert-IfaOk -Result $r -What "AI compile $Name" | Out-Null
                Write-Json $r.Data
            }

            # ---- P10: the families that touch real hardware or open iFA's own dialogs ------------
            # Every one of them refuses to run without -Force, says out loud what it is about to do,
            # and runs with the popup watcher attached, because that is what keeps iFA's scan /
            # download windows from blocking the call. See references/21-dangerous-interfaces.md.
            'scan' {
                <#
                    ScanAllDevice / ScanDeviceByIP. iFA opens its own scan window while the RPC waits,
                    and the result needs a human to confirm before anything is done with it.

                      devices scan -Force [-Seconds 30] [-Plc PLC_1]     # scan the configured ports
                      devices scan -Force -Ip 192.168.1.10               # ask one address
                #>
                if (-not $Force) {
                    Write-Output 'devices scan is a guarded command: it opens iFA''s device-scan window and its result needs a human to confirm.'
                    Write-Output '  re-run with -Force to proceed (the popup watcher is started automatically when its task is registered):'
                    Write-Output ("    pwsh -File {0} devices scan -Force [-Ip <addr>] [-Seconds {1}]" -f $PSCommandPath, ($(if ($TimeoutSec -lt 600) { $TimeoutSec } else { 30 })))
                    exit 5
                }
                $seconds = if ($TimeoutSec -lt 600) { $TimeoutSec } else { 30 }
                $d = if ($Plc) { Resolve-IfaPlc -Plc $Plc } else { (Get-IfaPlcList)[0] }
                if (-not $d) { throw 'no PLC is open; pass -Plc <name|guid>' }
                $watch = Start-IfaPopupWatch
                try {
                    if ($Value -or $Name -match '^\d+\.\d+\.\d+\.\d+$') {
                        $ip = if ($Value) { $Value } else { $Name }
                        Write-Warning "asking one address ($ip); iFA may still open its scan window"
                        $r = Invoke-IfaCall -Method 'DeviceSystem.v1.IDeviceSystemService/ScanDeviceByIP' `
                            -Body @{ deviceId = $d.identity; ipAdress = "$ip"; port = 0 } -TimeoutSec $seconds
                    }
                    else {
                        Write-Warning "scanning the configured ports for up to ${seconds}s - iFA's own scan window may appear"
                        $r = Invoke-IfaCall -Method 'DeviceSystem.v1.IDeviceSystemService/ScanAllDevice' `
                            -Body @{ selectedDeviceType = 0; selectedInterPort = 0 } -TimeoutSec $seconds
                    }
                }
                catch {
                    Write-Warning "the scan did not come back ($($_.Exception.Message)); asking iFA to cancel it"
                    try { Invoke-IfaCall -Method 'DeviceSystem.v1.IDeviceSystemService/CancelScanDevice' -Body @{ deviceId = $d.identity } -TimeoutSec 60 | Out-Null } catch { }
                    throw
                }
                finally { if ($watch) { Stop-IfaPopupWatch } }
                if (-not (Test-IfaBusinessOk -Result $r)) {
                    Write-Output ("scan    : FAILED code=$($r.Code) $($r.Message)")
                    $hint = Get-IfaErrorHint $r.Code
                    if ($hint) { Write-Output "  what to do : $hint" }
                    exit 5
                }
                $found = @($r.Data.data)
                Write-Output ("scan    : {0} device(s) answered" -f $found.Count)
                foreach ($s in $found) {
                    Write-Output ("  {0,-22} type={1,-10} ip={2,-16} sn={3} flash={4}" -f $s.deviceName, $s.deviceType, $s.iP, $s.serialNumber, $s.isFlash)
                }
                if (-not $found.Count) { Write-Warning 'nothing found - with no hardware on the network this is the expected answer' }
                else { Write-Warning 'confirm the list before using it: a scan is a real device operation' }
            }
            'online' {
                if (-not $Force) { Write-Output 'devices online connects the IDE to real hardware - re-run with -Force'; exit 5 }
                $d = if ($Plc) { Resolve-IfaPlc -Plc $Plc } else { (Get-IfaPlcList)[0] }
                if (-not $d) { throw 'no PLC is open; pass -Plc <name|guid>' }
                # iFA may raise its own connection window; keep the watcher attached like the other
                # hardware-touching commands do
                $watch = Start-IfaPopupWatch
                try { $r = Invoke-IfaCall -Method 'DeviceSystem.v1.IDeviceSystemService/DeviceOnline' -Body @{ deviceId = $d.identity } -TimeoutSec $TimeoutSec }
                finally { if ($watch) { Stop-IfaPopupWatch } }
                if (Test-IfaBusinessOk -Result $r) { Write-Output "online  : $($d.name)" } else { Write-Output "online  : FAILED code=$($r.Code) $($r.Message)"; exit 5 }
            }
            'offline' {
                if (-not $Force) { Write-Output 'devices offline changes the IDE''s connection to real hardware - re-run with -Force'; exit 5 }
                $d = if ($Plc) { Resolve-IfaPlc -Plc $Plc } else { (Get-IfaPlcList)[0] }
                if (-not $d) { throw 'no PLC is open; pass -Plc <name|guid>' }
                $watch = Start-IfaPopupWatch
                try { $r = Invoke-IfaCall -Method 'DeviceSystem.v1.IDeviceSystemService/DeviceOffline' -Body @{ deviceId = $d.identity } -TimeoutSec $TimeoutSec }
                finally { if ($watch) { Stop-IfaPopupWatch } }
                if (Test-IfaBusinessOk -Result $r) { Write-Output "offline : $($d.name)" } else { Write-Output "offline : FAILED code=$($r.Code) $($r.Message)"; exit 5 }
            }
            'download' {
                <#
                    BeforeDownloadData -> DownloadData -> AfterDownloadData. This writes to physical
                    hardware, so it is fenced three ways: -Force, a snapshot beforehand, and a clean
                    compile - plus the popup watcher, because iFA shows its own download window.
                #>
                if (-not $Force) {
                    Write-Output 'devices download writes to PHYSICAL HARDWARE - re-run with -Force only with the machine in front of you.'
                    Write-Output '  it also needs: a zero-error compile, and it takes a snapshot first (unless -NoSnapshot).'
                    exit 5
                }
                $d = if ($Plc) { Resolve-IfaPlc -Plc $Plc } else { (Get-IfaPlcList)[0] }
                if (-not $d) { throw 'no PLC is open; pass -Plc <name|guid>' }
                Write-Output "compile : checking '$($d.name)' before anything is sent to hardware"
                $c = Invoke-IfaCompile -Plc $d.identity -TimeoutSec 600
                Write-Output ("          errors=$($c.ErrorCount) warnings=$($c.WarningCount)")
                if (-not $c.Ok) {
                    Write-Warning 'refusing to download a project that does not compile with zero errors'
                    exit 4
                }
                if (-not $NoSnapshot) {
                    $snap = New-IfaSnapshot -Note 'before download'
                    Write-Output ("snapshot: {0}" -f $snap.Id)
                }
                $watch = Start-IfaPopupWatch
                try {
                    $before = Invoke-IfaCall -Method 'DeviceSystem.v1.IDeviceSystemService/BeforeDownloadData' -Body @{ deviceId = $d.identity } -TimeoutSec $TimeoutSec
                    if (-not (Test-IfaBusinessOk -Result $before)) {
                        Write-Output ("before  : FAILED code=$($before.Code) $($before.Message)")
                        $hint = Get-IfaErrorHint $before.Code
                        if ($hint) { Write-Output "  what to do : $hint" }
                        exit 5
                    }
                    $items = @($before.Data.data)
                    Write-Output ("before  : {0} item(s) to bring online" -f $items.Count)
                    foreach ($i in $items) { Write-Output ("  {0,-28} {1}" -f $i.oriID, $i.actionDescribe) }
                    $dl = Invoke-IfaCall -Method 'DeviceSystem.v1.IDeviceSystemService/DownloadData' -Body @{ data = $items } -TimeoutSec $TimeoutSec
                    if (-not (Test-IfaBusinessOk -Result $dl)) {
                        Write-Output ("download: FAILED code=$($dl.Code) $($dl.Message)")
                        $hint = Get-IfaErrorHint $dl.Code
                        if ($hint) { Write-Output "  what to do : $hint" }
                        exit 5
                    }
                    Write-Output ("download: {0} stage(s) reported" -f @($dl.Data.data).Count)
                    foreach ($i in @($dl.Data.data)) { Write-Output ("  {0,-12} {1,-10} {2}" -f $i.stage, $i.State, $i.actionDescribe) }
                    $after = Invoke-IfaCall -Method 'DeviceSystem.v1.IDeviceSystemService/AfterDownloadData' -Body @{ data = @($dl.Data.data) } -TimeoutSec $TimeoutSec
                    Write-Output ("after   : $(if (Test-IfaBusinessOk -Result $after) { 'ok' } else { "code=$($after.Code) $($after.Message)" })")
                }
                finally { if ($watch) { Stop-IfaPopupWatch } }
            }
            'license' {
                <#
                    Read-only half of the licence family: the device's fingerprint, and the licence
                    request it implies. Both want a real device code (from the device itself), so on a
                    simulated project the answer is the refusal this prints.
                #>
                if (-not $Value) { throw 'devices license needs -Value <device_code> [-Name <sn_code>] (the code comes from the device, not from the project)' }
                $fp = Invoke-IfaCall -Method 'DeviceSystem.v1.IDeviceSystemService/GetDeviceFingerprint' -Body @{ device_code = "$Value" } -TimeoutSec 120
                if (Test-IfaBusinessOk -Result $fp) {
                    # measured 2026-09-17: an unknown device code is not an error - iFA answers success
                    # with no data, so say that instead of printing an empty string
                    if ("$($fp.Data.data)") { Write-Output ("fingerprint: $($fp.Data.data)") }
                    else { Write-Output 'fingerprint: (no data - the code was not recognised, or the device is not connected)' }
                }
                else {
                    Write-Output ("fingerprint: FAILED code=$($fp.Code) $($fp.Message)")
                    $hint = Get-IfaErrorHint $fp.Code
                    if ($hint) { Write-Output "  what to do : $hint" }
                }
                $lic = Invoke-IfaCall -Method 'DeviceSystem.v1.IDeviceSystemService/GetDeviceLicenseReq' `
                    -Body @{ device_code = "$Value"; sn_code = "$Name" } -TimeoutSec 120
                if (Test-IfaBusinessOk -Result $lic) {
                    if ("$($lic.Data.data)") { Write-Output ("licence    : $($lic.Data.data)") }
                    else {
                        Write-Output 'licence    : (no data - this is what a simulated project answers; the real flow needs the device code from a connected device)'
                        exit 5
                    }
                }
                else {
                    Write-Output ("licence    : FAILED code=$($lic.Code) $($lic.Message)")
                    $hint = Get-IfaErrorHint $lic.Code
                    if ($hint) { Write-Output "  what to do : $hint" }
                    exit 5
                }
            }
            'module-add' {
                <#
                    The module-addition family, as a CONTROLLED attempt: one call, and whatever the
                    failure leaves behind is removed before the command returns.

                    Why it needs that: measured 2026-09-16/17, `AddInputOutputModule` answers 10004 for
                    every module type that can be discovered, `AddNetworkSlaveModule` 10005,
                    `AddServoSystem` 10006 - and each failed call still puts an orphan rack and power
                    supply into the device tree. Looping it is how a project fills up with debris, so
                    this makes exactly one attempt and cleans up the difference in the tree.

                      devices module-add -Force -Kind module -Name PLC_1 -Model GL10-0016ETP
                      devices module-add -Force -Kind slave  -Name PLC_1 -Port EtherCAT -Model <type>

                    -Kind coupler needs -Port <rtuName>; -Kind servo needs -Port <portName>.
                #>
                $kind = if ($Kind) { "$Kind" } else { 'module' }
                if ($kind -notin @('module', 'coupler', 'slave', 'servo')) { throw "devices module-add -Kind must be module|slave|servo|coupler (got '$kind')" }
                if (-not $Name -or -not $Model) { throw "devices module-add needs -Name <plc> and -Model <type name> (-Kind $kind)" }
                if (-not $Force) {
                    Write-Output "devices module-add ($kind) is a guarded command: on this build the family fails"
                    Write-Output '  (10004/10005/10006) and each failure still leaves an orphan rack + power supply.'
                    Write-Output '  It makes ONE attempt, removes what appeared, and reports the code. Re-run with -Force:'
                    Write-Output ("    pwsh -File {0} devices module-add -Force -Kind {1} -Name {2} -Model <type>" -f $PSCommandPath, $kind, $Name)
                    exit 5
                }
                $method = switch ($kind) {
                    'module' { 'AddInputOutputModule' }
                    'coupler' { 'AddInputOutputModuleOfCoupler' }
                    'slave' { 'AddNetworkSlaveModule' }
                    'servo' { 'AddServoSystem' }
                }
                $body = switch ($kind) {
                    'module' { @{ plcName = "$Name"; iOTypeName = "$Model"; count = 1 } }
                    'coupler' {
                        if (-not $Group) { throw 'devices module-add -Kind coupler needs -Group <rtuName> (the coupler it goes into)' }
                        @{ plcName = "$Name"; rtuName = "$Group"; iOTypeName = "$Model"; count = 1 }
                    }
                    'slave' {
                        if (-not $Group) { throw 'devices module-add -Kind slave needs -Group <portName> (usually EtherCAT)' }
                        @{ plcName = "$Name"; portName = "$Group"; slaveTypeName = "$Model"; count = 1 }
                    }
                    'servo' {
                        if (-not $Group) { throw 'devices module-add -Kind servo needs -Group <portName>' }
                        @{ plcName = "$Name"; portName = "$Group"; servoTypeName = "$Model"; count = 1 }
                    }
                }
                Write-Warning "one attempt, then cleanup: iFA is expected to refuse this ($kind / $Model)"
                $beforeIds = @(Get-IfaDeviceInventory | ForEach-Object { "$($_.identity)" })
                $snapshotId = ''
                if (-not $NoSnapshot) {
                    try { $snapshotId = "$((New-IfaSnapshot -Note "before module-add $kind").Id)" } catch { Write-Warning "snapshot failed: $($_.Exception.Message)" }
                }
                $result = $null
                try {
                    $result = Invoke-IfaCall -Method "DeviceSystem.v1.IDeviceSystemService/$method" -Body $body -TimeoutSec 180
                }
                catch { $result = $null; Write-Warning "the call itself failed: $($_.Exception.Message)" }
                $okCall = ($result -and (Test-IfaBusinessOk -Result $result))

                # whatever appeared in the tree since the call goes away again
                $newIds = @(Get-IfaDeviceInventory | Where-Object { "$($_.identity)" -notin $beforeIds } | ForEach-Object { "$($_.identity)" })
                $removed = 0
                foreach ($id in $newIds) {
                    try { Remove-IfaDevice -DeviceId $id -NoVerify | Out-Null; $removed++ } catch { }
                }
                if ($okCall) {
                    Write-Output ("module-add: iFA accepted '$Model' ({0} new node(s){1})" -f $newIds.Count, $(if ($removed) { ", $removed removed again" } else { '' }))
                }
                else {
                    $code = if ($result) { $result.Code } else { '' }
                    $message = if ($result) { $result.Message } else { 'transport failure' }
                    Write-Output ("module-add: FAILED code=$code $message")
                    if ($removed) { Write-Output ("  cleaned up : removed $removed orphan node(s) the failed call left behind") }
                    if ($snapshotId) { Write-Output ("  snapshot   : $snapshotId") }
                    $hint = Get-IfaErrorHint $code
                    if ($hint) { Write-Output "  what to do : $hint" }
                    Write-Output '  in short  : add modules in the iFA IDE; this family is not usable through the API'
                    exit 5
                }
            }
            'link-create' {
                <#
                    CreateLinker / CreateLink are NOT wrapped, on purpose: CreateLinker terminated
                    iFA.exe once (module 10 §10.8.1) and there is no verification path afterwards. The
                    safe route to the same goal - an HMI talking to a PLC - is `hmi link-plc`, which
                    wraps ConnectHMIToPLC and verifies.
                #>
                Write-Output 'devices link-create refuses to run: CreateLinker once terminated iFA.exe and CreateLink has no verification path.'
                Write-Output '  use instead : ifa.ps1 hmi link-plc -Hmi <hmi> -Plc <plc> [-PlcIp <ip>] [-HmiIp <ip>]   (ConnectHMIToPLC, verified)'
                Write-Output '  or          : configure the connection in the iFA IDE (连接 / Linker)'
                exit 5
            }
            default { throw "devices needs one of: tree, inventory, models, validate, profiles, discover, add, item, rename, ports, networks, delete, copy, paste, replace-type, create-by-type, sub-add, sub-insert, sub-delete, sub-copy, sub-paste, sub-move, sub-exchange, port-assign, port-unassign, protocol-add, protocol-remove, links, link-delete, link-create, data-set, data-remove, comm-interfaces, selected-interface, selected-filter, comm-types, compile-filter, ai-compile, scan, online, offline, download, license, module-add" }
        }
    }

    'snapshot' {
        switch ($SubCommand) {
            'create' { Write-Json (New-IfaSnapshot -Note "$Note") }
            'list' { Write-Json @(Get-IfaSnapshotList) }
            'restore' {
                if (-not $Id) { throw 'snapshot restore needs -Id' }
                Write-Json (Restore-IfaSnapshot -Id $Id -NoReopen:(-not $Force))
            }
            default { throw "snapshot needs one of: create, list, restore" }
        }
    }

    'compile' {
        if (-not $Plc) {
            $plcs = Get-IfaPlcList
            if ($plcs.Count -eq 0) { throw 'No PLC in the open solution; pass -Plc <name|guid>.' }
            $Plc = $plcs[0].sName
        }
        # A failing build makes iFA raise its 编译 dialog. It normally closes itself, but while it is
        # up the IDE's main window is disabled - which is exactly when the watcher is needed.
        $watch = Start-IfaPopupWatch
        try { $result = Invoke-IfaCompile -Plc $Plc -TimeoutSec $TimeoutSec }
        finally { if ($watch) { Stop-IfaPopupWatch } }
        Write-Output "PLC      : $($result.Plc)"
        Write-Output "elapsed  : $($result.ElapsedSec)s"
        Write-Output "errors   : $($result.ErrorCount)"
        Write-Output "warnings : $($result.WarningCount)"
        if ($result.Summary) { Write-Output "summary  : $($result.Summary)" }
        Write-Output "result   : $(if ($result.Ok) { 'OK' } else { 'FAILED' })"
        if ($result.Errors.Count -gt 0) {
            Write-Output ''
            Write-Output 'ERRORS'
            $result.Errors | ForEach-Object {
                $loc = if ($_.name) { " @$($_.name)" } else { '' }
                Write-Output "  [$($_.type)]$loc $($_.info)"
            }
        }
        if ($result.Warnings.Count -gt 0) {
            Write-Output ''
            Write-Output 'WARNINGS'
            $result.Warnings | ForEach-Object { Write-Output "  [$($_.type)] $($_.info)" }
        }
        if ($Out) { $result | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $Out -Encoding utf8 }
        if (-not $result.Ok) { exit 4 }
    }

    'logic' {
        switch ($SubCommand) {
            'tree' {
                $target = if ($Plc) { $Plc } else { (Get-IfaPlcList)[0].sName }
                $tree = Get-IfaProgramTree -Plc $target
                $walk = { param($nodes, $indent) foreach ($n in @($nodes)) {
                        Write-Output ("{0}{1,-34} {2,-26} {3}" -f $indent, $n.name, $n.type, $n.identity)
                        if ($n.children) { & $walk $n.children ("$indent  ") }
                    } }
                & $walk $tree ''
                Write-Output ''
                Write-Output "tasks:"
                Get-IfaTasks -Plc $target | ForEach-Object {
                    $pouNames = (@($_.pous) | ForEach-Object { $_.pouName }) -join ','
                    Write-Output ("  {0,-20} priority={1} pous=[{2}]" -f $_.name, $_.priority, $pouNames)
                }
            }
            'pou' {
                if (-not $Plc -or -not $Node) { throw 'logic pou needs -Plc and -Node' }
                Write-Json (Get-IfaProgramUnit -Plc $Plc -Node (Resolve-IfaLogicNode -Plc $Plc -Node $Node))
            }
            'read' {
                if (-not $Plc -or -not $Node) { throw 'logic read needs -Plc and -Node' }
                $nodeId = Resolve-IfaLogicNode -Plc $Plc -Node $Node
                $source = Get-IfaProgramText -Plc $Plc -Node $nodeId -WithRelated:$WithRelated
                if ($Out) { $source | Set-Content -LiteralPath $Out -Encoding utf8; Write-Output "wrote $Out" }
                else { Write-Output $source }
            }
            'new' {
                if (-not $Plc -or -not $Name) { throw 'logic new needs -Plc and -Name' }
                $body = ''
                if ($File) { $body = Get-Content -LiteralPath $File -Raw }
                elseif ($Text) { $body = $Text }
                $vars = @()
                if ($Spec) { $vars = @(Get-Content -LiteralPath $Spec -Raw | ConvertFrom-Json) }
                $kind = if ($Argument) { $Argument.ToUpperInvariant() } else { 'PRG' }
                Write-Json (New-IfaProgramUnit -Plc $Plc -Name $Name -Kind $kind -Body $body -Variables $vars)
            }
            'body' {
                if (-not $Plc -or -not $Node) { throw 'logic body needs -Plc and -Node' }
                $body = if ($File) { Get-Content -LiteralPath $File -Raw } elseif ($Text) { $Text } else { throw 'logic body needs -File or -Text' }
                $vars = $null
                if ($Spec) { $vars = @(Get-Content -LiteralPath $Spec -Raw | ConvertFrom-Json) }
                # Resolve here, not in the module: Get-IfaProgramUnit takes a guid and would
                # otherwise report a name as "not an ST POU".
                $nodeId = Resolve-IfaLogicNode -Plc $Plc -Node $Node
                Write-Json (Set-IfaProgramBody -Plc $Plc -Node $nodeId -Body $body -Variables $vars)
            }
            'import' {
                if (-not $Plc -or -not $Node) { throw 'logic import needs -Plc and -Node' }
                $text = if ($File) { Get-Content -LiteralPath $File -Raw } elseif ($Text) { $Text } else { throw 'logic import needs -File or -Text' }
                $nodeId = Resolve-IfaLogicNode -Plc $Plc -Node $Node
                try { Import-IfaStSource -Plc $Plc -Node $nodeId -Text $text | Out-Null }
                catch {
                    # 20016 comes back for any text iFA cannot parse as a whole ST object: both
                    # `import` and `doc-set` want a complete document, not a body fragment.
                    throw "$($_.Exception.Message)`n  hint: iFA wants a complete ST document (PROGRAM ... VAR ... Body ... EndBody ... END_PROGRAM),`n        not a bare statement. Get one with: ifa.ps1 logic read -Plc <plc> -Node $Node"
                }
                Write-Output "imported into $Node ($nodeId)"
            }
            'bulk' {
                if (-not $Plc) { throw 'logic bulk needs -Plc' }
                $items = @()
                if ($File) { $items = @($File) | ForEach-Object { Get-Content -LiteralPath $_ -Raw } }
                elseif ($JsonFile) { $items = @(Get-Content -LiteralPath $JsonFile -Raw | ConvertFrom-Json) }
                elseif ($Text) { $items = @($Text) }
                else { throw 'logic bulk needs -File (one or more .st) or -JsonFile (array of source strings)' }
                Write-Json (Import-IfaObjectText -Plc $Plc -Text $items -AttachTasks $AttachTask)
            }
            'attach' {
                if (-not $Plc -or -not $Name) { throw 'logic attach needs -Plc and -Name (PRG name)' }
                # AddPRGCallToEtherCATTask only knows EtherCAT tasks: on a standard project it
                # answers 20032 查找EtherCATTask失败. Fall back to rewriting the task's POU list
                # (existing POUs + this one), which is what "attach" means to the user.
                try {
                    Write-Json (Add-IfaPouToTask -Plc $Plc -Prg $Name)
                }
                catch {
                    $taskName = if ($Argument) { $Argument } else { @(Get-IfaTasks -Plc $Plc)[0].name }
                    $task = @(Get-IfaTasks -Plc $Plc) | Where-Object { $_.name -eq $taskName }
                    if (-not $task) { throw $_ }
                    $pous = @(@($task.pous | ForEach-Object { $_.pouName }) + $Name) | Where-Object { $_ } | Select-Object -Unique
                    Write-Warning "no EtherCAT task in this project; attached '$Name' to task '$taskName' instead (pous: $($pous -join ', '))"
                    Write-Json (Set-IfaTask -Plc $Plc -Name $taskName -Pous $pous)
                }
            }
            'task-set' {
                if (-not $Plc) { throw 'logic task-set needs -Plc' }
                $pous = @()
                if ($Spec) { $pous = @(Get-Content -LiteralPath $Spec -Raw | ConvertFrom-Json) }
                elseif ($Name) { $pous = @($Name -split '[,\s]+' | Where-Object { $_ }) }
                else { throw 'logic task-set needs -Spec <json array of POU names> or -Name <comma separated names>' }
                $taskName = if ($Argument) { $Argument } else { 'MainTask' }
                # This *replaces* the POU list (there is no UpdateTask RPC), and silently dropping
                # the other POUs makes the next compile fail with "请为任务添加POU". Say so.
                $before = @((@(Get-IfaTasks -Plc $Plc) | Where-Object { $_.name -eq $taskName }).pous | ForEach-Object { $_.pouName })
                if ($before.Count -and (Compare-Object $before $pous)) {
                    Write-Warning "task-set replaces the POU list of '$taskName': [$($before -join ', ')] -> [$($pous -join ', ')]"
                }
                Write-Json (Set-IfaTask -Plc $Plc -Name $taskName -Pous $pous)
            }
            'fun' {
                if (-not $Plc -or -not $Name) { throw 'logic fun needs -Plc and -Name' }
                $b = if ($File) { Get-Content -LiteralPath $File -Raw } elseif ($Text) { $Text } else { '' }
                $v = if ($Spec) { @(Get-Content -LiteralPath $Spec -Raw | ConvertFrom-Json) } else { @() }
                Write-Json (New-IfaProgramUnit -Plc $Plc -Name $Name -Kind FUN -ReturnType $ReturnType -Body $b -Variables $v)
            }
            'method' {
                if (-not $Plc -or -not $Parent -or -not $Name) { throw 'logic method needs -Plc, -Parent (FB node) and -Name' }
                $b = if ($File) { Get-Content -LiteralPath $File -Raw } elseif ($Text) { $Text } else { '' }
                $v = if ($Spec) { @(Get-Content -LiteralPath $Spec -Raw | ConvertFrom-Json) } else { @() }
                $parentId = Resolve-IfaLogicNode -Plc $Plc -Node $Parent
                Write-Json (New-IfaMethod -Plc $Plc -Parent $parentId -Name $Name -ReturnType $ReturnType -Access $Access -Body $b -Variables $v)
            }
            'action' {
                if (-not $Plc -or -not $Parent -or -not $Name) { throw 'logic action needs -Plc, -Parent and -Name' }
                $b = if ($File) { Get-Content -LiteralPath $File -Raw } elseif ($Text) { $Text } else { '' }
                $parentId = Resolve-IfaLogicNode -Plc $Plc -Node $Parent
                Write-Json (New-IfaAction -Plc $Plc -Parent $parentId -Name $Name -Body $b)
            }
            'dut' {
                if (-not $Plc -or -not $Name) { throw 'logic dut needs -Plc and -Name' }
                $t = if ($Argument) { $Argument } else { 'STRUCT' }
                $v = if ($Spec) { @(Get-Content -LiteralPath $Spec -Raw | ConvertFrom-Json) } else { @() }
                Write-Json (New-IfaDut -Plc $Plc -Name $Name -Type $t -Variables $v)
            }
            'dut-declare' {
                if (-not $Plc -or -not $Name -or -not $Argument) { throw 'logic dut-declare needs -Plc, -Name <dut> and -Argument <prg>' }
                Write-Output (Declare-IfaDutInPrg -Plc $Plc -Dut $Name -Prg $Argument)
            }
            'doc-get' {
                if (-not $Plc -or -not $Node) { throw 'logic doc-get needs -Plc and -Node' }
                $nodeId = Resolve-IfaLogicNode -Plc $Plc -Node $Node
                $text = Get-IfaNodeDocument -Plc $Plc -Node $nodeId
                if ($Out) { $text | Set-Content -LiteralPath $Out -Encoding utf8; Write-Output "wrote $Out" } else { Write-Output $text }
            }
            'doc-set' {
                if (-not $Plc -or -not $Node) { throw 'logic doc-set needs -Plc and -Node' }
                $text = if ($File) { Get-Content -LiteralPath $File -Raw } elseif ($Text) { $Text } else { throw 'logic doc-set needs -File or -Text' }
                $nodeId = Resolve-IfaLogicNode -Plc $Plc -Node $Node
                try { Set-IfaNodeDocument -Plc $Plc -Node $nodeId -Text $text -Format $Format | Out-Null }
                catch {
                    throw "$($_.Exception.Message)`n  hint: the node document is the *whole* ST object, not free text or a body fragment.`n        Round-trip it: ifa.ps1 logic doc-get -Plc <plc> -Node $Node -Out doc.st, edit that, then -File doc.st"
                }
                Write-Output "document of $Node ($nodeId) updated (format=$Format)"
            }
            'libs' { Write-Json @(Get-IfaUserLibraries) }
            'gv-get' {
                if (-not $Plc -or -not $Node) { throw 'logic gv-get needs -Plc and -Node' }
                Write-Json (Get-IfaGlobalVarsTable -Plc $Plc -Node (Resolve-IfaLogicNode -Plc $Plc -Node $Node))
            }
            'gv-set' {
                if (-not $Plc -or -not $Node -or -not $Spec) { throw 'logic gv-set needs -Plc, -Node and -Spec (json array of variables)' }
                $vars = @(Get-Content -LiteralPath $Spec -Raw | ConvertFrom-Json)
                Write-Json (Set-IfaGlobalVarsTable -Plc $Plc -Node (Resolve-IfaLogicNode -Plc $Plc -Node $Node) -Variables $vars)
            }
            'group' {
                if (-not $Plc -or -not $Name) { throw 'logic group needs -Plc and -Name' }
                Write-Output (New-IfaProgramGroup -Plc $Plc -Name $Name)
            }
            'delete' {
                if (-not $Plc -or -not $Node) { throw 'logic delete needs -Plc and -Node (POU, folder or variable table; name or guid)' }
                $nodeId = Resolve-IfaLogicNode -Plc $Plc -Node $Node
                Write-Json (Remove-IfaLogicNode -Plc $Plc -Node $nodeId)
                # A task that still calls the deleted POU makes the next compile fail with
                # "没有定义标识符'<pou>'" - which reads like a broken program, not like a leftover
                # reference. Detach it here instead of leaving that trap behind.
                foreach ($t in @(Get-IfaTasks -Plc $Plc)) {
                    $names = @($t.pous | ForEach-Object { $_.pouName })
                    if ($names -contains $Node) {
                        $kept = @($names | Where-Object { $_ -ne $Node })
                        Set-IfaTask -Plc $Plc -Name $t.name -Pous $kept | Out-Null
                        Write-Warning "task '$($t.name)' called the deleted POU '$Node' - removed it from the task (pous: $($kept -join ', '))"
                    }
                }
            }
            # ---------------------------------------------------------------- P3 data types (T1)
            'type-get' {
                if (-not $Plc -or -not $Kind -or -not $Name) { throw 'logic type-get needs -Plc, -Kind <alias|enum|union|struct> and -Name' }
                Write-Json (Get-IfaType -Plc $Plc -Kind $Kind -Node $Name)
            }
            'type-create' {
                if (-not $Plc -or -not $Kind -or -not $Name) { throw 'logic type-create needs -Plc, -Kind <alias|enum|union|struct> and -Name [-Spec <json>]' }
                # NOT $spec: that is the [string]$Spec parameter (names are case-insensitive), and
                # assigning an object to it stringifies the payload - which the JSON parser then
                # rejects with "Expected an object".
                $specObj = if ($Spec) { Get-Content -LiteralPath $Spec -Raw | ConvertFrom-Json } else { $null }
                Write-Json (New-IfaType -Plc $Plc -Kind $Kind -Name $Name -Spec $specObj)
            }
            'type-update' {
                if (-not $Plc -or -not $Kind -or -not $Name -or -not $Spec) { throw 'logic type-update needs -Plc, -Kind, -Name and -Spec <json file>' }
                $specObj = Get-Content -LiteralPath $Spec -Raw | ConvertFrom-Json
                Write-Json (Set-IfaType -Plc $Plc -Kind $Kind -Node $Name -Spec $specObj)
            }
            # ---------------------------------------------------------------- P3 POU variants (T2)
            'pou-new' {
                if (-not $Plc -or -not $Name) { throw 'logic pou-new needs -Plc and -Name [and -Argument PRG|FB|FUN]' }
                Write-Json (New-IfaPouByName -Plc $Plc -Name $Name -PouType "$Argument")
            }
            'pou-replace' {
                if (-not $Plc -or -not $Node -or -not $Variable) { throw 'logic pou-replace needs -Plc, -Node <prg>, -Variable <name> [-Format <type>] [-Text <st>]' }
                Write-Json (Set-IfaPouReplace -Plc $Plc -Prg $Node -Variable $Variable -VarType "$Format" -Text "$Text")
            }
            'method-get' { if (-not $Plc -or -not $Node) { throw 'logic method-get needs -Plc and -Node' }; Write-Json (Get-IfaMethodOrAction -Kind method -Plc $Plc -Node $Node) }
            'action-get' { if (-not $Plc -or -not $Node) { throw 'logic action-get needs -Plc and -Node' }; Write-Json (Get-IfaMethodOrAction -Kind action -Plc $Plc -Node $Node) }
            'method-set' { if (-not $Plc -or -not $Node -or -not $Spec) { throw 'logic method-set needs -Plc, -Node and -Spec <json file>' }; Write-Json (Set-IfaMethodOrAction -Kind method -Plc $Plc -Node $Node -Spec (Get-Content -LiteralPath $Spec -Raw | ConvertFrom-Json)) }
            'action-set' { if (-not $Plc -or -not $Node -or -not $Spec) { throw 'logic action-set needs -Plc, -Node and -Spec <json file>' }; Write-Json (Set-IfaMethodOrAction -Kind action -Plc $Plc -Node $Node -Spec (Get-Content -LiteralPath $Spec -Raw | ConvertFrom-Json)) }
            'gvl-create' {
                if (-not $Plc -or -not $Name) { throw 'logic gvl-create needs -Plc and -Name [-Spec <json>]' }
                $specObj = if ($Spec) { Get-Content -LiteralPath $Spec -Raw | ConvertFrom-Json } else { $null }
                Write-Json (New-IfaGlobalVarsTable -Plc $Plc -Name $Name -Spec $specObj)
            }
            'node-doc-upload' {
                if (-not $Plc -or -not $Name) { throw 'logic node-doc-upload needs -Plc and -Name [and -Text <st>] [-Parent <nodeId>] [-Format ST|XML|BIN|JSON]' }
                # $docText, not $text: `$Text` is a [string] parameter and the two names collide.
                $docText = if ($File) { Get-Content -LiteralPath $File -Raw } elseif ($Text) { $Text } else { '' }
                Write-Json (Send-IfaNodeDocument -Plc $Plc -Name $Name -Text $docText -Extension "$Format" -ParentNodeId "$Parent")
            }
            # ---------------------------------------------------------------- P3 reads (T3)
            'device' {
                if (-not $Name -and -not $Id) { throw 'logic device needs -Name <plcName> or -Id <deviceId>' }
                Write-Json (Get-IfaLogicDevice -Id $Id -Name $Name)
            }
            'device-id' { if (-not $Name) { throw 'logic device-id needs -Name <plcName>' }; Write-Output (Get-IfaLogicDeviceIdByName -Name $Name) }
            'children' { if (-not $Plc) { throw 'logic children needs -Plc [-Parent <nodeId>]' }; Write-Json (Get-IfaLogicChildrenNodes -Plc $Plc -ParentNodeId "$Parent") }
            'hardware-nodes' { if (-not $Plc) { throw 'logic hardware-nodes needs -Plc' }; Write-Json (Get-IfaHardwareNodes -Plc $Plc) }
            # ---------------------------------------------------------------- P3 libraries + modules (T4)
            'lib-install' {
                if (-not $File) { throw 'logic lib-install needs -File <library archive>' }
                Write-Json (Install-IfaUserLibrary -Path $File -NoVerify:$NoVerify)
            }
            'lib-uninstall' {
                if (-not $Name) { throw 'logic lib-uninstall needs -Name <library> [-Format <version>]' }
                Write-Json (Uninstall-IfaUserLibrary -Name $Name -Version "$Format")
            }
            'module-info' { if (-not $Plc -or -not $Node) { throw 'logic module-info needs -Plc and -Node' }; Write-Json (Get-IfaModuleInfo -Plc $Plc -Node $Node) }
            'module-add' {
                if (-not $Plc -or -not $Name) { throw 'logic module-add needs -Plc and -Name [-Spec <json>] [-Parent <nodeId>]' }
                $specObj = if ($Spec) { Get-Content -LiteralPath $Spec -Raw | ConvertFrom-Json } else { $null }
                Write-Json (New-IfaModuleInfo -Plc $Plc -Name $Name -Spec $specObj -ParentNodeId "$Parent")
            }
            'module-delete' {
                if (-not $Plc -or -not $Node) { throw 'logic module-delete needs -Plc and -Node' }
                if (-not $Force) { throw 'logic module-delete removes a hardware node; take a snapshot and re-run with -Force' }
                Write-Json (Remove-IfaHardwareModules -Plc $Plc -Node $Node)
            }
            # ---------------------------------------------------------------- P3 PLCopen XML channel (T5)
            'xml-tree' { if (-not $Plc) { throw 'logic xml-tree needs -Plc [-WithRelated for the hierarchical form]' }; Write-Json (Get-IfaOpenXmlNodeItems -Plc $Plc -Hier:$WithRelated) }
            'xml-node-export' {
                if (-not $Plc -or -not $Node -or -not $Out) { throw 'logic xml-node-export needs -Plc, -Node and -Out <file>' }
                Write-Json (Get-IfaNodeItemFile -Plc $Plc -Node $Node -Path $Out)
            }
            'xml-node-import' {
                if (-not $Plc -or -not $Node -or -not $File) { throw 'logic xml-node-import needs -Plc, -Node and -File' }
                Write-Json (Send-IfaNodeItemFile -Plc $Plc -Node $Node -Path $File)
            }
            'node-xml' { if (-not $Plc -or -not $Node) { throw 'logic node-xml needs -Plc and -Node [-Out <file>]' }; $xml = Get-IfaNodeXml -Plc $Plc -Node $Node; if ($Out) { $xml | Set-Content -LiteralPath $Out -Encoding utf8; Write-Output "wrote $Out" } else { Write-Output $xml } }
            'node-xml-set' {
                if (-not $Plc -or -not $Node) { throw 'logic node-xml-set needs -Plc, -Node and -File (or -Text)' }
                $docText = if ($File) { Get-Content -LiteralPath $File -Raw } elseif ($Text) { $Text } else { throw 'logic node-xml-set needs -File or -Text' }
                Write-Json (Send-IfaNodeXml -Plc $Plc -Node $Node -Xml $docText)
            }
            'plc-xml-set' {
                if (-not $Plc) { throw 'logic plc-xml-set needs -Plc and -File (or -Text)' }
                $docText = if ($File) { Get-Content -LiteralPath $File -Raw } elseif ($Text) { $Text } else { throw 'logic plc-xml-set needs -File or -Text' }
                Write-Json (Send-IfaPlcXml -Plc $Plc -Xml $docText)
            }
            'st-export' {
                if (-not $Plc -or -not $Node) { throw 'logic st-export needs -Plc and -Node [-WithRelated] [-Out <file>]' }
                $src = Export-IfaStSource -Plc $Plc -Node $Node -WithRelated:$WithRelated
                if ($Out) { $src | Set-Content -LiteralPath $Out -Encoding utf8; Write-Output "wrote $Out" } else { Write-Output $src }
            }
            # ---------------------------------------------------------------- P3 hardware binding (T6, needs real hardware)
            'bind-io' { Write-Json (Register-IfaHardwareBinding -Kind io -Plc $Plc -Model $Model -Name $Node -Variable $Variable) }
            'axis-bind' { Write-Json (Register-IfaHardwareBinding -Kind axis -Plc $Plc -Name $Name -Model $Model -Type "$Argument" -Variable $Variable) }
            'mc-power-bind' { Write-Json (Register-IfaHardwareBinding -Kind mcpowers -Plc $Plc -Name $Name -Model $Model -Variable $Variable) }
            default { throw "logic needs one of: tree, pou, read, new, body, import, bulk, fun, method, action, dut, dut-declare, doc-get, doc-set, libs, attach, task-set, gv-get, gv-set, group, delete, type-get, type-create, type-update, pou-new, pou-replace, method-get, method-set, action-get, action-set, gvl-create, node-doc-upload, device, device-id, children, hardware-nodes, lib-install, lib-uninstall, module-info, module-add, module-delete, xml-tree, xml-node-export, xml-node-import, node-xml, node-xml-set, plc-xml-set, st-export, bind-io, axis-bind, mc-power-bind" }
        }
    }

    'hmi' {
        switch ($SubCommand) {
            'nodes' {
                $target = if ($Hmi) { $Hmi } else { (Get-IfaHmiList)[0].sName }
                # GetExportNodeItems is the full tree (设备组态 excluded); the older
                # GetAllVarTableNodes call only ever returned the variable tables.
                $d = Resolve-IfaHmi -Hmi $target
                $resp = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/GetExportNodeItems' `
                    -Body @{ deviceId = $d.sDeviceId } -TimeoutSec 60
                Assert-IfaOk -Result $resp -What 'Read HMI node tree' | Out-Null
                $nodes = @($resp.Data.data)
                $walk = { param($nodes, $indent) foreach ($n in @($nodes)) {
                        Write-Output ("{0}{1,-28} type={2,-5} {3}" -f $indent, $n.name, $n.type, $n.identity)
                        if ($n.children) { & $walk $n.children ("$indent  ") }
                    } }
                & $walk $nodes ''
            }
            'var-add' {
                if (-not $Name) { throw 'hmi var-add needs -Name' }
                $target = if ($Hmi) { $Hmi } else { (Get-IfaHmiList)[0].sName }
                $tableNode = if ($Node) { @{ identity = $Node } } else { Find-IfaHmiNode -Hmi $target -Name '默认变量表' }
                Write-Json (New-IfaHmiVariable -Hmi $target -Table $tableNode.identity -Name $Name -DataType $DeviceType -Description "$Note" -InitialValue "$Text")
            }
            'vars' {
                $target = if ($Hmi) { $Hmi } else { (Get-IfaHmiList)[0].sName }
                $tableNode = if ($Node) { @{ identity = $Node } } else { Find-IfaHmiNode -Hmi $target -Name '默认变量表' }
                Write-Json @(Get-IfaHmiVariables -Hmi $target -Table $tableNode.identity)
            }
            'compile' {
                # The device-data check (数据核查) of an HMI runs through the same
                # DeviceSystem.Compile / GetCompileInfo pair as a PLC build.
                $target = if ($Hmi) { $Hmi } else { (Get-IfaHmiList)[0].sName }
                $d = Resolve-IfaHmi -Hmi $target
                # an HMI with verifier issues pops the same 编译 dialog as a PLC build
                $watch = Start-IfaPopupWatch
                try {
                    $r = Invoke-IfaCall -Method 'DeviceSystem.v1.IDeviceSystemService/Compile' `
                        -Body @{ deviceId = $d.sDeviceId } -TimeoutSec $TimeoutSec
                    Start-Sleep -Milliseconds 900
                    $info = (Invoke-IfaCall -Method 'DeviceSystem.v1.IDeviceSystemService/GetCompileInfo' -Body @{}).Data.data
                }
                finally { if ($watch) { Stop-IfaPopupWatch } }
                $bad = @($info | Where-Object { $_.type -ne 'INFO' })
                Write-Output "HMI   : $($d.sName)"
                Write-Output "result: $(if ($bad.Count -eq 0) { 'OK' } else { 'FAILED' })"
                Write-Output "issues: $($bad.Count)"
                foreach ($i in $bad) { Write-Output ("  [$($i.type)] $($i.name)  |  $($i.info)") }
                if ($bad.Count -gt 0) { exit 8 }
            }
            'page-export' {
                if (-not $Name -or -not $Out) { throw 'hmi page-export needs -Name (page) and -Out (folder)' }
                $target = if ($Hmi) { $Hmi } else { (Get-IfaHmiList)[0].sName }
                $d = Resolve-IfaHmi -Hmi $target
                $r = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/ExportGraphPage' `
                    -Body @{ deviceId = $d.sDeviceId; name = $Name; folderPath = $Out } -TimeoutSec 300
                Assert-IfaOk -Result $r -What "Export page $Name" | Out-Null
                Write-Output "exported '$Name' to $Out"
            }
            'page-shot' {
                <#
                    A page as a PNG. There is no screenshot route (the API cannot select a page in the
                    IDE, and the IDE is another, elevated process), so this exports the page file and
                    redraws it: background, every element box with its text, fill colour and type, plus
                    a footer that says it is a redraw rather than a screenshot.

                      hmi page-shot -Name 主画面 -Out .\主画面.png [-Scale 1.5]
                      hmi page-shots -Out .\pages            # every page of every HMI
                #>
                $scaleValue = if ($Scale -gt 0) { $Scale } else { 1.0 }
                if (-not $Name -or -not $Out) { throw 'hmi page-shot needs -Name <page> and -Out <file.png>' }
                    $target = if ($Hmi) { $Hmi } else { (Get-IfaHmiList)[0].sName }
                    $result = Export-IfaPageImages -OutDir (Split-Path -Parent $Out) -Hmi $target -Scale $scaleValue -KeepExports:$false
                    $hit = @($result.Images | Where-Object { $_.page -eq $Name }) | Select-Object -First 1
                    if (-not $hit) {
                        $why = if (@($result.Failures).Count) { ($result.Failures -join '; ') } else { "no page named '$Name' in $target" }
                        throw "page-shot failed: $why"
                    }
                    # Export-IfaPageImages names the file after HMI + page; move it to what the caller asked for
                    if ($hit.path -ne $Out) {
                        if (Test-Path -LiteralPath $Out) { Remove-Item -LiteralPath $Out -Force }
                        Move-Item -LiteralPath $hit.path -Destination $Out -Force
                    }
                    $info = [System.Drawing.Bitmap]::new((Resolve-Path -LiteralPath $Out).Path)
                    try {
                        Write-Output "page    : $Name ($target)"
                        Write-Output ("image   : {0}  {1}x{2}px  {3:N0} bytes" -f $Out, $info.Width, $info.Height, (Get-Item -LiteralPath $Out).Length)
                        Write-Output ("elements: {0}" -f $hit.elements)
                    }
                    finally { $info.Dispose() }
            }
            'page-shots' {
                <# Every page of every HMI (or of one -Hmi) as a PNG. See 'page-shot' below. #>
                if (-not $Out) { throw 'hmi page-shots needs -Out <folder> [-Hmi <name>] [-Scale n]' }
                $scaleValue = if ($Scale -gt 0) { $Scale } else { 1.0 }
                $result = Export-IfaPageImages -OutDir $Out -Hmi "$Hmi" -Scale $scaleValue
                Write-Output ("pages   : {0} image(s) in {1}" -f @($result.Images).Count, $Out)
                foreach ($i in @($result.Images)) {
                    Write-Output ("  {0,-16} {1}x{2}  {3} 个元素  {4}" -f $i.page, $i.width, $i.height, $i.elements, (Split-Path -Leaf $i.path))
                }
                foreach ($f in @($result.Failures)) { Write-Warning $f }
                if (-not @($result.Images).Count) { exit 5 }
            }
            'page-import' {
                # -Out used to be required here by mistake while the message said it was unused,
                # so the documented `hmi page-import -Hmi X -File <folder>` always failed.
                if (-not $File) { throw 'hmi page-import needs -File <page folder>; pass -Node for the parent page node (optional)' }
                # `page-export -Out <dir>` writes <dir>\<page>\..., while `page-build -Out <dir>`
                # writes the page content straight into <dir>. Accept both: descend into the only
                # page folder when the caller pointed at its parent.
                $src = $File
                $looksLikePage = { param($p) (Test-Path -LiteralPath (Join-Path $p 'page')) -or (Test-Path -LiteralPath (Join-Path $p 'common')) }
                if (-not (& $looksLikePage $src)) {
                    $subs = @(Get-ChildItem -LiteralPath $src -Directory -ErrorAction SilentlyContinue |
                        Where-Object { & $looksLikePage $_.FullName })
                    if ($subs.Count -eq 1) {
                        Write-Output "note: -File points at a parent folder; importing the page folder '$($subs[0].Name)'"
                        $src = $subs[0].FullName
                    }
                    elseif ($subs.Count -gt 1) {
                        throw "hmi page-import: '$File' contains $($subs.Count) page folders ($(($subs | ForEach-Object Name) -join ', ')); point -File at the one you want."
                    }
                }
                $target = if ($Hmi) { $Hmi } else { (Get-IfaHmiList)[0].sName }
                $d = Resolve-IfaHmi -Hmi $target
                $parent = if ($Node) { $Node } else { (Find-IfaHmiNode -Hmi $target -Name '画面').identity }
                try {
                    $r = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/ImportGraphPage' `
                        -Body @{ deviceId = $d.sDeviceId; parentId = $parent; filePath = $src } -TimeoutSec 300
                    Assert-IfaOk -Result $r -What "Import page from $src" | Out-Null
                }
                catch {
                    $msg = "$($_.Exception.Message)"
                    if ($msg -match '30009') {
                        throw "$msg`n  hint: 30009 means the folder is not a page folder - it must contain the files 'page' and 'common'`n        (that is what 'hmi page-export -Out <dir>' produces *inside* <dir>\<page>\)."
                    }
                    if ($msg -match '30014') {
                        throw "$msg`n  hint: 30014 means a page with this name is already in the HMI. Rename or delete that page in the IDE, or import into a project that does not have it."
                    }
                    throw
                }
                Write-Output "imported the page folder into $($d.sName) (parent $parent)"
            }
            'node-export' {
                <#
                    The node-data channel. On a *page* node it writes

                      <Out>                metadata (name + identity, one JSON file)
                      <Out>-Graph\<name>\  the page content: page / events / common / ...

                    which is the only way to read a page that already exists in the
                    project. `page-export` (ExportGraphPage) is the alternative and
                    writes the same content but no metadata.
                #>
                if (-not $Node -or -not $Out) { throw 'hmi node-export needs -Node (page name or guid) and -Out (file path)' }
                $target = if ($Hmi) { $Hmi } else { (Get-IfaHmiList)[0].sName }
                $d = Resolve-IfaHmi -Hmi $target
                $nodeId = if ($Node -match '^[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$') { $Node } else { (Find-IfaHmiNode -Hmi $target -Name $Node).identity }
                $r = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/ExportNodeDataToFile' `
                    -Body @{ deviceId = $d.sDeviceId; nodeId = $nodeId; filePath = $Out } -TimeoutSec 300
                Assert-IfaOk -Result $r -What "Export node $Node" | Out-Null
                Write-Output "exported node '$Node' ($nodeId) to $Out"
            }
            'node-import' {
                if (-not $Node -or -not $File) { throw 'hmi node-import needs -Node (page name or guid) and -File (an exported node-data file)' }
                $target = if ($Hmi) { $Hmi } else { (Get-IfaHmiList)[0].sName }
                $d = Resolve-IfaHmi -Hmi $target
                $nodeId = if ($Node -match '^[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$') { $Node } else { (Find-IfaHmiNode -Hmi $target -Name $Node).identity }
                $r = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/ImportNodeDataFromFile' `
                    -Body @{ deviceId = $d.sDeviceId; nodeId = $nodeId; filePath = $File } -TimeoutSec 300
                Assert-IfaOk -Result $r -What "Import node data into $Node" | Out-Null
                Write-Output "imported $File into node '$Node' ($nodeId)"
            }
            'page-new' {
                <#
                    Create a page the way the IDE's 新建画面 does, and - with -File -
                    fill it with the content of a generated page folder in the same
                    step.

                    This is the only route to a valid 运行配置\常规\起始画面: CreateGraph
                    initialises the run configuration and points the start page at the
                    page it just created. ImportGraphPage (page-import) does NOT - a page
                    brought in that way leaves the start page empty and the HMI data
                    check fails with "起始画面为空".

                    Consequences worth knowing:
                      * the first page created on a device must therefore carry the name
                        you want the start page to have - there is no rename RPC;
                      * the run configuration is only auto-initialised once per device.
                        Delete that page and CreateGraph will not set it again; from
                        then on only the IDE can.
                #>
                if (-not $Name) { throw 'hmi page-new needs -Name (the page to create)' }
                if ($Blank -and -not $File) {
                    # Built-in empty screen: the page generator no longer needs a page
                    # exported from a project to bootstrap from.
                    $File = Join-Path $PSScriptRoot '..\skills\ifa-openapi\assets\blank-page'
                    if (-not (Test-Path -LiteralPath $File)) { throw "built-in blank page missing: $File" }
                }
                if ($Spec -and -not $File) {
                    $specObj = Get-Content -LiteralPath $Spec -Raw | ConvertFrom-Json -AsHashtable
                    if (-not $specObj['name']) { $specObj['name'] = $Name }
                    $tmp = Join-Path (Get-IfaStateRoot) ('page-spec-' + [guid]::NewGuid().ToString('n').Substring(0, 8))
                    $built = New-IfaPageFolder -Spec $specObj -OutDir $tmp
                    $File = $tmp
                    Write-Output "built '$($built.Name)' from $Spec : $($built.Elements) element(s), $($built.Events) event(s)"
                }
                $target = if ($Hmi) { $Hmi } else { (Get-IfaHmiList)[0].sName }
                $d = Resolve-IfaHmi -Hmi $target
                # NOT $group / $parent / $out: those names collide (case-insensitively)
                # with the [string] parameters $Group / $Parent / $Out and get
                # stringified. See references/10-known-limitations.md 10.9.2.
                $graphGroup = Find-IfaHmiNode -Hmi $target -Name '画面'
                $r = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/CreateGraph' `
                    -Body @{ deviceId = $d.sDeviceId; parentId = $graphGroup.identity; name = $Name } -TimeoutSec 300
                Assert-IfaOk -Result $r -What "Create page $Name" | Out-Null
                $pageNode = $r.Data.data
                Write-Output "created page '$Name' ($pageNode)"

                if ($File) {
                    if (-not (Test-Path -LiteralPath (Join-Path $File 'page'))) { throw "$File is not a page folder (no 'page' file)" }
                    $tmp = Join-Path (Get-IfaStateRoot) ('page-new-' + [guid]::NewGuid().ToString('n').Substring(0, 8))
                    New-Item -ItemType Directory -Force -Path $tmp | Out-Null
                    $meta = Join-Path $tmp $Name
                    $e = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/ExportNodeDataToFile' `
                        -Body @{ deviceId = $d.sDeviceId; nodeId = $pageNode; filePath = $meta } -TimeoutSec 300
                    Assert-IfaOk -Result $e -What 'Export the new page node' | Out-Null

                    $graphDir = Join-Path $tmp "$Name-Graph\$Name"
                    # Remember the page identity iFA just handed out. CreateGraph
                    # points 运行配置\常规\起始画面 at this id, and the only way to
                    # keep that working is for the page to still answer to it after
                    # the content import - otherwise the runtime logs
                    # "FindPageGroupByPageId: Not found group by page id: <n>" and the
                    # simulation shows an empty screen.
                    $freshPage = Join-Path $graphDir 'page'
                    $fresh = Get-Content -LiteralPath $freshPage -Raw | ConvertFrom-Json -AsHashtable
                    $fk = @($fresh['k'])
                    $freshId = $fresh['v']['a']["$([array]::IndexOf($fk, 'Id') + 1)"]

                    Copy-Item -Path (Join-Path $File '*') -Destination $graphDir -Recurse -Force
                    # iFA keys the incoming page on the Name inside `page`, so it has to
                    # match the node we are importing into - otherwise it adds a second
                    # page instead of filling this one.
                    $pageFile = Join-Path $graphDir 'page'
                    $pj = Get-Content -LiteralPath $pageFile -Raw | ConvertFrom-Json -AsHashtable
                    $pk = @($pj['k'])
                    $iName = [array]::IndexOf($pk, 'Name')
                    if ($iName -ge 0) { $pj['v']['a']["$($iName + 1)"] = $Name }
                    if ($null -ne $freshId) {
                        foreach ($prop in 'Id', 'id') {
                            $idx = [array]::IndexOf($pk, $prop)
                            if ($idx -ge 0) { $pj['v']['a']["$($idx + 1)"] = $freshId }
                        }
                    }
                    ($pj | ConvertTo-Json -Depth 100 -Compress) | Set-Content -LiteralPath $pageFile -NoNewline -Encoding utf8
                    $i = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/ImportNodeDataFromFile' `
                        -Body @{ deviceId = $d.sDeviceId; nodeId = $pageNode; filePath = $meta } -TimeoutSec 300
                    Assert-IfaOk -Result $i -What "Fill page $Name from $File" | Out-Null
                    Write-Output "filled '$Name' from $File ($(@($pj['v']['d']).Count) element(s), page Id kept at $freshId)"
                }
                Write-Warning @'
The run configuration still points at the page id CreateGraph handed out, and filling the page just
re-created it with a new id, so the HMI SIMULATION will open a blank screen even though the data
check passes. Set the start page once in the IDE - right-click the page node -> 设为起始画面, or
运行配置 -> 常规 -> 起始画面 - and the simulation works. No OpenAPI call can write that field.
'@
            }
            # ---------------------------------------------------------- 12.5 alarms
            'alarms' {
                $target = if ($Hmi) { $Hmi } else { (Get-IfaHmiList)[0].sName }
                $d = Resolve-IfaHmi -Hmi $target
                $V = 'OpenApiView.v1.IViewDeviceProtoService'
                # NOT $out - that would collide with the [string]$Out parameter
                # (PowerShell variable names are case-insensitive).
                $summary = [ordered]@{}
                foreach ($m in 'GetAllAlarmGroups', 'GetAllAlarmLevels', 'GetDiscreteAlarms', 'GetAnalogAlarms') {
                    $r = Invoke-IfaCall -Method "$V/$m" -Body @{ deviceId = $d.sDeviceId } -TimeoutSec 60
                    # Wrap the whole if-expression: an unrolled single item would otherwise
                    # collapse to an object and an empty list to $null.
                    $summary[$m] = @(if (Test-IfaBusinessOk -Result $r) { $r.Data.data } else { @() })
                }
                Write-Json $summary
            }
            'alarm-group-add' {
                if (-not $Name) { throw 'hmi alarm-group-add needs -Name' }
                $target = if ($Hmi) { $Hmi } else { (Get-IfaHmiList)[0].sName }
                $d = Resolve-IfaHmi -Hmi $target
                $V = 'OpenApiView.v1.IViewDeviceProtoService'
                $r = Invoke-IfaCall -Method "$V/CreateAlarmGroups" `
                    -Body @{ deviceId = $d.sDeviceId; listAlarmGroup = @(@{ name = $Name; description = "$Note" }) } -TimeoutSec 120
                Assert-IfaOk -Result $r -What "Create alarm group '$Name'" | Out-Null
                if (-not $NoVerify) {
                    Assert-IfaItemPresent -Method "$V/GetAllAlarmGroups" -Body @{ deviceId = $d.sDeviceId } `
                        -Name $Name -What 'alarm group' | Out-Null
                }
                Write-Output "alarm group '$Name' created$(if (-not $NoVerify) { ' and read back' })"
            }
            'alarm-level-add' {
                if (-not $Name) { throw 'hmi alarm-level-add needs -Name' }
                $target = if ($Hmi) { $Hmi } else { (Get-IfaHmiList)[0].sName }
                $d = Resolve-IfaHmi -Hmi $target
                $V = 'OpenApiView.v1.IViewDeviceProtoService'
                # The nested colour objects are MANDATORY: a payload without them
                # terminated iFA.exe on 2026-09-15 (references/10-known-limitations.md).
                $payload = @{
                    name = $Name
                    displayName = $(if ($Text) { "$Text" } else { "$Name" })
                    level = $Level
                    record = ''
                    vanishModel = 0
                    activeColor = @{ backgroundColor = 'FF0000'; fontColor = 'FFFFFF'; isFlashing = $false }
                    recoverColor = @{ backgroundColor = '00FF00'; fontColor = '000000'; isFlashing = $false }
                    confirmColor = @{ backgroundColor = 'FFFF00'; fontColor = '000000'; isFlashing = $false }
                }
                $r = Invoke-IfaCall -Method "$V/CreateAlarmLevels" `
                    -Body @{ deviceId = $d.sDeviceId; listAlarmLevel = @($payload) } -TimeoutSec 120
                Assert-IfaOk -Result $r -What "Create alarm level '$Name'" | Out-Null
                if (-not $NoVerify) {
                    Assert-IfaItemPresent -Method "$V/GetAllAlarmLevels" -Body @{ deviceId = $d.sDeviceId } `
                        -Name $Name -What 'alarm level' | Out-Null
                }
                Write-Output "alarm level '$Name' (level $Level) created$(if (-not $NoVerify) { ' and read back' })"
            }
            'alarm-discrete-add' {
                if (-not $Name -or -not $Variable) { throw 'hmi alarm-discrete-add needs -Name (the alarm sort) and -Variable' }
                $target = if ($Hmi) { $Hmi } else { (Get-IfaHmiList)[0].sName }
                $d = Resolve-IfaHmi -Hmi $target
                $V = 'OpenApiView.v1.IViewDeviceProtoService'
                $payload = @{
                    type = 0; variable = $Variable; alarmSort = $Name
                    description = $(if ($Note) { "$Note" } else { "$Name" })
                    triggerBit = $TriggerBit; triggerMode = 0
                    alarmGroup = $(if ($Group) { "$Group" } else { '' })
                }
                $r = Invoke-IfaCall -Method "$V/CreateDiscreteAlarms" `
                    -Body @{ deviceId = $d.sDeviceId; listDiscreteAlarm = @($payload) } -TimeoutSec 120
                Assert-IfaOk -Result $r -What "Create discrete alarm '$Name'" | Out-Null
                if (-not $NoVerify) {
                    try {
                        Assert-IfaItemPresent -Method "$V/GetDiscreteAlarms" -Body @{ deviceId = $d.sDeviceId } -Name $Name `
                            -What 'discrete alarm' -Match { param($i) "$($i.name)" -eq $Name -or "$($i.alarmSort)" -eq $Name } | Out-Null
                    }
                    catch {
                        Write-Warning @'
iFA answered "成功" but the discrete alarm is NOT in the read-back list afterwards. This is a
server-side bug (references/10-known-limitations.md, probe run 2026-09-15), not a CLI problem:
the alarm will not appear on the HMI either. Create discrete alarms in the IDE until it is fixed,
or re-run with -NoVerify if you only wanted to see the server's answer.
'@
                        exit 5
                    }
                }
                Write-Output "discrete alarm '$Name' created and read back"
            }
            'alarm-analog-add' {
                if (-not $Name -or -not $Variable -or -not $LimitValue) { throw 'hmi alarm-analog-add needs -Name (the alarm sort), -Variable and -LimitValue' }
                $target = if ($Hmi) { $Hmi } else { (Get-IfaHmiList)[0].sName }
                $d = Resolve-IfaHmi -Hmi $target
                $V = 'OpenApiView.v1.IViewDeviceProtoService'
                $payload = @{
                    type = 0; variable = $Variable; alarmSort = $Name
                    description = $(if ($Note) { "$Note" } else { "$Name" })
                    limitValue = "$LimitValue"; valueIsConst = $true; triggerMode = 0
                    deadZoneMode = 0; deadZone = 0; delay = 0
                    alarmGroup = $(if ($Group) { "$Group" } else { '' })
                }
                $r = Invoke-IfaCall -Method "$V/CreateAnalogAlarms" `
                    -Body @{ deviceId = $d.sDeviceId; listAnalogAlarm = @($payload) } -TimeoutSec 120
                Assert-IfaOk -Result $r -What "Create analog alarm '$Name'" | Out-Null
                if (-not $NoVerify) {
                    try {
                        Assert-IfaItemPresent -Method "$V/GetAnalogAlarms" -Body @{ deviceId = $d.sDeviceId } -Name $Name `
                            -What 'analog alarm' -Match { param($i) "$($i.name)" -eq $Name -or "$($i.alarmSort)" -eq $Name } | Out-Null
                    }
                    catch {
                        Write-Warning 'iFA accepted the analog alarm but does not list it afterwards - known server bug, see references/10-known-limitations.md.'
                        exit 5
                    }
                }
                Write-Output "analog alarm '$Name' created and read back"
            }

            # --------------------------------------------------------- 12.6 records
            'records' {
                $target = if ($Hmi) { $Hmi } else { (Get-IfaHmiList)[0].sName }
                $d = Resolve-IfaHmi -Hmi $target
                Write-Json (Read-IfaList -Method 'GetAllRecords' -DeviceId $d.sDeviceId -What 'records')
            }
            'record-add' {
                if (-not $Name) { throw 'hmi record-add needs -Name' }
                $target = if ($Hmi) { $Hmi } else { (Get-IfaHmiList)[0].sName }
                $d = Resolve-IfaHmi -Hmi $target
                # RecordType 1/2 are accepted; RecordStrategy 0 is NOT - 1 is the value the
                # built-in 操作记录_1 uses. Learned the hard way, see reference 17.
                $payload = @{
                    name = $Name; type = $RecordType; location = 1
                    path = '/home/ino/inodata/historyData'; capacity = $Capacity; capacityUnit = 0
                    strategy = $Strategy; fillingAmount = -1; autoActivation = $true; restartStrategy = 1
                    eventId = ''; description = "$Note"
                }
                $r = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/CreateRecords' `
                    -Body @{ deviceId = $d.sDeviceId; listRecord = @($payload) } -TimeoutSec 120
                Assert-IfaOk -Result $r -What "Create record '$Name'" | Out-Null
                if (-not $NoVerify) {
                    Assert-IfaItemPresent -Method 'OpenApiView.v1.IViewDeviceProtoService/GetAllRecords' -Body @{ deviceId = $d.sDeviceId } `
                        -Name $Name -What 'record' | Out-Null
                }
                Write-Output "record '$Name' (type $RecordType, capacity $Capacity) created$(if (-not $NoVerify) { ' and read back' })"
            }

            # ------------------------------------------------------ 12.9 text lists
            'textlists' {
                $target = if ($Hmi) { $Hmi } else { (Get-IfaHmiList)[0].sName }
                $d = Resolve-IfaHmi -Hmi $target
                Write-Json (Read-IfaList -Method 'GetAllTextLists' -DeviceId $d.sDeviceId -What 'text lists')
            }
            'textlist-add' {
                if (-not $Name) { throw 'hmi textlist-add needs -Name' }
                $target = if ($Hmi) { $Hmi } else { (Get-IfaHmiList)[0].sName }
                $d = Resolve-IfaHmi -Hmi $target
                # selectItem must be a numeric string; '' makes the server throw a format error.
                $r = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/CreateTextLists' `
                    -Body @{ deviceId = $d.sDeviceId; listTextList = @(@{ name = $Name; description = "$Note"; selectItem = "$Value" }) } -TimeoutSec 120
                Assert-IfaOk -Result $r -What "Create text list '$Name'" | Out-Null
                if (-not $NoVerify) {
                    Assert-IfaItemPresent -Method 'OpenApiView.v1.IViewDeviceProtoService/GetAllTextLists' -Body @{ deviceId = $d.sDeviceId } `
                        -Name $Name -What 'text list' | Out-Null
                }
                Write-Output "text list '$Name' created$(if (-not $NoVerify) { ' and read back' })"
            }
            'textlist-item-add' {
                if (-not $TextList -or -not $Value -or -not $Text) { throw 'hmi textlist-item-add needs -TextList, -Value and -Text' }
                $target = if ($Hmi) { $Hmi } else { (Get-IfaHmiList)[0].sName }
                $d = Resolve-IfaHmi -Hmi $target
                $payload = @{ value = "$Value"; text = "$Text"; tagNumber = ''; rangeTypes = 0; singleValue = "$Value"; lowerLimit = ''; upperLimit = '' }
                $r = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/CreateTextListItems' `
                    -Body @{ deviceId = $d.sDeviceId; testListName = $TextList; listTextListItem = @($payload) } -TimeoutSec 120
                Assert-IfaOk -Result $r -What "Add item $Value to '$TextList'" | Out-Null
                if (-not $NoVerify) {
                    Assert-IfaItemPresent -Method 'OpenApiView.v1.IViewDeviceProtoService/GetAllTextListItems' `
                        -Body @{ deviceId = $d.sDeviceId; testListName = $TextList } -Name "$Value" -What 'text list item' `
                        -Match { param($i) "$($i.singleValue)" -eq "$Value" -or "$($i.value)" -eq "$Value" } | Out-Null
                }
                Write-Output "text list '$TextList' item $Value='$Text' added$(if (-not $NoVerify) { ' and read back' })"
            }

            # -------------------------------------------------- 12.10/12.11 plans, cycles
            'plans' {
                $target = if ($Hmi) { $Hmi } else { (Get-IfaHmiList)[0].sName }
                $d = Resolve-IfaHmi -Hmi $target
                Write-Json (Read-IfaList -Method 'GetAllPlans' -DeviceId $d.sDeviceId -What 'plans')
            }
            'plan-add' {
                if (-not $Name) { throw 'hmi plan-add needs -Name' }
                $target = if ($Hmi) { $Hmi } else { (Get-IfaHmiList)[0].sName }
                $d = Resolve-IfaHmi -Hmi $target
                $payload = @{
                    name = $Name; triggerType = "$Trigger"; yearIndex = ''; monthIndex = ''; weekIndex = ''; dayIndex = ''
                    hour = "$Hour"; minute = "$Minute"; second = '0'; frequency = "$Frequency"; description = "$Note"; eventId = ''
                }
                $r = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/CreatePlans' `
                    -Body @{ deviceId = $d.sDeviceId; listPlan = @($payload) } -TimeoutSec 120
                Assert-IfaOk -Result $r -What "Create plan '$Name'" | Out-Null
                if (-not $NoVerify) {
                    Assert-IfaItemPresent -Method 'OpenApiView.v1.IViewDeviceProtoService/GetAllPlans' -Body @{ deviceId = $d.sDeviceId } `
                        -Name $Name -What 'plan' | Out-Null
                }
                Write-Output "plan '$Name' ($Trigger $Hour`:$Minute) created$(if (-not $NoVerify) { ' and read back' })"
            }
            'cycles' {
                $target = if ($Hmi) { $Hmi } else { (Get-IfaHmiList)[0].sName }
                $d = Resolve-IfaHmi -Hmi $target
                Write-Json (Read-IfaList -Method 'GetAllCycles' -DeviceId $d.sDeviceId -What 'cycles')
            }
            'linkers' {
                $target = if ($Hmi) { $Hmi } else { (Get-IfaHmiList)[0].sName }
                $d = Resolve-IfaHmi -Hmi $target
                Write-Json (Read-IfaList -Method 'GetAllLinkers' -DeviceId $d.sDeviceId -What 'linkers')
            }
            'cycle-add' {
                if (-not $Name) { throw 'hmi cycle-add needs -Name' }
                $target = if ($Hmi) { $Hmi } else { (Get-IfaHmiList)[0].sName }
                $d = Resolve-IfaHmi -Hmi $target
                $payload = @{ name = $Name; value = "$(if ($Value) { $Value } else { 1000 })"; periodUnitId = "$PeriodUnitId"; description = "$Note" }
                $r = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/CreateCycles' `
                    -Body @{ deviceId = $d.sDeviceId; listCycle = @($payload) } -TimeoutSec 120
                Assert-IfaOk -Result $r -What "Create cycle '$Name'" | Out-Null
                if (-not $NoVerify) {
                    Assert-IfaItemPresent -Method 'OpenApiView.v1.IViewDeviceProtoService/GetAllCycles' -Body @{ deviceId = $d.sDeviceId } `
                        -Name $Name -What 'cycle' | Out-Null
                }
                Write-Output "cycle '$Name' ($($payload.value) ms) created$(if (-not $NoVerify) { ' and read back' })"
            }

            # -------------------------------------------------------- 12.2 var tables
            'vartable-add' {
                if (-not $Name) { throw 'hmi vartable-add needs -Name' }
                $target = if ($Hmi) { $Hmi } else { (Get-IfaHmiList)[0].sName }
                $d = Resolve-IfaHmi -Hmi $target
                # not $parent: that collides with the [string]$Parent parameter
                $parentId = if ($Node) { $Node } else { (Find-IfaHmiNode -Hmi $target -Name '变量').identity }
                $r = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/CreateVarTable' `
                    -Body @{ deviceId = $d.sDeviceId; parentId = $parentId; name = $Name } -TimeoutSec 120
                Assert-IfaOk -Result $r -What "Create variable table '$Name'" | Out-Null
                $nodeId = "$($r.Data.data)"
                Write-Output "variable table '$Name' created (node $nodeId, parent $parentId)"
                if (-not $NoVerify) {
                    $g = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/GetVarTable' `
                        -Body @{ deviceId = $d.sDeviceId; nodeId = $nodeId } -TimeoutSec 60
                    Assert-IfaOk -Result $g -What "Read back variable table '$Name'" | Out-Null
                    if ("$($g.Data.data.name)" -ne $Name) { throw "variable table read back as '$($g.Data.data.name)', expected '$Name'" }
                    Write-Output "  read back: name=$($g.Data.data.name) variables=$(@($g.Data.data.variables).Count)"
                }
            }
            'vartable' {
                if (-not $Node) { throw 'hmi vartable needs -Node <nodeId|name>' }
                $target = if ($Hmi) { $Hmi } else { (Get-IfaHmiList)[0].sName }
                $d = Resolve-IfaHmi -Hmi $target
                $nodeId = if ($Node -match '^[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$') { $Node } else { (Find-IfaHmiNode -Hmi $target -Name $Node).identity }
                $r = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/GetVarTable' -Body @{ deviceId = $d.sDeviceId; nodeId = $nodeId } -TimeoutSec 60
                Assert-IfaOk -Result $r -What 'Read variable table' | Out-Null
                Write-Json $r.Data.data
            }

            # ------------------------------------------------------- delete (the protocol has it,
            # but a create-only CLI leaves every automation run's objects behind, and the HMI
            # verifier then reports them as errors forever)
            'delete' {
                $what = if ($Kind) { $Kind } else { $Argument }
                Remove-IfaHmiObject -Hmi $Hmi -Kind $what -Name $Name -Node $Node -Value $Value -Force:$Force -NoVerify:$NoVerify
            }
            # ---------------------------------------------------------------- P4 D2/D3: organization
            'graph-nodes' { Write-Json (Get-IfaGraphNodes -Hmi $(if ($Hmi) { $Hmi } else { (Get-IfaHmiList)[0].sName })) }
            'graph-group-add' {
                if (-not $Name) { throw 'hmi graph-group-add needs -Name' }
                Write-Json (New-IfaGraphGroup -Hmi $(if ($Hmi) { $Hmi } else { (Get-IfaHmiList)[0].sName }) -Name $Name)
            }
            'vartable-group-add' {
                if (-not $Name) { throw 'hmi vartable-group-add needs -Name [-Node <parent>]' }
                Write-Json (New-IfaVarTableGroup -Hmi $(if ($Hmi) { $Hmi } else { (Get-IfaHmiList)[0].sName }) -Name $Name -Parent "$Node")
            }
            'children' {
                if (-not $Node) { throw 'hmi children needs -Node <parent nodeId|name>' }
                Write-Json (Get-IfaViewChildren -Hmi $(if ($Hmi) { $Hmi } else { (Get-IfaHmiList)[0].sName }) -Parent $Node)
            }
            'device-id' { if (-not $Name) { throw 'hmi device-id needs -Name <hmi device name>' }; Write-Output (Get-IfaViewDeviceIdByName -Name $Name) }
            # P5: the one write RPC for the HMI device configuration. It is what makes a fresh HMI
            # compile without the four "LAN IP / subnet mask is empty" errors.
            'net-default' {
                $target = if ($Hmi) { $Hmi } else { (Get-IfaHmiList)[0].sName }
                if (-not $Force) { Write-Warning 'net-default rewrites the network configuration of the HMI device; take a snapshot first (re-run with -Force to skip this warning)' }
                Write-Json (Reset-IfaHmiNetworkToDefault -Hmi $target)
            }
            # ---------------------------------------------------------------- P4 D4: scripts and formulas
            'script-export' {
                if (-not $Name -or -not $Out) { throw 'hmi script-export needs -Name <script> and -Out <file>' }
                Write-Json (Export-IfaHmiScript -Hmi $(if ($Hmi) { $Hmi } else { (Get-IfaHmiList)[0].sName }) -Name $Name -Path $Out)
            }
            'script-import' {
                if (-not $Name -or -not $File) { throw 'hmi script-import needs -Name <script> and -File [-Node <parentId>]' }
                Write-Json (Import-IfaHmiScript -Hmi $(if ($Hmi) { $Hmi } else { (Get-IfaHmiList)[0].sName }) -Name $Name -Path $File -Parent "$Node")
            }
            'formula-import' {
                if (-not $File) { throw 'hmi formula-import needs -File <formula archive>' }
                Write-Json (Import-IfaHmiFormula -Hmi $(if ($Hmi) { $Hmi } else { (Get-IfaHmiList)[0].sName }) -Path $File)
            }
            # ---------------------------------------------------------------- P4 D5: compile + download to a real panel
            'download' {
                if (-not $Text) { throw 'hmi download needs -Text <panel IP> [-Hmi <name>] [-Plc <plcName> -Model <plc IP>] [-Force]' }
                if (-not $Force) { throw 'hmi download pushes the compiled HMI to a real panel over the network; pass -Force to confirm' }
                Write-Json (Invoke-IfaHmiDownload -Hmi $(if ($Hmi) { $Hmi } else { (Get-IfaHmiList)[0].sName }) -HmiAddress $Text -Plc "$Plc" -PlcAddress "$Model")
            }
            # ---------------------------------------------------------------- P4 D6: graphic symbols (guarded)
            'symbol-add' {
                if (-not $Name -or -not $Node) { throw 'hmi symbol-add needs -Name <symbol> and -Node <screen> [-Format <version>]' }
                Write-Json (New-IfaGraphSymbol -Hmi $(if ($Hmi) { $Hmi } else { (Get-IfaHmiList)[0].sName }) -Screen $Node -Name $Name -Version "$Format")
            }
            'symbol-bind' {
                if (-not $Name -or -not $Node -or -not $Plc) { throw 'hmi symbol-bind needs -Name <symbol>, -Node <screen>, -Plc <plc> [-Argument <prg>] [-Value <dut>]' }
                Write-Json (Set-IfaGraphSymbolVariable -Hmi $(if ($Hmi) { $Hmi } else { (Get-IfaHmiList)[0].sName }) -Screen $Node -Name $Name -Plc $Plc -Prg "$Argument" -Dut "$Value")
            }
            'symbol-publish' {
                if (-not $Name -or -not $Plc) { throw 'hmi symbol-publish needs -Name <symbol> and -Plc <plc> [-Value <dut>] [-Format <version>]' }
                Write-Json (Publish-IfaGraphSymbol -Hmi $(if ($Hmi) { $Hmi } else { (Get-IfaHmiList)[0].sName }) -Plc $Plc -Name $Name -Dut "$Value" -Version "$Format")
            }
            'pixel-bind' {
                if (-not $Name -or -not $Node -or -not $Variable) { throw 'hmi pixel-bind needs -Name <graphic>, -Node <pixel>, -Variable <var> [and -Hmi]' }
                Write-Json (Bind-IfaVariableToPixel -Hmi $(if ($Hmi) { $Hmi } else { (Get-IfaHmiList)[0].sName }) -Graphic $Name -Variable $Variable -Pixel $Node)
            }
            'symbol-import' {
                if (-not $File) { throw 'hmi symbol-import needs -File <graphic-symbol file>' }
                Write-Json (Import-IfaGraphSymbol -Hmi $(if ($Hmi) { $Hmi } else { (Get-IfaHmiList)[0].sName }) -Path $File)
            }
            # convenience aliases for the two most common cases
            'node-delete' { Remove-IfaHmiObject -Hmi $Hmi -Kind 'node' -Name $Name -Node $Node }
            'var-delete' { Remove-IfaHmiObject -Hmi $Hmi -Kind 'variable' -Name $Name -Node $Node -NoVerify:$NoVerify }

            # ------------------------------------------------------- 12.10 script groups
            'script-group-add' {
                if (-not $Name) { throw 'hmi script-group-add needs -Name' }
                $target = if ($Hmi) { $Hmi } else { (Get-IfaHmiList)[0].sName }
                $d = Resolve-IfaHmi -Hmi $target
                $parentId = if ($Node) { $Node } else { $d.sDeviceId }
                $r = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/CreateScriptGroup' `
                    -Body @{ deviceId = $d.sDeviceId; parentId = $parentId; name = $Name } -TimeoutSec 120
                Assert-IfaOk -Result $r -What "Create script group '$Name'" | Out-Null
                Write-Output "script group '$Name' created (parent $parentId) - iFA has no read-back RPC for script groups"
            }

            # ------------------------------------------------------------ 12.1 linker
            'templates' {
                Write-Json @(Get-IfaTemplateList | ForEach-Object {
                        [pscustomobject]@{
                            id         = $_['id']
                            title      = $_['title']
                            summary    = $_['summary']
                            parameters = ($_['parameters'].Keys | Sort-Object) -join ', '
                        }
                    })
            }
            # Validate every shipped recipe without touching iFA: expand it, build the page folder
            # and report what it produced. This is what makes a template library maintainable -
            # a broken template (bad element code, unexpanded placeholder) fails here, not in a
            # user's session.
            'recipe-validate' {
                $wanted = if ($Template) { @(Resolve-IfaTemplate -Template $Template) } else { @(Get-IfaTemplateList | ForEach-Object { Resolve-IfaTemplate -Template $_['id'] }) }
                $outRoot = if ($Out) { $Out } else { Join-Path (Get-IfaStateRoot) ('recipe-check-' + (Get-Date -Format 'HHmmss')) }
                New-Item -ItemType Directory -Force -Path $outRoot | Out-Null
                $report = foreach ($tpl in $wanted) {
                    $state = 'ok'; $detail = ''
                    try {
                        $overrides = ConvertTo-IfaOverrideMap -Set $Set
                        $expanded = Expand-IfaTemplate -Template $tpl -Overrides $overrides
                        $built = New-IfaPageFolder -Spec $expanded.PageSpec -OutDir (Join-Path $outRoot $tpl['id'])
                        # a placeholder that never got expanded means the template used a variable
                        # the engine does not provide - catch it here
                        $raw = Get-Content -LiteralPath (Join-Path $built.Path 'page') -Raw
                        if ($raw -match '\{\{') { $state = 'unexpanded-placeholder'; $detail = ([regex]::Match($raw, '\{\{[^}]+\}\}')).Value }
                        else { $detail = "$($built.Elements) elements, $(@($expanded.Variables).Count) variable(s)" }
                    }
                    catch { $state = 'failed'; $detail = "$($_.Exception.Message)" }
                    [pscustomobject]@{ id = $tpl['id']; title = $tpl['title']; state = $state; detail = $detail }
                }
                Write-Json @($report)
                if (@($report | Where-Object { $_.state -ne 'ok' }).Count) { exit 5 }
            }
            'template-build' {
                if (-not $Template -or -not $Out) { throw 'hmi template-build needs -Template <id|path> and -Out <folder>' }
                $overrides = ConvertTo-IfaOverrideMap -Set $Set
                $tpl = Resolve-IfaTemplate -Template $Template
                $expanded = Expand-IfaTemplate -Template $tpl -Overrides $overrides
                $built = New-IfaPageFolder -Spec $expanded.PageSpec -OutDir $Out
                Write-Output "template '$($tpl['id'])' -> $($built.Path)"
                Write-Output "  page     : $($expanded.Name)"
                Write-Output "  variables: $(($expanded.Variables | ForEach-Object { $_.name }) -join ', ')"
                Write-Output "  elements : $($built.Elements)  events: $($built.Events)"
                $expanded.Notes | ForEach-Object { Write-Output "  note     : $_" }
            }
            'template-apply' {
                if (-not $Template) { throw 'hmi template-apply needs -Template <id|path>' }
                $overrides = ConvertTo-IfaOverrideMap -Set $Set
                if ($Name) { $overrides['page'] = $Name }
                if ($Hmi) { $hmiName = $Hmi } else { $hmiName = (Get-IfaHmiList)[0].sName }
                $d = Resolve-IfaHmi -Hmi $hmiName
                $tpl = Resolve-IfaTemplate -Template $Template
                $expanded = Expand-IfaTemplate -Template $tpl -Overrides $overrides

                $table = Find-IfaHmiNode -Hmi $hmiName -Name '默认变量表'
                foreach ($v in $expanded.Variables) {
                    try {
                        $null = New-IfaHmiVariable -Hmi $hmiName -Table $table.identity -Name $v.name -DataType $v.dataType -Description $v.note
                        Write-Output "variable '$($v.name)' created (dataType $($v.dataType))"
                    }
                    catch {
                        if ("$($_.Exception.Message)" -match '已存在|30014') {
                            Write-Output "variable '$($v.name)' already exists - reusing it"
                        }
                        else { throw "create variable '$($v.name)' failed: $($_.Exception.Message)" }
                    }
                }

                $tmp = Join-Path (Get-IfaStateRoot) ('template-' + [guid]::NewGuid().ToString('n').Substring(0, 8))
                $built = New-IfaPageFolder -Spec $expanded.PageSpec -OutDir $tmp
                Write-Output "page '$($expanded.Name)': $($built.Elements) element(s), $($built.Events) event(s), $($expanded.Variables.Count) variable(s)"
                $null = New-IfaPageWithContent -Hmi $hmiName -Name $expanded.Name -Folder $tmp
                $expanded.Notes | ForEach-Object { Write-Warning $_ }
            }
            'page-build' {
                if (-not $Spec -or -not $Out) { throw 'hmi page-build needs -Spec <spec.json> and -Out <folder>' }
                $specObj = Get-Content -LiteralPath $Spec -Raw | ConvertFrom-Json -AsHashtable
                $built = New-IfaPageFolder -Spec $specObj -OutDir $Out
                Write-Output "built page folder : $($built.Path)"
                Write-Output "elements/events   : $($built.Elements)/$($built.Events)"
                Write-Output "import it with    : ifa.ps1 hmi page-import -File `"$($built.Path)`" -Out x"
                Write-Output "or create the page: ifa.ps1 hmi page-new -Name `"$($built.Name)`" -Spec `"$Spec`""
            }
            'link-plc' {
                $target = if ($Hmi) { $Hmi } else { (Get-IfaHmiList)[0].sName }
                $plc = if ($Plc) { $Plc } else { (Get-IfaPlcList)[0].sName }
                if (-not $plc) { throw 'hmi link-plc needs a PLC in the project (or -Plc)' }
                $d = Resolve-IfaHmi -Hmi $target
                # This is the SAFE way to wire an HMI to a PLC: it fills in the whole
                # driver/EtherNet structure. Hand-building a linker (CreateLinker) killed
                # iFA once - see references/10-known-limitations.md.
                $r = Invoke-IfaCall -Method 'DeviceSystem.v1.IDeviceSystemService/ConnectHMIToPLC' `
                    -Body @{ hmiName = $d.sName; plcName = $plc } -TimeoutSec 180
                Assert-IfaOk -Result $r -What "Link $($d.sName) to $plc" | Out-Null
                if (-not $NoVerify) {
                    $lk = Invoke-IfaCall -Method 'OpenApiView.v1.IViewDeviceProtoService/GetAllLinkers' -Body @{ deviceId = $d.sDeviceId } -TimeoutSec 60
                    Assert-IfaOk -Result $lk -What 'Read back linkers' | Out-Null
                    $hit = @($lk.Data.data) | Where-Object { "$($_.deviceName)" -eq "$plc" } | Select-Object -First 1
                    if (-not $hit) { throw "iFA reported success but no linker to '$plc' exists afterwards" }
                    Write-Output "linked $($d.sName) -> $plc as '$($hit.name)' (driver $($hit.driver))"
                }
                else { Write-Output "linked $($d.sName) -> $plc" }
            }

            'apply' {
                if (-not $Spec) { throw 'hmi apply needs -Spec (path to a json spec)' }
                $specObj = Get-Content -LiteralPath $Spec -Raw | ConvertFrom-Json
                if ($DryRun) {
                    # Offline: validate every generated request against the schema.
                    $dryName = if ($Hmi) { $Hmi } else { '_dryrun_' }
                    $result = Invoke-IfaHmiSpec -Hmi $dryName -Spec $specObj -DryRun
                } else {
                    $target = if ($Hmi) { $Hmi } else { (Get-IfaHmiList)[0].sName }
                    $result = Invoke-IfaHmiSpec -Hmi $target -Spec $specObj
                }
                Write-Output "HMI    : $($result.Hmi)"
                Write-Output "items  : $($result.Ok)/$($result.Total) ok"
                $result.Results | ForEach-Object { Write-Output ("  {0,-14} {1,-26} {2,-5} {3}" -f $_.section, $_.item, $(if ($_.ok) { 'ok' } else { 'FAIL' }), $_.detail) }
                if ($Out) { $result | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $Out -Encoding utf8 }
                if ($result.Failed -gt 0) { exit 5 }
            }
            default {
                throw @"
hmi needs one of:
  nodes | vars | var-add                       variables and the node tree
  page-export | page-import                    whole page folders
  page-new | node-export | node-import         create a page / move page data
  alarms | alarm-group-add | alarm-level-add | alarm-discrete-add | alarm-analog-add
  records | record-add
  textlists | textlist-add | textlist-item-add
  plans | plan-add | cycles | cycle-add
  vartable | vartable-add
  script-group-add
  link-plc                                     wire HMI -> PLC (safe linker route)
  apply                                        declarative spec

Write commands verify themselves by reading the object back unless you pass -NoVerify.
"@
            }
        }
    }

    'export' {
        $outDir = if ($Out) { $Out } else { Join-Path (Initialize-IfaState) 'exports' }
        # -Format picks the table flavours that go next to the sources: xlsx, csv, both (default),
        # or none. The ST / JSON / PLCopen sources are always written.
        $tableFormats = if ($Format -eq 'none') { @() }
        elseif ($Format -in @('xlsx', 'csv')) { @($Format) }
        else { @('xlsx', 'csv') }
        Write-Json (Export-IfaDeliverables -OutDir $outDir -Plc $Plc -TableFormats $tableFormats -PageImages:(-not $NoPageImages))
    }

    'tables' {
        <#
            The variable / alarm / task tables as something a person can open:

              tables -Out .\tables.xlsx          one workbook, one sheet per table
              tables -Out .\tables -Format csv   one CSV per table in that folder

            The workbook is written by the plugin itself (minimal OOXML through
            System.IO.Compression), because the machines this runs on may have neither Excel nor
            Python - and every file is read back before the command reports success.
        #>
        if (-not $Out) { throw 'tables needs -Out <file.xlsx | folder> [-Format xlsx|csv]' }
        $wanted = if ($Format -in @('xlsx', 'csv')) { $Format }
        elseif ([System.IO.Path]::GetExtension($Out) -eq '.xlsx') { 'xlsx' }
        else { 'csv' }
        $result = Export-IfaTables -Path $Out -Format $wanted -Plc $Plc
        if ($wanted -eq 'xlsx') {
            Write-Output "workbook : $($result.Path)"
            Write-Output ("sheets   : {0}  ({1} row(s), {2:N0} bytes)" -f @($result.Sheets).Count, $result.Rows, $result.Bytes)
            $result.Sheets | ForEach-Object { Write-Output "  $_" }
        }
        else {
            Write-Output "folder  : $($result.Root)"
            Write-Output ("files   : {0}  ({1} row(s))" -f @($result.Files).Count, $result.Rows)
            $result.Files | ForEach-Object { Write-Output ("  {0,-24} {1} row(s)" -f (Split-Path -Leaf $_.file), $_.rows) }
        }
    }

    'accept' {
        $result = Invoke-IfaAcceptance -Plc $Plc -OutDir $Out -SkipCompile:$SkipCompile
        Write-Output "acceptance: $(if ($result.Passed) { 'PASSED' } else { 'FAILED' })"
        $result.Checks | ForEach-Object { Write-Output ("  {0,-22} {1,-6} {2}" -f $_.check, $(if ($_.ok) { 'ok' } else { 'FAIL' }), $_.detail) }
        # A written report a reviewer can file: .docx (+ .md), and a PDF when Word happens to be there.
        $reportFormat = if ($Format -in @('docx', 'md', 'none')) { $Format } else { 'both' }
        if ($reportFormat -ne 'none') {
            $reportDir = if ($Out) { $Out } else { Join-Path (Initialize-IfaState) 'exports' }
            $pluginVersion = ''
            try {
                $manifest = Join-Path (Split-Path -Parent $PSScriptRoot) '.codex-plugin\plugin.json'
                if (Test-Path -LiteralPath $manifest) { $pluginVersion = (Get-Content -LiteralPath $manifest -Raw | ConvertFrom-Json).version }
            }
            catch { }
            $report = Export-IfaAcceptanceReport -Result $result -OutDir $reportDir -Format $reportFormat -Pdf:$ReportPdf -PluginVersion $pluginVersion
            foreach ($f in $report.Files) { Write-Output ("report  : {0}" -f $f) }
        }
        if (-not $result.Passed) { exit 6 }
    }

    'batch' {
        <#
            Run a list of CLI commands inside ONE process.

              ifa.ps1 batch -JsonFile cmds.json      # [["hmi","vars"],["devices","tree"]]

            Every CLI invocation costs ~0.6 s of PowerShell + assembly start-up, so a suite
            of N commands is N x that. This dispatches them in-process (the schema, the HTTP/2
            connection and the type caches are all reused). Commands that intentionally exit
            non-zero (the known-drop alarm writes) must stay in their own process - `exit`
            would end the batch.
        #>
        if (-not $JsonFile) { throw 'batch needs -JsonFile <a json list of argv arrays>' }
        $list = Get-Content -LiteralPath $JsonFile -Raw | ConvertFrom-Json -AsHashtable
        $failed = @()
        foreach ($argv in @($list)) {
            $argList = @($argv | ForEach-Object { "$_" })
            if ($VerbosePreference -ne 'SilentlyContinue') { Write-Verbose ("batch argv: " + ($argList -join '|')) }
            $sw = [Diagnostics.Stopwatch]::StartNew()
            # $LASTEXITCODE is only set by native commands / explicit `exit`, so reset it
            # first - otherwise a command that finished normally looks like a failure.
            $global:LASTEXITCODE = 0
            # Splatting an array into a *script* passes everything positionally (PowerShell
            # stops treating "-Name value" as a named parameter pair there), so re-parse the
            # argv the way the command line would.
            # Only the *values* get quoted: a quoted token like '-Hmi' would be a string
            # literal and lose its meaning as a parameter name. Parameter tokens are
            # validated against a strict pattern before they are left bare.
            $quoted = @($argList | ForEach-Object {
                    if ($_ -match '^--?[A-Za-z][A-Za-z0-9]*$') { $_ }
                    else { "'" + ($_ -replace "'", "''") + "'" }
                })
            $cmdLine = "& '$($PSCommandPath -replace "'", "''")' " + ($quoted -join ' ')
            try {
                Invoke-Expression $cmdLine | Out-Null
                $rc = [int]$LASTEXITCODE
            }
            catch {
                # one bad command must not abort the batch
                $rc = 1
                Write-Output ("batch: {0} -> {1}" -f ($argList -join ' '), "$($_.Exception.Message)".Split("`n")[0])
            }
            $sw.Stop()
            Write-Output ("batch: {0,-46} exit={1,-3} {2} ms" -f ($argList -join ' '), $rc, $sw.ElapsedMilliseconds)
            if ($rc -ne 0) { $failed += "$($argList -join ' ')=$rc" }
        }
        if ($failed.Count) { Write-Output ("batch failures: " + ($failed -join ', ')); exit 1 }
    }

    'selftest' {
        <#
            Capability regression suite. The offline asset checks always run; the live groups
            need iFA, and most of them need an open project. Every check is compared against the
            result measured on 2026-09-15, so a CHANGED row means a regression or a fix.
            Exit code: 0 = nothing changed, 3 = something changed.
        #>
        $results = Invoke-IfaSelftest -Out $Out -SkipWrites:$SkipWrites
        if (@($results | Where-Object { $_.verdict -eq 'CHANGED' }).Count -gt 0) { exit 3 }
    }

    'explain' {
        <#
            Translate an iFA code or phrase into plain language:

              explain 30014          business code from the returned JSON / CLI error
              explain 0xA0331006     runtime fault code (help system 20.1 故障码一览表)
              explain 换算            anything else: full-text search in the manuals

            The shipped dictionary is assets/error-codes.tsv (observed API codes, with fixes).
            If you supply your own local assets/fault-codes.tsv(.gz) or references/help/ifa.tsv(.gz)
            extracted from a licensed manual, `explain` will search those too.
        #>
        # `explain 30014` puts the code in SubCommand (position 1); allow the -Argument
        # form as well.
        $codeArg = if ($SubCommand) { $SubCommand } elseif ($Argument) { $Argument } else { '' }
        if (-not $codeArg) { throw 'explain needs a code or phrase, e.g. explain 30014 / explain 0xA0331006 / explain 换算' }
        $q = "$codeArg".Trim()
        $assets = Join-Path $PSScriptRoot '..\skills\ifa-openapi\assets'
        $found = $false

        $biz = Join-Path $assets 'error-codes.tsv'
        if (Test-Path -LiteralPath $biz) {
            foreach ($line in [IO.File]::ReadLines($biz)) {
                if (-not $line.Trim() -or $line.StartsWith('#')) { continue }
                $p = $line.Split("`t")
                if ($p[0].Trim() -eq $q) {
                    Write-Output "iFA business code $($p[0])  -  $($p[1])"
                    Write-Output "  what to do : $($p[2])"
                    Write-Output "  source     : references/19-error-codes.md (observed on a live iFA)"
                    $found = $true
                    break
                }
            }
        }

        $norm = if ($q -match '^(0X|0x|0)[0-9A-Fa-f]{8}$') { '0x' + $q.Substring($q.Length - 8).ToUpper() } else { $q }
        $fault = Join-Path $assets 'fault-codes.tsv.gz'
        $faultPlain = Join-Path $assets 'fault-codes.tsv'
        $faultAvailable = (Test-Path -LiteralPath $fault) -or (Test-Path -LiteralPath $faultPlain)
        $faultTarget = if (Test-Path -LiteralPath $fault) { $fault } else { $faultPlain }
        if (-not $found -and $faultAvailable) {
            foreach ($line in (Get-IfaTextLines -Path $faultTarget)) {
                if (-not $line.Trim() -or $line.StartsWith('#')) { continue }
                $p = $line.Split("`t")
                if ($p[0].Trim() -eq $norm) {
                    Write-Output "fault code $($p[0])   level: $($p[1])"
                    Write-Output "  $($p[2])"
                    Write-Output "  source: local fault-code table"
                    $found = $true
                    break
                }
            }
        }

        if (-not $found) {
            $cache = Join-Path $PSScriptRoot '..\skills\ifa-openapi\references\help\ifa.tsv'
            if (-not (Test-Path -LiteralPath $cache) -and -not (Test-Path -LiteralPath "$cache.gz")) {
                Write-Output "'$q' is not in the bundled OpenAPI business-code dictionary (assets/error-codes.tsv)."
                if (-not $faultAvailable) {
                    Write-Output "  note: runtime fault-code tables and official manual caches are not bundled in the"
                    Write-Output "        open-source build to respect vendor copyright. Check your local iFA Evolution"
                    Write-Output "        help system, or place your own extracted cache under skills/ifa-openapi/."
                }
                else {
                    Write-Output "  note: no local help manual cache found at $cache(.gz)."
                }
            }
            else {
                Write-Output "'$q' is not in the shipped dictionaries - searching the local manual cache:"
                $hits = 0
                foreach ($line in (Get-IfaTextLines -Path $cache)) {
                    $tab = $line.IndexOf("`t")
                    if ($tab -lt 0) { continue }
                    $page = $line.Substring(0, $tab)
                    $text = $line.Substring($tab + 1)
                    $m = [regex]::Match($text, [regex]::Escape($q), [Text.RegularExpressions.RegexOptions]::IgnoreCase)
                    if (-not $m.Success) { continue }
                    $hits++
                    $start = [Math]::Max(0, $m.Index - 60)
                    Write-Output ("  p{0}: ...{1}..." -f $page, $text.Substring($start, [Math]::Min(220, $text.Length - $start)))
                    if ($hits -ge $Limit) { break }
                }
                if ($hits -eq 0) { Write-Output "  no match for '$q' in the help system" }
            }
        }
    }

    'docs' {
        <#
            Search a user-supplied local manual cache offline.

            The open-source build does NOT bundle vendor PDF manuals or extracted text caches.
            If you extract your own licensed manual into one `<page>\t<text>` line per page under
            skills/ifa-openapi/references/help/<pdf>.tsv(.gz) (and optional ifa-outline.tsv(.gz)),
            these subcommands work offline with iFA closed:

              docs search <regex>      - page-level full-text search
              docs page <n>            - the text of one page
              docs outline [-Match x]  - the bookmark tree with page numbers
        #>
        $helpDir = Join-Path $PSScriptRoot '..\skills\ifa-openapi\references\help'
        $cache = Join-Path $helpDir "$Pdf.tsv"
        if (-not (Test-Path -LiteralPath $cache) -and -not (Test-Path -LiteralPath "$cache.gz")) {
            throw "no local manual cache for '$Pdf' (expected $cache or $cache.gz). Vendor manuals are not bundled in the open-source build; see THIRD_PARTY_NOTICES.md."
        }
        $cacheLines = Get-IfaTextLines -Path $cache
        switch ($SubCommand) {
            'search' {
                if (-not $Argument) { throw 'docs search needs a pattern (regex)' }
                $hits = 0
                foreach ($line in $cacheLines) {
                    $tab = $line.IndexOf("`t")
                    if ($tab -lt 0) { continue }
                    $page = $line.Substring(0, $tab)
                    $text = $line.Substring($tab + 1)
                    $m = [regex]::Match($text, $Argument, [Text.RegularExpressions.RegexOptions]::IgnoreCase)
                    if (-not $m.Success) { continue }
                    $hits++
                    $start = [Math]::Max(0, $m.Index - 60)
                    $snippet = $text.Substring($start, [Math]::Min(240, $text.Length - $start))
                    Write-Output ("p{0}: ...{1}..." -f $page, $snippet)
                    if ($hits -ge $Limit) { Write-Output "(stopped at $Limit hits - raise -Limit to see more)"; break }
                }
                if ($hits -eq 0) { Write-Output "no match for '$Argument' in the $Pdf manual" }
            }
            'page' {
                if (-not $Argument) { throw 'docs page needs a page number' }
                $want = [int]$Argument
                $found = $false
                foreach ($line in $cacheLines) {
                    $tab = $line.IndexOf("`t")
                    if ($tab -lt 0) { continue }
                    if ([int]$line.Substring(0, $tab) -eq $want) {
                        Write-Output $line.Substring($tab + 1)
                        $found = $true
                        break
                    }
                }
                if (-not $found) { Write-Output "page $want is not in the $Pdf cache" }
            }
            'outline' {
                $ol = Join-Path $helpDir 'ifa-outline.tsv'
                if (-not (Test-Path -LiteralPath $ol) -and -not (Test-Path -LiteralPath "$ol.gz")) { throw "no outline at $ol" }
                $rows = Get-IfaTextLines -Path $ol
                if ($Match) { $rows = @($rows | Where-Object { $_ -match $Match }) }
                $rows | ForEach-Object { Write-Output $_ }
                Write-Output ("({0} entries)" -f @($rows).Count)
            }
            default { throw 'docs needs one of: search, page, outline' }
        }
    }

    'watch-popups' {
        <#
            The popup watcher: iFA raises a modal dialog for a failed build, an un-openable project
            ("项目未找到或不存在") and a dirty-project close. The dialog blocks the IDE's UI thread and
            nothing outside can click it unless the process runs with iFA's elevation - so the
            watcher is started through a scheduled task that carries that consent.

              watch-popups register   one UAC prompt, then it can be started without any
              watch-popups start      start watching (30 minutes, or stop it yourself)
              watch-popups status     is the task registered, is a watcher running, log file
              watch-popups stop       stop it now

            `compile`, `hmi compile` and `blueprint` start and stop it automatically, but only when
            the task is registered; -NoWatchPopups turns that off for one command.
        #>
        $watchScript = Join-Path $PSScriptRoot 'popup-watch.ps1'
        $flag = switch ("$SubCommand".ToLowerInvariant()) {
            'register' { '-RegisterTask'; break }
            'start' { '-Start'; break }
            'stop' { '-Stop'; break }
            'status' { '-Status'; break }
            'kill' { '-Stop'; break }
            default { '' }
        }
        if (-not $flag) { throw 'watch-popups needs one of: register, start, stop, status' }
        & pwsh -NoProfile -File $watchScript $flag
        if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
    }

    'blueprint' {
        <#
            "Requirement in, deliverable out." Run a whole job from one JSON plan: solution,
            devices, PLC logic, HMI recipes, network default, compile and deliverables. Every step
            is idempotent, so re-running a blueprint against the same project continues where it
            left off instead of failing on "已存在".

              blueprint -File plan.json [-Project <name>] [-Out <deliverables>] [-DryRun]
                        [-KeepOpen] [-ContinueOnError] [-NoSnapshot] [-RollbackOnFailure]
        #>
        if (-not $File) { throw 'blueprint needs -File <plan.json>' }
        if (-not (Test-Path -LiteralPath $File)) { throw "blueprint plan not found: $File" }
        # -Batch runs the same plan over N projects, substituting {{placeholders}} per project:
        #   { "projects": [ { "name": "P1", "set": { "page": "主画面_P1" } }, { "name": "P2" } ] }
        if ($Batch) {
            if (-not (Test-Path -LiteralPath $Batch)) { throw "batch file not found: $Batch" }
            $batchDoc = Get-Content -LiteralPath $Batch -Raw | ConvertFrom-Json -AsHashtable
            $planText = Get-Content -LiteralPath $File -Raw
            $batchOut = if ($Out) { $Out } else { Join-Path (Get-Location).Path 'batch-deliverables' }
            Write-Host "blueprint batch: $File  x$(@($batchDoc['projects']).Count) project(s)" -ForegroundColor Cyan
            $watch = Start-IfaPopupWatch
            try {
                $summary = Invoke-IfaBlueprintBatch -Plan $null -Batch $batchDoc -OutDir $batchOut -PlanText $planText `
                    -DryRun:$DryRun -NoSnapshot:$NoSnapshot -KeepOpen:$KeepOpen
            }
            finally { if ($watch) { Stop-IfaPopupWatch } }
            if (-not $summary.Ok) { exit 7 }
            break
        }
        # -AsHashtable: the planner indexes every section by name ($plan['logic']['units']), and a
        # PSCustomObject does not support that - it silently returns $null and then throws
        # "Cannot index into a null array".
        $plan = Get-Content -LiteralPath $File -Raw | ConvertFrom-Json -AsHashtable
        Write-Host "blueprint: $File" -ForegroundColor Cyan
        # A blueprint builds, and a build can raise a dialog - so the watcher covers the whole run.
        # Its own nested CLI calls skip this (IFA_POPUP_WATCH), otherwise the last one to finish
        # would stop the watcher while the parent is still working.
        $watch = Start-IfaPopupWatch
        try {
            $result = Invoke-IfaBlueprint -Plan $plan -Project "$Project" -PlcName "$Plc" -HmiName "$Hmi" `
                -OutDir "$Out" -DryRun:$DryRun `
                -KeepOpen:$KeepOpen -ContinueOnError:$ContinueOnError `
                -NoSnapshot:$NoSnapshot -RollbackOnFailure:$RollbackOnFailure
        }
        finally { if ($watch) { Stop-IfaPopupWatch } }
        Invoke-IfaBlueprintStepReport -Result $result
        $reportPath = if ($Out) { Join-Path $Out 'blueprint-report.json' } else { Join-Path (Get-IfaStateRoot) 'blueprint-report.json' }
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $reportPath) | Out-Null
        ([pscustomobject]@{ plan = (Resolve-Path -LiteralPath $File).Path; at = (Get-Date).ToString('s'); ok = $result.Ok; steps = $result.Steps }) |
            ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $reportPath -Encoding utf8
        Write-Output "report: $reportPath"
        if (-not $result.Ok) { exit 7 }
    }

    default {
        throw "Unknown command '$Command'. See the comment header of this file for the full list."
    }
}

# Leave the project saved, and with -CloseWhenDone / IFA_CLOSE_WHEN_DONE also
# closed, so iFA never has a reason to show its "项目已修改 - 是否保存..."
# prompt on the next close or project switch.
Complete-IfaMutation
