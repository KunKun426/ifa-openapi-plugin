@echo off
rem Double-click entry point: install the iFA OpenAPI plugin into Codex.
setlocal
where pwsh >nul 2>nul
if errorlevel 1 (
  echo PowerShell 7 ^(pwsh^) was not found. Install it from https://aka.ms/powershell and run this again.
  pause
  exit /b 1
)
pwsh -NoProfile -ExecutionPolicy Bypass -File "%~dp0install.ps1"
echo.
pause
