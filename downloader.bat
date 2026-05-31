@echo off
chcp 65001 >nul
setlocal
cd /d "%~dp0"

REM Verify runtime
if not exist "internal\runtime\yt-dlp.exe" (
    echo Error: yt-dlp.exe is missing. Run setup.bat first.
    pause
    exit /b 1
)
if not exist "internal\runtime\ffmpeg.exe" (
    echo Error: ffmpeg.exe is missing. Run setup.bat first.
    pause
    exit /b 1
)
if not exist "internal\runtime\ffprobe.exe" (
    echo Error: ffprobe.exe is missing. Run setup.bat first.
    pause
    exit /b 1
)

REM Start Downloader in a clean PowerShell session
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0internal\downloader.ps1"
