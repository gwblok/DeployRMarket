@echo off
where pwsh.exe >nul 2>&1
if errorlevel 1 (
    echo PowerShell 7 is required. Install it and try again.
    pause
    exit /b 1
)
pwsh.exe -NoLogo -NoProfile -STA -File "%~dp0MarketApp.ps1"
if errorlevel 1 pause
