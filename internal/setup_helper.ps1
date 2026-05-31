# setup_helper.ps1
$ErrorActionPreference = 'Stop'

# Set console window title
try { $Host.UI.RawUI.WindowTitle = "Universal Video Downloader - Setup" } catch {}

# Helper to write responsive wide headers
function Write-Header($text) {
    $width = 100 # Default to a nice wide size
    try {
        if ([Console]::WindowWidth -gt 0) {
            $width = [Console]::WindowWidth - 2
        }
    } catch {
        try {
            if ($Host.UI.RawUI -and $Host.UI.RawUI.WindowSize) {
                $width = $Host.UI.RawUI.WindowSize.Width - 2
            }
        } catch {}
    }
    # Keep within safe bounds
    if ($width -lt 50) { $width = 50 }
    if ($width -gt 150) { $width = 150 }
    
    Write-Host ("=" * $width) -ForegroundColor Yellow
    $leftPad = [int](($width - $text.Length) / 2)
    if ($leftPad -lt 0) { $leftPad = 0 }
    Write-Host ((" " * $leftPad) + $text) -ForegroundColor Yellow
    Write-Host ("=" * $width) -ForegroundColor Yellow
}

# Create directories with styled header
Clear-Host
Write-Header "INITIALIZING DIRECTORIES"
Write-Host " Creating required folders..."
$dirs = @("downloads", "internal\cache", "internal\logs", "internal\runtime")
foreach ($dir in $dirs) {
    if (-not (Test-Path $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
}
Write-Host " Folder structure initialized."
Start-Sleep -Seconds 1

function Start-DownloadWithProgress($Url, $Path, $Name) {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $request = [System.Net.HttpWebRequest]::Create($Url)
    $request.UserAgent = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36'
    $request.Timeout = 600000 # 10 minutes timeout
    $response = $request.GetResponse()
    $totalBytes = $response.ContentLength
    $stream = $response.GetResponseStream()
    $fileStream = [System.IO.File]::Create($Path)
    $buffer = New-Object byte[] 65536
    $totalRead = 0
    $start = [DateTime]::Now
    $lastUpdate = [DateTime]::MinValue

    while ($true) {
        $bytesRead = $stream.Read($buffer, 0, $buffer.Length)
        $isEOF = ($bytesRead -eq 0)
        
        if (-not $isEOF) {
            $fileStream.Write($buffer, 0, $bytesRead)
            $totalRead += $bytesRead
        }
        
        # Throttle UI updates to once every 2 seconds, or at the end of the download
        $now = [DateTime]::Now
        if (($now - $lastUpdate).TotalSeconds -ge 2 -or $isEOF -or $totalRead -eq $totalBytes) {
            $lastUpdate = $now
            
            $percent = 0
            if ($totalBytes -gt 0) { $percent = [int](($totalRead / $totalBytes) * 100) }
            $elapsed = ($now - $start).TotalSeconds
            $speedBytes = 0.0
            if ($elapsed -gt 0) { $speedBytes = $totalRead / $elapsed }
            $speedStr = '0 KB/s'
            if ($speedBytes -ge 1MB) { $speedStr = "$([Math]::Round($speedBytes / 1MB, 1)) MB/s" }
            elseif ($speedBytes -ge 1KB) { $speedStr = "$([Math]::Round($speedBytes / 1KB, 1)) KB/s" }
            
            $etaStr = 'Calculating...'
            if ($speedBytes -gt 0 -and $totalBytes -gt 0) {
                $t = [TimeSpan]::FromSeconds(($totalBytes - $totalRead) / $speedBytes)
                $etaStr = "$($t.Minutes)m $($t.Seconds)s"
                if ($t.TotalHours -ge 1) { $etaStr = "$([Math]::Floor($t.TotalHours))h $($t.Minutes)m $($t.Seconds)s" }
            }
            
            $readMB = [Math]::Round($totalRead / 1MB, 1)
            $totalMB = [Math]::Round($totalBytes / 1MB, 1)
            $barWidth = 20
            $filledCount = [int]($percent / 100 * $barWidth)
            if ($filledCount -gt $barWidth) { $filledCount = $barWidth }
            $bar = ('#' * $filledCount) + ('-' * ($barWidth - $filledCount))
            
            Clear-Host
            Write-Header "DOWNLOADING RUNTIME"
            Write-Host " Title: $Name"
            Write-Host " Task:  Downloading package..."
            Write-Host ""
            Write-Host " Progress: [$bar] $percent%"
            Write-Host " Size:     $readMB MB / $totalMB MB"
            Write-Host " Speed:    $speedStr"
            Write-Host " ETA:      $etaStr"
            Write-Host ""
        }
        
        if ($isEOF) { break }
    }
    $fileStream.Close()
    $stream.Close()
    $response.Close()
}

try {
    if (-not (Test-Path 'internal\runtime\yt-dlp.exe')) {
        Start-DownloadWithProgress 'https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp.exe' 'internal\runtime\yt-dlp.exe' 'yt-dlp.exe'
    }
    if (-not (Test-Path 'internal\runtime\ffmpeg.exe')) {
        Start-DownloadWithProgress 'https://github.com/ffbinaries/ffbinaries-prebuilt/releases/download/v6.1/ffmpeg-6.1-win-64.zip' 'internal\ffmpeg.zip' 'ffmpeg.zip'
        Clear-Host
        Write-Header "EXTRACTING RUNTIME"
        Write-Host "Extracting ffmpeg.exe..."
        Expand-Archive -Path 'internal\ffmpeg.zip' -DestinationPath 'internal\runtime' -Force
        Remove-Item -Path 'internal\ffmpeg.zip' -Force | Out-Null
    }
    if (-not (Test-Path 'internal\runtime\ffprobe.exe')) {
        Start-DownloadWithProgress 'https://github.com/ffbinaries/ffbinaries-prebuilt/releases/download/v6.1/ffprobe-6.1-win-64.zip' 'internal\ffprobe.zip' 'ffprobe.zip'
        Clear-Host
        Write-Header "EXTRACTING RUNTIME"
        Write-Host "Extracting ffprobe.exe..."
        Expand-Archive -Path 'internal\ffprobe.zip' -DestinationPath 'internal\runtime' -Force
        Remove-Item -Path 'internal\ffprobe.zip' -Force | Out-Null
    }
    
    Clear-Host
    Write-Header "VERIFICATION STATUS"
    
    try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}
    
    $tick = [char]0x2705
    $cross = [char]0x274C
    
    $ytStatus = "$cross yt-dlp Missing"
    if (Test-Path 'internal\runtime\yt-dlp.exe') { $ytStatus = "$tick yt-dlp Installed" }
    
    $ffmpegStatus = "$cross ffmpeg Missing"
    if (Test-Path 'internal\runtime\ffmpeg.exe') { $ffmpegStatus = "$tick ffmpeg Installed" }
    
    $ffprobeStatus = "$cross ffprobe Missing"
    if (Test-Path 'internal\runtime\ffprobe.exe') { $ffprobeStatus = "$tick ffprobe Installed" }
    
    Write-Host $ytStatus
    Write-Host $ffmpegStatus
    Write-Host $ffprobeStatus
    Write-Host ""
    
    if ((Test-Path 'internal\runtime\yt-dlp.exe') -and (Test-Path 'internal\runtime\ffmpeg.exe') -and (Test-Path 'internal\runtime\ffprobe.exe')) {
        Write-Host "Setup Complete successfully!" -ForegroundColor Green
        exit 0
    } else {
        Write-Host "Setup Failed: One or more components could not be installed." -ForegroundColor Red
        exit 1
    }
} catch {
    Write-Host "An error occurred during setup: $_" -ForegroundColor Red
    exit 1
}
