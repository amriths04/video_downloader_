@echo off
chcp 65001 >nul
setlocal
cd /d "%~dp0"

powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0internal\setup_helper.ps1"
if %errorlevel% neq 0 (
    echo.
    echo Setup encountered an error.
    pause
    exit /b 1
)

pause
exit /b 0
