@echo off
REM Double-click me. Asks for administrator rights once (UAC), then runs Install-PlanB-MT7925-WiFi.ps1.
setlocal
cd /d "%~dp0"
set "BATFILE=%~f0"
set "HERE=%~dp0."
set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if exist "%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe" set "PS=%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe"

net session >nul 2>&1
if not errorlevel 1 goto :admin
echo Asking for administrator rights...
"%PS%" -NoProfile -Command "Start-Process -FilePath $env:BATFILE -Verb RunAs"
exit /b

:admin

REM Files copied from the internet carry a "blocked" mark; clear it for this folder.
"%PS%" -NoProfile -ExecutionPolicy Bypass -Command "Get-ChildItem -LiteralPath $env:HERE -Recurse -File | Unblock-File -ErrorAction SilentlyContinue"
"%PS%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0Install-PlanB-MT7925-WiFi.ps1" %*
echo.
pause
