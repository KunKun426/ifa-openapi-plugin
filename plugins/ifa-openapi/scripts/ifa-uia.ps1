<#
.SYNOPSIS
    Opt-in WPF UI Automation (UIA) inspector for Inovance iFA Evolution (PowerShell 5.1 & 7).

.DESCRIPTION
    Empirical boundary measured on iFA Evolution V1R5C3B5.R.2 (2026-12-26):
      * Bin\iFA.exe runs elevated. A NON-elevated shell can read the top-level window title/class
        only (UIA direct children = 0, descendants = 0 due to Windows UIPI).
      * Run this script from an elevated shell (same integrity level as iFA) to inspect menus,
        trees, and controls for IDE-only operations (e.g. HMI start page, button events, IO/servo
        configuration). It never sends clicks unless -InvokeName is explicitly supplied.

.EXAMPLE
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts/ifa-uia.ps1 -DumpTree -MaxDepth 3
#>
[CmdletBinding()]
param(
    [string]$ProcessName = 'iFA',
    [switch]$DumpTree,
    [int]$MaxDepth = 3,
    [int]$MaxNodes = 200,
    [string]$InvokeName = '',
    [switch]$Confirm
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes

$isElevated = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator
)

$proc = Get-Process -Name $ProcessName -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $proc) {
    throw "Process '$ProcessName' is not running."
}
if ($proc.MainWindowHandle -eq [IntPtr]::Zero) {
    throw "Process '$ProcessName' (PID $($proc.Id)) has no visible MainWindowHandle."
}

$root = [System.Windows.Automation.AutomationElement]::FromHandle($proc.MainWindowHandle)
$walker = [System.Windows.Automation.TreeWalker]::ControlViewWalker

function Get-TreeItems {
    param($El, [int]$Depth, [System.Collections.Generic.List[object]]$Out)
    if ($Out.Count -ge $MaxNodes) { return }
    $cur = $El.Current
    $Out.Add([pscustomobject]@{
        Depth       = $Depth
        ControlType = $cur.ControlType.ProgrammaticName
        Name        = $cur.Name
        AutomationId = $cur.AutomationId
        ClassName   = $cur.ClassName
        IsEnabled   = $cur.IsEnabled
    })
    if ($Depth -ge $MaxDepth) { return }
    $child = $walker.GetFirstChild($El)
    while ($null -ne $child -and $Out.Count -lt $MaxNodes) {
        Get-TreeItems -El $child -Depth ($Depth + 1) -Out $Out
        $child = $walker.GetNextSibling($child)
    }
}

if ($InvokeName) {
    if (-not $isElevated) {
        throw "Refusing -InvokeName from non-elevated session (Windows UIPI blocks cross-integrity UIA invokes)."
    }
    if (-not $Confirm) {
        throw "Refusing -InvokeName without explicit -Confirm switch."
    }
    $cond = New-Object System.Windows.Automation.PropertyCondition(
        [System.Windows.Automation.AutomationElement]::NameProperty, $InvokeName
    )
    $target = $root.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $cond)
    if (-not $target) { throw "No UIA descendant named '$InvokeName' found." }
    $pattern = $target.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern)
    $pattern.Invoke()
    [pscustomobject]@{ invoked = $true; name = $InvokeName; elevated = $isElevated } | ConvertTo-Json
    exit 0
}

$items = [System.Collections.Generic.List[object]]::new()
Get-TreeItems -El $root -Depth 0 -Out $items
$uipiBlocked = (-not $isElevated -and $items.Count -le 1)

[pscustomobject]@{
    pid         = $proc.Id
    process     = $proc.ProcessName
    title       = $proc.MainWindowTitle
    elevated    = $isElevated
    uipiBlocked = $uipiBlocked
    nodeCount   = $items.Count
    truncated   = ($items.Count -ge $MaxNodes)
    note        = if ($uipiBlocked) { 'Non-elevated shell sees 0 UIA descendants under elevated iFA (UIPI). Run elevated to inspect child controls.' } else { '' }
    nodes       = $items
} | ConvertTo-Json -Depth 5
