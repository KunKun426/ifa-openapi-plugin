#!/usr/bin/env pwsh
<#
.SYNOPSIS
    Install the iFA OpenAPI plugin into Codex, from the unpacked package folder.

.DESCRIPTION
    Intended for the recipient of the zip: double-click 安装.cmd, or run this script. It

      1. checks PowerShell 7+ and that `codex` is on PATH,
      2. registers the package folder as a local marketplace (`codex plugin marketplace add`),
      3. installs the plugin (`codex plugin add ifa-openapi@ifa-openapi-plugin`),
      4. if iFA is running, runs `doctor` so the user knows immediately whether the endpoint answers,
      5. prints what to do next (open a new Codex session so the skill loads).

    It is idempotent: re-running it re-registers the same marketplace and updates the plugin.

.EXAMPLE
    pwsh -NoProfile -File install.ps1
    pwsh -NoProfile -File install.ps1 -SkipDoctor
#>
[CmdletBinding()]
param(
    # the folder that holds .agents/ and plugins/ - defaults to the folder this script sits in
    [string]$PackageRoot = $PSScriptRoot,
    [string]$MarketplaceName = 'ifa-openapi-plugin',
    [string]$PluginName = 'ifa-openapi',
    [switch]$SkipDoctor
)
$ErrorActionPreference = 'Stop'

function Say($text) { Write-Host "`n== $text" -ForegroundColor Cyan }
function Ok($text) { Write-Host "  [ok]   $text" -ForegroundColor Green }
function Warn($text) { Write-Host "  [warn] $text" -ForegroundColor Yellow }

Say '检查环境'
if ($PSVersionTable.PSVersion.Major -lt 7) { throw '需要 PowerShell 7+（pwsh）。Windows PowerShell 5.1 加载不了插件的程序集。' }
Ok ("PowerShell {0}" -f $PSVersionTable.PSVersion)

$manifest = Join-Path $PackageRoot 'plugins\ifa-openapi\.codex-plugin\plugin.json'
if (-not (Test-Path -LiteralPath $manifest)) { throw "这个目录看起来不是解压出来的插件包（找不到 plugins\ifa-openapi\.codex-plugin\plugin.json）：$PackageRoot" }
$version = (Get-Content -LiteralPath $manifest -Raw | ConvertFrom-Json).version
Ok ("插件包 {0}" -f $version)

$codex = Get-Command codex -ErrorAction SilentlyContinue
if (-not $codex) { throw 'PATH 里找不到 `codex` 命令。请先安装 Codex 桌面版，或从它的安装目录运行本脚本。' }
Ok ("codex {0}" -f $codex.Source)

Say '注册本地插件市场'
$marketOut = & codex plugin marketplace add $PackageRoot 2>&1
$marketRc = $LASTEXITCODE
$marketText = ($marketOut | Out-String).Trim()
if ($marketRc -eq 0) { Ok '市场已注册' }
elseif ($marketText -match 'already added|already exists|已添加') {
    <#
        The name is taken by a *different* folder - usually because the package was moved after the
        first install, and the old registration now points at nothing. `plugin add` would still
        "work" off the stale source, which is worse than failing: say exactly what to do instead.
    #>
    Warn "市场名 '$MarketplaceName' 已被另一个目录注册（通常是包被移动过）。"
    Warn "先移除旧注册再重跑本脚本："
    Write-Host  ("    codex plugin marketplace remove {0}" -f $MarketplaceName)
    Write-Host  ("    codex plugin marketplace add `"{0}`"" -f $PackageRoot)
    Write-Host '  （想先看旧注册指向哪里：codex plugin marketplace list）'
    exit 1
}
elseif ($marketRc -ne 0) {
    $marketOut | ForEach-Object { Write-Host "  $_" }
    throw "marketplace add 失败（exit $marketRc）"
}

Say '安装插件'
$addOut = & codex plugin add "$PluginName@$MarketplaceName" 2>&1
if ($LASTEXITCODE -ne 0) {
    $addOut | ForEach-Object { Write-Host "  $_" }
    throw "插件安装失败（exit $LASTEXITCODE）"
}
$addOut | ForEach-Object { Write-Host "  $_" }
Ok ("插件已安装：{0}" -f $version)

if (-not $SkipDoctor) {
    Say '检查 iFA 是否在线（iFA 没开就跳过这一步）'
    $ifaScript = Join-Path $PackageRoot 'plugins\ifa-openapi\scripts\ifa.ps1'
    $probe = & pwsh -NoProfile -File $ifaScript doctor 2>&1 | Out-String
    ($probe.Trim() -split "`n") | ForEach-Object { Write-Host "  $_" }
    if ($probe -match '\[ok\]\s+endpoint') { Ok 'iFA 的 OpenAPI 端点可以访问' }
    else { Warn '现在连不上 iFA（没打开软件、或它的 OpenAPI 模块没起来）。打开 iFA 后再跑一次上面这条 doctor 即可。' }
}

Say '下一步'
Write-Host '  1. 在 Codex 里开一个新会话（技能只在新会话加载）。'
Write-Host '  2. 直接说人话，例如："看看 iFA 现在打开了哪个工程，都有哪些设备。"'
Write-Host '  3. 想少点手工步骤，可以先运行（各弹一次 UAC，之后就不再弹）：'
Write-Host ("     pwsh -File `"{0}\plugins\ifa-openapi\scripts\restart-ifa.ps1`" -RegisterTask" -f $PackageRoot)
Write-Host ("     pwsh -File `"{0}\plugins\ifa-openapi\scripts\ifa.ps1`" watch-popups register" -f $PackageRoot)
Write-Host ''
Write-Host '  细节看 安装说明.md，或插件内的 skills\ifa-openapi\references\00-quick-start.md。'
