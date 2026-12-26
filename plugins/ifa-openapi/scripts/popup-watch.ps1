<#
.SYNOPSIS
    Watch for iFA Evolution's modal dialogs and (optionally) answer them, so a long unattended
    command is not left waiting behind a window nobody is there to click.

.DESCRIPTION
    iFA raises a modal dialog for a few operations that OpenAPI can still trigger - a failed PLC
    build ("编译"), a project that cannot be opened ("注意" / 项目未找到或不存在), the
    "项目已修改 - 是否要保存" prompt. The dialog lives on the UI thread; while it is up the IDE's
    main window is disabled and a human would have to click.

    What is measurable, and why this script is built the way it is (all measured on
    iFA Evolution V1R5C2B5.R.2, 2026-09-15/16):

      * iFA's dialogs are WPF windows of class `HwndWrapper[iFA;...]` (the build mask is
        `HwndWrapper[iFA;BusyMaskThread;...]`). They expose no UI Automation children, no child
        window handles and no owner window.
      * **While one is up, the IDE's main window reports IsWindowEnabled = false** - measured by
        polling every 300 ms through a failing build: `mainEnabled=False` for exactly as long as the
        编译 window existed. That is the signal this script requires before it touches anything
        (skip that check with -IgnoreMainDisabled).
      * Synthetic keystrokes and mouse clicks are dropped (iFA runs elevated, UIPI). Posting window
        messages DOES work: VK_RETURN reaches the default button, VK_ESCAPE cancels, and
        WM_SYSCOMMAND/SC_CLOSE is the title-bar X. The log always says which one closed the dialog,
        so "saved" and "cancelled" are never confused.
      * A dialog that is only a progress mask disappears on its own: the failed-build window above
        was gone 0.6 s later. Nothing is touched until the dialog has been visible for -DwellSeconds
        (default 3), which is what keeps this tool away from iFA's own transient overlays.

    SAFETY - it must never touch the IDE's main window. That is not theoretical: on 2026-09-16 an
    earlier version of this watcher listed the main window ("iFA Evolution-D:\...\project") when no
    dialog was up, posted SC_CLOSE to it and killed the whole IDE mid-run. Three independent guards
    now stand in the way: the handle is compared against the process's MainWindowHandle, the title
    must not start with `iFA Evolution`, and the main window must be disabled.

    This tool has to run in the interactive session with the same elevation as iFA, otherwise it
    cannot see or post to anything. Use -RegisterTask once: that creates a scheduled task which
    starts this script with the full token, so later runs need no UAC prompt:

      pwsh -File popup-watch.ps1 -RegisterTask    # one UAC prompt, ever
      pwsh -File popup-watch.ps1 -Start           # start watching (via the task)
      pwsh -File popup-watch.ps1 -Status
      pwsh -File popup-watch.ps1 -Stop

    `ifa.ps1 watch-popups <start|stop|status|register>` wraps those, and `compile` / `blueprint`
    start the watcher automatically when the task is registered (-NoWatchPopups turns that off).

.PARAMETER Seconds
    How long to watch. Default 1800 (30 minutes), so a forgotten watcher still stops by itself.

.PARAMETER Dismiss
    Actually answer the dialogs. Without it the script only reports what it sees.

.PARAMETER DwellSeconds
    How long a dialog must stay visible before it is touched. Default 3.

.PARAMETER IgnoreMainDisabled
    Drop the "main window must be disabled" requirement. Only for diagnosis - it is what makes it
    possible to hit a window the user is working in.

.PARAMETER ListWindows
    Dump every visible window of the target process and exit (diagnosis mode).

.EXAMPLE
    pwsh -File popup-watch.ps1 -ListWindows
    pwsh -File popup-watch.ps1 -Seconds 600 -Dismiss -LogFile "$env:TEMP\ifa-popup.log"
#>
[CmdletBinding()]
param(
    [int]$Seconds = 1800,
    [string[]]$ProcessName = @('iFA'),
    # target exactly these processes (wins over -ProcessName); used by the test suite so it cannot
    # touch an unrelated window of the same process name
    [int[]]$ProcessId = @(),
    [switch]$Dismiss,
    [double]$DwellSeconds = 3,
    [switch]$IgnoreMainDisabled,
    # standard Win32 dialogs (#32770) may only be answered with one of these labels
    [string[]]$AutoClickButtons = @('确定', 'OK', '关闭', 'Close', '知道了'),
    [string]$AutoClickButtonsFile,
    [string]$LogFile,
    [switch]$ListWindows,
    # ---- scheduled-task plumbing (see the header) -------------------------------
    [string]$TaskName = 'ifa-openapi-popup-watch',
    [switch]$RegisterTask,
    [switch]$Start,
    [switch]$Stop,
    [switch]$Status,
    [switch]$NoTask,
    # internal: marks the elevated copy that -RegisterTask spawns
    [switch]$Elevated
)

$ErrorActionPreference = 'Stop'

$native = @'
using System;
using System.Text;
using System.Collections.Generic;
using System.Runtime.InteropServices;

public class IfaWin {
    public delegate bool EnumProc(IntPtr hWnd, IntPtr lParam);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr p);
    [DllImport("user32.dll")] public static extern bool EnumChildWindows(IntPtr parent, EnumProc cb, IntPtr p);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll")] public static extern int GetWindowTextLength(IntPtr h);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] public static extern bool IsWindowEnabled(IntPtr h);
    [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern IntPtr GetWindow(IntPtr h, uint cmd);
    [DllImport("user32.dll")] public static extern IntPtr SendMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);
    // WM_GETTEXT through SendMessageTimeout: a plain GetWindowText is a synchronous cross-process
    // message, so it BLOCKS for as long as the target thread is not pumping messages. Measured
    // 2026-09-16: while iFA sat on its 项目自动备份失败 dialog with the UI thread busy, the watcher
    // logged the dialog and then hung - it had detected the popup it existed to answer and could no
    // longer act on it. SMTO_ABORTIFHUNG|SMTO_BLOCK (3) with a 250 ms budget turns that into a
    // "no answer" the caller can skip.
    [DllImport("user32.dll", CharSet=CharSet.Unicode)]
    static extern IntPtr SendMessageTimeout(IntPtr h, uint msg, IntPtr w, StringBuilder l, uint flags, uint timeout, out IntPtr result);
    public const uint WM_GETTEXT = 0x000D;
    public const uint SMTO_BLOCK_ABORTIFHUNG = 0x0003;

    public const uint BM_CLICK = 0x00F5;
    public const uint WM_SYSCOMMAND = 0x0112;
    public const uint SC_CLOSE = 0xF060;
    public const uint WM_KEYDOWN = 0x0100;
    public const uint WM_KEYUP = 0x0101;
    public const int VK_RETURN = 0x0D;
    public const int VK_ESCAPE = 0x1B;
    public const uint GW_OWNER = 4;

    /// <summary>Window title, or null when the owning thread did not answer in time.</summary>
    public static string Text(IntPtr h) {
        var sb = new StringBuilder(512);
        IntPtr result;
        if (SendMessageTimeout(h, WM_GETTEXT, (IntPtr)sb.Capacity, sb, SMTO_BLOCK_ABORTIFHUNG, 250, out result) == IntPtr.Zero) {
            return null;
        }
        return sb.ToString();
    }
    /// <summary>Last resort only (diagnostics): the blocking variant.</summary>
    public static string TextBlocking(IntPtr h) {
        int n = GetWindowTextLength(h);
        var sb = new StringBuilder(n + 2);
        GetWindowText(h, sb, sb.Capacity);
        return sb.ToString();
    }
    public static string Class(IntPtr h) {
        var sb = new StringBuilder(256);
        GetClassName(h, sb, sb.Capacity);
        return sb.ToString();
    }
    public static uint Pid(IntPtr h) { uint p; GetWindowThreadProcessId(h, out p); return p; }
    public static void Key(IntPtr h, int vk) {
        PostMessage(h, WM_KEYDOWN, (IntPtr)vk, IntPtr.Zero);
        PostMessage(h, WM_KEYUP, (IntPtr)vk, IntPtr.Zero);
    }
    public static void Close(IntPtr h) {
        PostMessage(h, WM_SYSCOMMAND, (IntPtr)SC_CLOSE, IntPtr.Zero);
    }
    public static List<IntPtr> TopLevel(uint pid) {
        var list = new List<IntPtr>();
        EnumWindows((h, l) => { if (pid == 0 || Pid(h) == pid) list.Add(h); return true; }, IntPtr.Zero);
        return list;
    }
    public static List<string> Children(IntPtr parent) {
        var list = new List<string>();
        EnumChildWindows(parent, (h, l) => {
            string t = Text(h);
            if (!string.IsNullOrWhiteSpace(t)) list.Add(Class(h) + " :: " + t);
            return true;
        }, IntPtr.Zero);
        return list;
    }
    public static bool ClickButton(IntPtr parent, string label) {
        IntPtr found = IntPtr.Zero;
        EnumChildWindows(parent, (h, l) => {
            if (Class(h).IndexOf("Button", StringComparison.OrdinalIgnoreCase) >= 0 &&
                Text(h).Trim() == label) { found = h; return false; }
            return true;
        }, IntPtr.Zero);
        if (found == IntPtr.Zero) return false;
        SendMessage(found, BM_CLICK, IntPtr.Zero, IntPtr.Zero);
        return true;
    }
}
'@

Add-Type -TypeDefinition $native -ErrorAction Stop

function Write-Line([string]$text) {
    $line = "[{0:HH:mm:ss}] {1}" -f (Get-Date), $text
    Write-Output $line
    if ($LogFile) {
        try {
            $dir = Split-Path -Parent $LogFile
            if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
            Add-Content -LiteralPath $LogFile -Value $line -Encoding utf8
        }
        catch { }
    }
}

function Test-Elevated {
    [bool](New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-WatcherProcesses {
    <#
        The running watcher, as a list of psids.

        Detection is by *state file*, not by command line, for two measured reasons:

          * the task launches the launcher ("popup-watch-launcher.ps1"), so the command line never
            contains "popup-watch.ps1" - and the plumbing calls (-Start/-Stop/-Status) do, which made
            a naive match report "watching" when nothing was watching;
          * the real watcher is elevated, and an elevated process's command line is unreadable from
            this session, so CIM returns an empty CommandLine for exactly the process of interest.
    #>
    $state = Read-WatchState
    if (-not $state) { return @() }
    $proc = Get-Process -Id ([int]$state.pid) -ErrorAction SilentlyContinue
    if (-not $proc) { return @() }
    return @([pscustomobject]@{ ProcessId = [int]$state.pid; Name = $proc.ProcessName; State = $state })
}

function Get-WatchStatePath { Join-Path $taskRoot 'popup-watch.state.json' }

function Read-WatchState {
    $path = Get-WatchStatePath
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    try { return (Get-Content -LiteralPath $path -Raw | ConvertFrom-Json) }
    catch { return $null }
}

function Test-TaskRegistered {
    & schtasks /query /tn $TaskName *> $null
    return ($LASTEXITCODE -eq 0)
}

# --------------------------------------------------------------------------- task plumbing
$stateRoot = if ($env:IFA_OPENAPI_STATE) { $env:IFA_OPENAPI_STATE } else { Join-Path $env:LOCALAPPDATA 'ifa-openapi' }
# The task plumbing deliberately does NOT use the state root. Measured 2026-09-16: a file this
# session writes into %LOCALAPPDATA%\ifa-openapi is INVISIBLE to the process the Task Scheduler
# launches (Test-Path False for the launcher, while the same probe file under %USERPROFILE%, %TEMP%,
# Documents and %ProgramData% all answered True) - the sandbox redirects the two AppData trees. A
# launcher the task cannot read makes pwsh print its usage and exit 64, which is what the first
# scheduled-task attempt did. So the launcher and its log live in a directory both sides can see.
$taskRoot = if ($env:IFA_POPUP_WATCH_HOME) { $env:IFA_POPUP_WATCH_HOME } else { Join-Path $env:USERPROFILE 'ifa-openapi' }
$defaultLog = Join-Path $taskRoot 'popup-watch.log'
$pwshExe = (Get-Process -Id $PID).Path

function Get-WatchTaskAction {
    <#
        schtasks refuses a /tr longer than 261 characters, and both the pwsh path and the plugin
        path in the cache are long - the watcher's whole command line simply does not fit. So the
        task points at a tiny launcher written into the state directory, and the launcher does the
        two things that need to be dynamic:

          * pick the newest installed plugin version at run time (the cache path carries the version,
            so a pinned one would break on the next upgrade);
          * pass -Dismiss / -Seconds / -LogFile.

        The launcher is regenerated by every -RegisterTask, and the paths inside it come from this
        process - nothing is read from a file the user could edit later except the launcher itself,
        which is why the header tells the user what this grants.
    #>
    # %USERPROFILE%\ifa-openapi (see the note where $taskRoot is set): the Task Scheduler's process
    # cannot read the AppData trees this session writes to, and the launcher has to survive plugin
    # upgrades, which rules out the versioned cache path.
    $launcher = Join-Path $taskRoot 'popup-watch-launcher.ps1'
    $cache = Join-Path $env:USERPROFILE '.codex\plugins\cache\ifa-openapi-plugin\ifa-openapi'
    # Whatever copy registered the task wins, because that is the one the user was running when they
    # approved it - during development that is the working tree, which is newer than the installed
    # cache (measured: preferring the cache ran an older watcher that rejected -LogFile). The cache
    # is only the fallback, for when the registering copy has been moved or deleted.
    $fallback = $PSCommandPath
    $content = @"
# Generated by popup-watch.ps1 -RegisterTask on $(Get-Date -Format 's').
# Started by the scheduled task '$TaskName' (highest privileges), which is what lets the watcher
# see and answer iFA's dialogs. Delete this file to disable that task's work.
`$cache = '$cache'
`$fallback = '$fallback'
`$watch = `$fallback
if (-not (Test-Path -LiteralPath `$watch)) {
    `$newest = Get-ChildItem -LiteralPath `$cache -Directory -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if (`$newest) { `$watch = Join-Path `$newest.FullName 'scripts\popup-watch.ps1' }
}
if (-not (Test-Path -LiteralPath `$watch)) { throw "no popup-watch.ps1 found (tried '$fallback' and '$cache')" }
& `$watch -Dismiss -Seconds 1800 -LogFile '$defaultLog'
"@
    New-Item -ItemType Directory -Force -Path $stateRoot | Out-Null
    Set-Content -LiteralPath $launcher -Value $content -Encoding utf8
    return [pscustomobject]@{
        Path      = $pwshExe
        Arguments = '-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "{0}"' -f $launcher
        Launcher  = $launcher
    }
}

function Get-TaskSpec {
    <#
        The registered action as the scheduler sees it: { Path, Arguments }, or $null.

        Read through the COM API, not `schtasks /query`: the text form shows the action as one
        re-quoted line, which hid the bug that made the first attempt fail (see
        Register-WatchTask). Here Path and Arguments come back separately, exactly as stored.
    #>
    try {
        $svc = New-Object -ComObject Schedule.Service
        $svc.Connect()
        $task = $svc.GetFolder('\').GetTask($TaskName)
        $action = $task.Definition.Actions.Item(1)
        return [pscustomobject]@{
            Path        = "$($action.Path)"
            Arguments   = "$($action.Arguments)"
            RunLevel    = $task.Definition.Principal.RunLevel
            LastResult  = (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue |
                Get-ScheduledTaskInfo).LastTaskResult
        }
    }
    catch { return $null }
}

function Register-WatchTask {
    <#
        Register through the Task Scheduler COM API rather than `schtasks /create /tr`.

        Why: `/tr` takes one string and splits it into program + arguments itself. Passing
        `"<pwsh>" ... -File "<launcher>"` made it store the quotes as part of the PROGRAM path
        (`Path = ["C:\...\pwsh.exe"]`, measured 2026-09-16) and the task then failed with Last
        Result 64 - pwsh's "cannot parse the command line" exit code. The COM interface takes Path
        and Arguments separately, so no quoting is ever guessed at.

        It also sets what the defaults get wrong for a watcher: it may start on battery, it is not
        killed when the machine switches to battery, and a second run is ignored instead of
        queueing (multiple `compile` calls in one session each ask for it).
    #>
    param([Parameter(Mandatory)]$Spec)
    $svc = New-Object -ComObject Schedule.Service
    $svc.Connect()
    $root = $svc.GetFolder('\')
    $def = $svc.NewTask(0)
    $def.RegistrationInfo.Description =
        'iFA OpenAPI popup watcher: answers iFA Evolution modal dialogs (编译 / 注意 / 项目已修改) so an unattended run is not left waiting. Started on demand by scripts/ifa.ps1.'
    $def.Settings.Enabled = $true
    $def.Settings.AllowDemandStart = $true
    $def.Settings.DisallowStartIfOnBatteries = $false
    $def.Settings.StopIfGoingOnBatteries = $false
    $def.Settings.ExecutionTimeLimit = 'PT2H'
    $def.Settings.MultipleInstances = 2          # TASK_INSTANCES_IGNORE_NEW
    $def.Settings.StartWhenAvailable = $false
    $def.Principal.UserId = "$env:USERDOMAIN\$env:USERNAME"
    $def.Principal.LogonType = 3                 # TASK_LOGON_INTERACTIVE_TOKEN
    $def.Principal.RunLevel = 1                  # TASK_RUNLEVEL_HIGHEST
    $action = $def.Actions.Create(0)             # TASK_ACTION_EXEC
    $action.Path = $Spec.Path
    $action.Arguments = $Spec.Arguments
    $root.RegisterTaskDefinition($TaskName, $def, 6, $null, $null, 3) | Out-Null
    Write-Host ("registered scheduled task '{0}' (manual start only, highest privileges, interactive)" -f $TaskName)
    Write-Host ("  path: {0}" -f $Spec.Path)
    Write-Host ("  args: {0}" -f $Spec.Arguments)
    Write-Host ("  log : {0}" -f $defaultLog)
    Write-Host ("  undo: schtasks /delete /tn {0} /f" -f $TaskName)
}

if ($RegisterTask -or $Elevated) {
    # Writing the launcher needs no elevation, so it always happens first - re-running -RegisterTask
    # after a code change refreshes it without another UAC prompt (the task itself is only created
    # when it is missing or its action no longer points at the launcher).
    $spec = Get-WatchTaskAction
    if ($Elevated) {
        if (-not (Test-Elevated)) { throw 'the elevated copy of this script needs the elevation it was given' }
        Register-WatchTask -Spec $spec
        exit 0
    }

    # Already registered with exactly this action? Then only the launcher needed refreshing, which
    # happened above - no UAC prompt. Anything else (a stale registration, or the one written with
    # the quoted-Path bug) is re-registered below.
    $current = Get-TaskSpec
    if ($current -and $current.Path -eq $spec.Path -and $current.Arguments -eq $spec.Arguments) {
        Write-Host ("scheduled task '{0}' is already correct - refreshed the launcher, no elevation needed" -f $TaskName)
        exit 0
    }

    Write-Host 'registering the popup-watch task needs one elevation - approve the UAC prompt once:' -ForegroundColor Yellow
    $argl = '-NoProfile -File "{0}" -RegisterTask -Elevated -TaskName "{1}"' -f $PSCommandPath, $TaskName
    $p = Start-Process -FilePath $pwshExe -ArgumentList $argl -Verb RunAs -Wait -PassThru
    if ($p.ExitCode -ne 0) {
        $trace = Join-Path $env:TEMP 'ifa-openapi-register-watch-task.log'
        $detail = if (Test-Path -LiteralPath $trace) { (Get-Content -LiteralPath $trace -Raw).Trim() } else { '(no trace)' }
        throw "the elevated step failed (exit $($p.ExitCode)) - the task was not registered`n  $detail"
    }
    # Without this the non-elevated copy falls through into the watch loop and sits there for
    # -Seconds doing nothing useful (measured: it did exactly that on the first attempt).
    exit 0
}

if ($Status) {
    # The task plumbing lives in the module (IfaOpenApi.psm1) so the CLI can start/stop the watcher
    # in-process; these three branches only exist for a human running the script by hand.
    Import-Module (Join-Path $PSScriptRoot 'IfaOpenApi.psm1') -Force -DisableNameChecking
    $exists = Test-IfaPopupWatchTaskRegistered -TaskName $TaskName
    $running = @(Get-WatcherProcesses)
    [pscustomobject]@{
        TaskName   = $TaskName
        Registered = $exists
        Watching   = ($running.Count -gt 0)
        Pids       = @($running | ForEach-Object { $_.ProcessId }) -join ','
        Since      = if ($running.Count) { "$($running[0].State.started)" } else { '' }
        Elevation  = if ($running.Count) { "$($running[0].State.elevation)" } else { '' }
        LogFile    = $defaultLog
        LogLines   = if (Test-Path -LiteralPath $defaultLog) { @(Get-Content -LiteralPath $defaultLog).Count } else { 0 }
    } | ConvertTo-Json -Depth 3
    exit 0
}

if ($Stop) {
    Import-Module (Join-Path $PSScriptRoot 'IfaOpenApi.psm1') -Force -DisableNameChecking
    Stop-IfaPopupWatchTask -TaskName $TaskName | Out-Null
    Write-Output "popup watcher stopped"
    exit 0
}

if ($Start) {
    Import-Module (Join-Path $PSScriptRoot 'IfaOpenApi.psm1') -Force -DisableNameChecking
    if (-not (Test-IfaPopupWatchTaskRegistered -TaskName $TaskName)) {
        Write-Warning "no scheduled task '$TaskName' - run: pwsh -File <plugin>\scripts\popup-watch.ps1 -RegisterTask"
        exit 4
    }
    Start-IfaPopupWatchTask -TaskName $TaskName | Out-Null
    Write-Output "popup watcher started through task '$TaskName' (log: $defaultLog)"
    exit 0
}

# --------------------------------------------------------------------------- the watch loop
if ($AutoClickButtonsFile) {
    if (-not (Test-Path -LiteralPath $AutoClickButtonsFile)) {
        throw "AutoClickButtonsFile not found: $AutoClickButtonsFile"
    }
    $AutoClickButtons = @(
        Get-Content -LiteralPath $AutoClickButtonsFile -Encoding utf8 |
            ForEach-Object { $_.Trim() } | Where-Object { $_ }
    )
}

$targets = [System.Collections.Generic.List[object]]::new()
if ($ProcessId.Count) {
    foreach ($id in $ProcessId) {
        $p = Get-Process -Id $id -ErrorAction SilentlyContinue
        if ($p) { $targets.Add([pscustomobject]@{ Id = [uint32]$p.Id; Name = $p.ProcessName }) }
        else { Write-Warning "pid $id is not running" }
    }
}
else {
    foreach ($name in $ProcessName) {
        foreach ($p in (Get-Process -Name $name -ErrorAction SilentlyContinue)) {
            $targets.Add([pscustomobject]@{ Id = [uint32]$p.Id; Name = $p.ProcessName })
        }
    }
}
if ($targets.Count -eq 0) {
    Write-Warning "No target process is running ($(if ($ProcessId.Count) { "pid $($ProcessId -join ', ')" } else { "name $($ProcessName -join ', ')" }))."
    return
}

function Get-WindowRows {
    # NOTE: never name a parameter $Pid - PowerShell's $PID is read-only and collides
    # case-insensitively.
    param([uint32]$ProcessId, [IntPtr]$MainWindow)
    $rows = [System.Collections.Generic.List[object]]::new()
    foreach ($h in [IfaWin]::TopLevel($ProcessId)) {
        $cls = [IfaWin]::Class($h)
        $title = [IfaWin]::Text($h)
        $rows.Add([pscustomobject]@{
                Handle     = $h
                Class      = $cls
                Title      = $title
                # $null title = the owning thread did not answer within 250 ms (a busy UI thread).
                # Such a window is skipped: reading it the blocking way is what hung the watcher.
                Responsive = ($null -ne $title)
                Visible    = [IfaWin]::IsWindowVisible($h)
                Enabled    = [IfaWin]::IsWindowEnabled($h)
                IsMain     = ($h -eq $MainWindow)
                Owner      = [IfaWin]::GetWindow($h, [IfaWin]::GW_OWNER)
                IsStandard = ($cls -eq '#32770')
            })
    }
    return $rows
}

if ($ListWindows) {
    foreach ($t in $targets) {
        $proc = Get-Process -Id $t.Id -ErrorAction SilentlyContinue
        Write-Output ("=== pid {0}  {1}  main='{2}'  mainEnabled={3}" -f `
                $t.Id, $t.Name, $proc.MainWindowTitle, [IfaWin]::IsWindowEnabled($proc.MainWindowHandle))
        foreach ($r in (Get-WindowRows -ProcessId $t.Id -MainWindow $proc.MainWindowHandle)) {
            Write-Output ("  hwnd={0,-9} visible={1,-5} enabled={2,-5} main={3,-5} owner={4,-8} class={5,-42} title={6}" -f `
                    $r.Handle, $r.Visible, $r.Enabled, $r.IsMain, $r.Owner, $r.Class,
                    $(if ($r.Responsive) { $r.Title } else { '(no answer within 250ms)' }))
        }
    }
    return
}

if (-not (Test-Elevated)) {
    Write-Warning ('not elevated: this session can see iFA''s windows but Windows will drop any message it ' +
        'posts to them (UIPI). Use -Start so the scheduled task runs the watcher with the full token.')
}

$targetLabel = ($targets | ForEach-Object { "$($_.Name)#$($_.Id)" }) -join ', '
Write-Line ("watching [$targetLabel] for ${Seconds}s (dismiss=$Dismiss, dwell=${DwellSeconds}s, elevation=$(Test-Elevated))")

# The state file is how `-Status` and `-Stop` find this process: it is elevated, so its command line
# is unreadable from the session that asks the question.
$statePath = Get-WatchStatePath
New-Item -ItemType Directory -Force -Path $taskRoot | Out-Null
([pscustomobject]@{
        pid = $PID; started = (Get-Date).ToString('s'); seconds = $Seconds
        elevation = (Test-Elevated); log = $LogFile; targets = $targetLabel
    }) | ConvertTo-Json | Set-Content -LiteralPath $statePath -Encoding utf8

$firstSeen = @{}
$handled = @{}
$deadline = (Get-Date).AddSeconds($Seconds)
# When the caller named processes instead of pids, follow iFA across a restart: the plugin restarts
# the IDE itself (self-heal, restart-ifa.ps1), and a watcher pinned to the old pid used to log
# "process gone" and exit - leaving the dialogs of the *new* process (its startup prompts) to a human.
# Measured 2026-09-16: exactly that left an 注意 dialog on screen while a reopened project timed out.
$followByName = (-not $ProcessId.Count)
$lastTargetRefresh = Get-Date
$noTargetSince = $null
$goneLogged = @{}
try {
    while ((Get-Date) -lt $deadline) {
    if ($followByName -and ((Get-Date) - $lastTargetRefresh).TotalSeconds -ge 5) {
        $lastTargetRefresh = Get-Date
        foreach ($name in $ProcessName) {
            foreach ($p in (Get-Process -Name $name -ErrorAction SilentlyContinue)) {
                if (-not @($targets | Where-Object { $_.Id -eq $p.Id }).Count) {
                    $targets.Add([pscustomobject]@{ Id = [uint32]$p.Id; Name = $p.ProcessName })
                    Write-Line ("iFA pid {0} appeared - following it (restart detected)" -f $p.Id)
                    $firstSeen = @{}; $handled = @{}
                }
            }
        }
    }
    $anyAlive = $false
    $dead = @()
    foreach ($t in $targets) {
        $proc = Get-Process -Id $t.Id -ErrorAction SilentlyContinue
        if (-not $proc) {
            if ($followByName) {
                # drop it from the list (adding to $targets while enumerating would throw) and say so
                # once; the 5-second refresh picks up the replacement process by name
                if (-not $goneLogged.ContainsKey($t.Id)) {
                    $goneLogged[$t.Id] = $true
                    Write-Line ("pid {0} is gone" -f $t.Id)
                }
                $dead += $t
            }
            continue
        }
        $anyAlive = $true
        $rows = Get-WindowRows -ProcessId $t.Id -MainWindow $proc.MainWindowHandle
        <#
            Identify the IDE SHELL by its title, not by `Get-Process.MainWindowHandle`.

            Measured 2026-09-16: with iFA's 保存项目... busy mask on screen, MainWindowHandle pointed
            at that mask (a window that is visible and, crucially, *enabled*), so "the main window is
            disabled" - the signal that says a modal is blocking the IDE - read as false and the
            watcher politely ignored the real 项目自动备份失败 dialog that was blocking everything.
            The shell is the one whose title starts with "iFA Evolution"; it is both the window that
            must never be touched and the window whose disabled state tells us a modal is up.
        #>
        $shell = @($rows | Where-Object { $_.Responsive -and $_.Visible -and "$($_.Title)".StartsWith('iFA Evolution') } |
            Select-Object -First 1)
        $shellHwnd = if ($shell) { $shell[0].Handle } else { $proc.MainWindowHandle }
        $mainDisabled = ($shellHwnd -ne [IntPtr]::Zero) -and (-not [IfaWin]::IsWindowEnabled($shellHwnd))

        foreach ($r in $rows) {
            # the shell (however it was found) is never a dialog - and neither is whatever
            # MainWindowHandle claims, since that is the same window in the normal case
            $r.IsMain = $r.IsMain -or ($r.Handle -eq $shellHwnd)
            $h = $r.Handle
            if (-not $r.Responsive) {
                $key = "$h"
                if (-not $firstSeen.ContainsKey("busy:$key")) {
                    $firstSeen["busy:$key"] = Get-Date
                    Write-Line ("hwnd={0} did not answer WM_GETTEXT in 250ms (busy thread) - skipped" -f $h)
                }
                continue
            }
            # --- is this a dialog we may touch? -----------------------------------------------
            $isDialog = $r.Visible -and $r.Enabled -and (-not $r.IsMain) -and "$($r.Title)".Trim()
            if ($isDialog) { $isDialog = -not "$($r.Title)".StartsWith('iFA Evolution') }
            # transient progress overlays close themselves; leave them alone
            if ($isDialog -and "$($r.Title)" -match '^(正在|Loading|Progress|进度)') { $isDialog = $false }
            if ($isDialog -and "$($r.Title)" -match '^(保存项目|打开项目|下载|上传|编译工程)') { $isDialog = $false }
            # A BusyMaskThread window is usually a progress overlay ("保存项目..."), never a question -
            # unless its title is a real dialog title like 编译, which is reported the same way.
            if ($isDialog -and $r.Class -like '*BusyMaskThread*' -and "$($r.Title)" -notmatch '^(编译|失败|注意|错误|警告)') { $isDialog = $false }
            <#
                Modality was the only signal at first: "the shell is disabled" means a modal is up.
                Measured 2026-09-17, that misses iFA's MODELESS dialogs - 设备扫描 (the device scan
                window) leaves the shell enabled and stayed on screen through a whole test run, which
                is exactly the kind of leftover this watcher exists to clear. The second signal is
                ownership: an IDE dialog is owned by the shell window (owner == the shell's handle),
                while unrelated windows have no owner. Both keep the shell itself untouchable.
            #>
            $ownedByShell = ($r.Owner -ne [IntPtr]::Zero) -and ($null -ne $shell) -and ($r.Owner -eq $shell[0].Handle)
            if ($isDialog -and -not $IgnoreMainDisabled -and -not $mainDisabled -and -not $ownedByShell) { $isDialog = $false }

            $key = "$h"
            if (-not $isDialog) { $firstSeen.Remove($key) | Out-Null; continue }

            if (-not $firstSeen.ContainsKey($key)) {
                $firstSeen[$key] = Get-Date
                Write-Line ("DIALOG pid={0} hwnd={1} class={2} title='{3}'" -f $t.Id, $h, $r.Class, $r.Title)
                foreach ($c in [IfaWin]::Children($h)) { Write-Line ("           child: {0}" -f $c) }
                Write-Line ("           mainDisabled={0} - waiting {1}s before acting" -f $mainDisabled, $DwellSeconds)
                continue
            }
            if (-not $Dismiss) { continue }
            if ($handled.ContainsKey($key)) { continue }
            if (((Get-Date) - $firstSeen[$key]).TotalSeconds -lt $DwellSeconds) { continue }

            $handled[$key] = $true
            $closed = $false
            $attempts = @()
            if ($r.IsStandard) {
                # a normal Win32 dialog: click its button, never a keystroke
                foreach ($label in $AutoClickButtons) {
                    $attempts += "BM_CLICK '$label'"
                    if ([IfaWin]::ClickButton($h, $label)) {
                        Write-Line ("           clicked '{0}'" -f $label)
                        $closed = $true
                        break
                    }
                }
                if (-not $closed) { $attempts += '(no allowed button)' }
            }
            else {
                # iFA's WPF dialog: RETURN (default button - "save"/"OK"), then ESCAPE (cancel),
                # then WM_SYSCOMMAND/SC_CLOSE (the title-bar X, i.e. cancel).
                $sequence = @(
                    @{ name = 'VK_RETURN (default button)'; run = { [IfaWin]::Key($h, [IfaWin]::VK_RETURN) } }
                    @{ name = 'VK_ESCAPE (cancel)'; run = { [IfaWin]::Key($h, [IfaWin]::VK_ESCAPE) } }
                    @{ name = 'SC_CLOSE (title-bar X = cancel)'; run = { [IfaWin]::Close($h) } }
                )
                foreach ($a in $sequence) {
                    $attempts += $a.name
                    Write-Line ("           posting {0}" -f $a.name)
                    & $a.run
                    Start-Sleep -Milliseconds 900
                    if (-not [IfaWin]::IsWindow($h)) {
                        Write-Line ("           closed by {0}" -f $a.name)
                        $closed = $true
                        break
                    }
                }
            }
            if (-not $closed) {
                Write-Line ("           STILL OPEN after {0} - needs a human" -f ($attempts -join ' -> '))
            }
        }
    }
    foreach ($t in $dead) { [void]$targets.Remove($t) }
    if (-not $anyAlive) {
        if (-not $followByName) { Write-Line 'process gone'; break }
        # watching by name: iFA may simply be restarting. Give it two minutes before giving up.
        if (-not $noTargetSince) { $noTargetSince = Get-Date; Write-Line 'no iFA process - waiting for it to come back' }
        elseif (((Get-Date) - $noTargetSince).TotalSeconds -gt 120) { Write-Line 'process gone for 120s'; break }
    }
    else { $noTargetSince = $null }
    Start-Sleep -Milliseconds 350
    }
}
catch {
    # A watcher that dies silently is worse than no watcher, so the reason always lands in the log.
    Write-Line ("watcher error: {0} @ line {1}" -f $_.Exception.Message, $_.InvocationInfo.ScriptLineNumber)
}
finally {
    Remove-Item -LiteralPath $statePath -Force -ErrorAction SilentlyContinue
}

Write-Line ("watcher finished ({0} dialog(s) handled)" -f $handled.Count)
