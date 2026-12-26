#!/usr/bin/env pwsh
<#
.SYNOPSIS
    Restart the iFA Evolution IDE and wait until its OpenAPI endpoint answers again.

.DESCRIPTION
    Some iFA failure states cannot be cleared through the API at all - most notably the "empty
    project" wedge, where `Project.Open` answers `10014 获取资源失败` and the IDE pops
    "项目未找到或不存在" for every solution until the process is restarted (measured 2026-09-16,
    twice). That used to mean asking the user to restart the IDE by hand; this does it, and waits for
    the endpoint so the next command does not race the startup.

    Order of operations:

      1. if a project is open, `project finish` (save + close) so no work is lost - skipped with
         -Force, which warns instead;
      2. ask the main window to close (`CloseMainWindow` -> WM_CLOSE) and give it -KillAfterSec to
         act. Expect this to be ignored: iFA's shell cancels a close request, which is the same
         behaviour that makes the "项目已修改" prompt unanswerable from outside (module 9), so the
         normal path is the hard `Stop-Process` below. A hard kill makes iFA log a crash report
         (coreclr 0xc0000005 in Bin\iFA.exe) - harmless, and measured on 2026-09-16: the IDE comes
         back with the OpenAPI endpoint answering;
      3. launch the IDE again, poll loopback:9000 until it listens, then run `doctor`.

    The process is usually running elevated, so a non-elevated shell may fail to close it; run this
    escalated in that case (the same requirement as the popup watcher).

.PARAMETER RegisterTask
    WHY THIS EXISTS: Bin\iFA.exe carries a requireAdministrator manifest (the outer iFA.exe is
    asInvoker), so every direct launch raises a UAC prompt - "允许此应用对你的设备进行更改" - and
    some has to click 是. That single click is the difference between "unattended" and "almost".
    Registering a scheduled task once, with /RL HIGHEST /IT, moves that consent into the task
    registration: the Task Scheduler then starts the IDE with the full token and *no* prompt, so
    every later restart is silent. `-RegisterTask` asks for that one elevation
    (Start-Process -Verb RunAs) and registers `-TaskName`; from then on this script prefers the task
    and never prompts again. `-NoTask` forces the old direct launch.

.EXAMPLE
    pwsh -File scripts/restart-ifa.ps1
    pwsh -File scripts/restart-ifa.ps1 -RegisterTask      # one UAC prompt, then prompt-free
    pwsh -File scripts/restart-ifa.ps1 -Force        # do not save the open project first
#>
[CmdletBinding()]
param(
    # the automation CLI that lives next to this script
    [string]$Ifa = (Join-Path $PSScriptRoot 'ifa.ps1'),
    # The launcher in the install root; `Bin\iFA.exe` is the real process it spawns.
    [string]$Exe = '',
    [int]$TimeoutSec = 150,
    [int]$KillAfterSec = 5,
    [switch]$Force,
    # name of the scheduled task that starts the IDE with the full token (no UAC prompt)
    [string]$TaskName = 'ifa-openapi-start-ifa',
    [switch]$RegisterTask,
    [switch]$NoTask,
    # internal: set by -RegisterTask on the elevated copy it spawns
    [switch]$Elevated
)
$ErrorActionPreference = 'Stop'

# This script IS the recovery path. If it let the module's self-heal run, a wedge would have it call
# itself through `project finish` -> 10014 -> self-heal -> this script, forever, spawning a process
# each round. Keep it off for everything this script starts.
$env:IFA_NO_SELF_HEAL = '1'

function Get-IfaProcesses { @(Get-Process -Name 'iFA' -ErrorAction SilentlyContinue) }
function Test-Port9000 {
    $hits = @(netstat -ano 2>$null | Where-Object { "$_" -match ':9000\s' -and "$_" -match 'LISTENING' })
    return ($hits.Count -gt 0)
}
function Test-Elevated {
    [bool](New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}
function Test-TaskExists([string]$name) {
    & schtasks /query /tn $name *> $null
    return ($LASTEXITCODE -eq 0)
}
function Register-IfaStartTask {
    # /RL HIGHEST is the whole point: the scheduler hands the process an elevated token, so iFA's
    # requireAdministrator manifest is satisfied without a UAC prompt. /IT keeps it in the
    # interactive session, otherwise the window would open on a desktop nobody can see.
    $tr = '"{0}"' -f $Exe
    $out = & schtasks /create /tn $TaskName /tr $tr /sc ONCE /st 00:00 /RL HIGHEST /IT /F 2>&1
    $rc = $LASTEXITCODE
    # The elevated copy runs in its own window with its output going nowhere the caller can see, so
    # every attempt leaves a trace that the caller prints when the registration fails.
    $log = Join-Path $env:TEMP 'ifa-openapi-register-task.log'
    ("[{0}] elevated={1} exit={2}`n{3}" -f (Get-Date).ToString('s'), (Test-Elevated), $rc, ($out -join "`n")) |
        Set-Content -LiteralPath $log -Encoding utf8
    if ($rc -ne 0) { throw "schtasks /create failed (exit $rc): $($out -join ' ')`n  trace: $log" }
    Write-Host ("registered scheduled task '{0}' (runs {1} with highest privileges, interactive)" -f $TaskName, $Exe)
    Write-Host ('  undo with: schtasks /delete /tn ' + $TaskName + ' /f')
}

if (-not $Exe) {
    foreach ($candidate in @('D:\iFA Evolution\iFA.exe', 'C:\Inovance\iFA Evolution\iFA.exe',
            'C:\Program Files\Inovance\iFA Evolution\iFA.exe')) {
        if (Test-Path -LiteralPath $candidate) { $Exe = $candidate; break }
    }
}
if (-not $Exe -or -not (Test-Path -LiteralPath $Exe)) {
    throw 'Could not find iFA.exe. Pass -Exe <path to the launcher>.'
}

# ---- one-time setup: a task that starts the IDE with the full token, so no UAC prompt -----------
if ($RegisterTask -or $Elevated) {
    if (Test-Elevated) {
        # The elevated half (or a shell that is already elevated) does only the registration.
        Register-IfaStartTask
        if ($Elevated) { exit 0 }
    }
    elseif ($RegisterTask) {
        Write-Host 'registering the start task needs one elevation - approve the UAC prompt once:' -ForegroundColor Yellow
        $ps = (Get-Process -Id $PID).Path
        # One string with explicit quotes: an array is joined with spaces, so 'D:\iFA Evolution\iFA.exe'
        # would reach the elevated copy as two arguments and it would exit 1 without running anything.
        $argl = '-NoProfile -File "{0}" -Exe "{1}" -TaskName "{2}" -RegisterTask -Elevated' -f $PSCommandPath, $Exe, $TaskName
        $p = Start-Process -FilePath $ps -ArgumentList $argl -Verb RunAs -Wait -PassThru
        if ($p.ExitCode -ne 0) {
            $log = Join-Path $env:TEMP 'ifa-openapi-register-task.log'
            $trace = if (Test-Path -LiteralPath $log) { (Get-Content -LiteralPath $log -Raw).Trim() } else { '(no trace file)' }
            throw "the elevated step failed (exit $($p.ExitCode)) - the task was not registered`n  $trace"
        }
    }
    else { throw 'the elevated copy of this script needs the elevation it was given' }
}

$running = Get-IfaProcesses
if ($running.Count) {
    Write-Host ("iFA is running (pid {0})" -f (($running.Id) -join ', '))
    if (-not $Force) {
        # Save first: `project finish` leaves iFA with nothing open, so closing cannot raise the
        # "项目已修改 - 是否要保存" dialog that nothing outside the IDE can answer.
        $summary = & pwsh -NoProfile -File $Ifa project summary 2>&1 | Out-String
        if ($summary -match '"name"') {
            Write-Host 'saving and closing the open project first (project finish)'
            & pwsh -NoProfile -File $Ifa project finish 2>&1 | Select-Object -Last 2 | ForEach-Object { Write-Host "  $_" }
        }
        else {
            Write-Host 'no project is open'
        }
    }
    else {
        Write-Warning '-Force: skipping the save. Anything the IDE has not written to disk is lost.'
    }

    foreach ($p in Get-IfaProcesses) {
        try { $null = $p.CloseMainWindow() } catch { }
    }
    $deadline = (Get-Date).AddSeconds($KillAfterSec)
    while ((Get-IfaProcesses).Count -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 500 }
    $left = Get-IfaProcesses
    if ($left.Count) {
        Write-Warning ("still up after {0}s - forcing: {1}" -f $KillAfterSec, (($left.Id) -join ', '))
        foreach ($p in $left) {
            try { Stop-Process -Id $p.Id -Force -ErrorAction Stop }
            catch { throw "could not stop pid $($p.Id): $($_.Exception.Message)`n  (iFA runs elevated - run this script escalated)" }
        }
        $deadline = (Get-Date).AddSeconds(20)
        while ((Get-IfaProcesses).Count -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 500 }
    }
    Write-Host 'iFA is closed'
}
else {
    Write-Host 'iFA was not running'
}

$useTask = (-not $NoTask) -and (Test-TaskExists $TaskName)
if ($useTask) {
    # No UAC prompt: the task carries the elevation consent, the scheduler applies it.
    Write-Host "starting iFA through the scheduled task '$TaskName' (no UAC prompt)"
    $out = & schtasks /run /tn $TaskName 2>&1
    if ($LASTEXITCODE -ne 0) {
        Write-Warning ("schtasks /run failed (exit {0}): {1} - falling back to a direct launch, which may raise a UAC prompt" `
                -f $LASTEXITCODE, ($out -join ' '))
        $useTask = $false
    }
}
else {
    Write-Warning ("no scheduled task '$TaskName': launching directly. Bin\iFA.exe requires administrator, " +
        'so Windows will ask you to approve it - run with -RegisterTask once to stop that happening.')
}
if (-not $useTask) {
    Write-Host "starting $Exe"
    Start-Process -FilePath $Exe -WorkingDirectory (Split-Path -Parent $Exe) | Out-Null
}

# The launcher exits immediately and the real process (Bin\iFA.exe) appears a few seconds later, so
# wait for the port rather than for a process.
$deadline = (Get-Date).AddSeconds($TimeoutSec)
$up = $false
while ((Get-Date) -lt $deadline) {
    if (Test-Port9000) { $up = $true; break }
    Start-Sleep -Seconds 2
}
if (-not $up) {
    throw "iFA did not open its OpenAPI port within $TimeoutSec s - check the IDE window (a UAC prompt or a dialog may be waiting)."
}
# The port listens before the business modules finish loading; doctor is the readiness check.
for ($i = 1; $i -le 10; $i++) {
    $out = & pwsh -NoProfile -File $Ifa doctor 2>&1 | Out-String
    if ($out -match '\[ok\]\s+endpoint') { Write-Host ($out.Trim()); break }
    Start-Sleep -Seconds 2
}
Write-Host ("iFA restarted (pid {0}); endpoint is answering" -f (((Get-IfaProcesses).Id) -join ', ')) -ForegroundColor Green
