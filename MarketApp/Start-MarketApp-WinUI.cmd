@echo off
where pwsh.exe >nul 2>&1
if errorlevel 1 (
    echo PowerShell 7 is required by the DeployR worker. Install it and try again.
    pause
    exit /b 1
)
if not exist "%~dp0WinUI\artifacts\win-x64\DeployRMarket.exe" (
    echo Build the WinUI app first by running Build-WinUI.ps1.
    pause
    exit /b 1
)
start "" "%~dp0WinUI\artifacts\win-x64\DeployRMarket.exe"
