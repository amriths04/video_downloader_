# Universal Video Downloader - Core Client Engine (V1)
# Written in PowerShell. Runs on Windows PC natively.

$ErrorActionPreference = "Stop"

# Emojis as Unicode character sequences to prevent encoding parsing errors in standard console sessions
$tick = [char]0x2705
$cross = [char]0x274C

# Enable UTF8 output encoding for emojis
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}

# Set console window title
try { $Host.UI.RawUI.WindowTitle = "Universal Video Downloader" } catch {}

# Helpers
function Format-FileSize($bytes) {
    if (-not $bytes -or $bytes -eq 0) { return 'Unknown' }
    if ($bytes -ge 1GB) { return "$([Math]::Round($bytes / 1GB, 1)) GB" }
    return "$([Math]::Round($bytes / 1MB, 1)) MB"
}

function Format-Duration($seconds) {
    if (-not $seconds -or $seconds -eq 0) { return 'Unknown' }
    $t = [TimeSpan]::FromSeconds($seconds)
    if ($t.TotalHours -ge 1) {
        return "$([Math]::Floor($t.TotalHours))h $($t.Minutes)m $($t.Seconds)s"
    }
    return "$($t.Minutes)m $($t.Seconds)s"
}

function Get-FriendlyCodec($codec) {
    if (-not $codec -or $codec -eq 'none') { return 'None' }
    if ($codec -match '^avc1') { return 'H.264' }
    if ($codec -match '^vp09' -or $codec -eq 'vp9') { return 'VP9' }
    if ($codec -match '^av01') { return 'AV1' }
    if ($codec -match '^mp4a' -or $codec -eq 'aac') { return 'AAC' }
    if ($codec -eq 'opus') { return 'Opus' }
    if ($codec -eq 'mp3') { return 'MP3' }
    return $codec.ToUpper()
}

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

# Ensure log directory and log file exist
if (-not (Test-Path "internal\logs")) { New-Item -ItemType Directory -Path "internal\logs" | Out-Null }
$logFile = "internal\logs\downloader.log"
Clear-Content -Path $logFile -ErrorAction SilentlyContinue

# State Machine Variables
$state = 1
$url = ""
$videoInfo = $null
$availableQualities = @()
$selectedFormat = $null
$downloadedFile = ""
$hasRetried = $false

while ($true) {
    # ----------------------------------------------------
    # SCREEN 1: Paste Video URL
    # ----------------------------------------------------
    if ($state -eq 1) {
        Clear-Host
        Write-Header "UNIVERSAL VIDEO DOWNLOADER"
        Write-Host " Optimized for YouTube, Hotstar and other sites"
        Write-Host ""
        Write-Host " Paste Video URL:"
        Write-Host " > " -NoNewline
        $url = Read-Host
        $url = $url.Trim()
        
        if ([string]::IsNullOrWhiteSpace($url)) {
            Write-Host "URL cannot be empty!" -ForegroundColor Red
            Start-Sleep -Seconds 1
        } else {
            $state = 2 # Advance to analysis
        }
    }
    
    # ----------------------------------------------------
    # SCREEN 2: Analyzing Video
    # ----------------------------------------------------
    elseif ($state -eq 2) {
        Clear-Host
        Write-Header "ANALYZING VIDEO"
        Write-Host " > Fetching Metadata..."
        Write-Host " > Fetching Formats..."
        Write-Host " > Calculating Estimated Sizes..."
        Write-Host " > Preparing Download Options..."
        
        # Invoke yt-dlp to get JSON dump
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = "internal\runtime\yt-dlp.exe"
        $psi.Arguments = "-J `"$url`" --no-playlist --cache-dir internal\cache"
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $false
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        
        $proc = New-Object System.Diagnostics.Process
        $proc.StartInfo = $psi
        
        $jsonOutput = New-Object System.Text.StringBuilder
        
        try {
            $proc.Start() | Out-Null
            # Read stdout
            while (-not $proc.StandardOutput.EndOfStream) {
                $jsonOutput.AppendLine($proc.StandardOutput.ReadLine()) | Out-Null
            }
            # Read stderr if any error (stderr is not redirected to prevent deadlock)
            $err = ""
            $proc.WaitForExit()
            
            if ($proc.ExitCode -ne 0 -or [string]::IsNullOrWhiteSpace($jsonOutput.ToString())) {
                throw "yt-dlp exited with code $($proc.ExitCode): $err"
            }
            
            $videoInfo = $jsonOutput.ToString() | ConvertFrom-Json
            
            # Formats Processing
            $allFormats = $videoInfo.formats
            # Filter video formats (including pre-merged)
            $videoFormats = $allFormats | Where-Object { $_.vcodec -and $_.vcodec -ne 'none' }
            # Filter audio formats (only audio)
            $audioFormats = $allFormats | Where-Object { $_.acodec -and $_.acodec -ne 'none' -and ($_.vcodec -eq 'none' -or -not $_.vcodec) }
            
            # Find best audio format
            $bestAudio = $audioFormats | Sort-Object @{Expression={$_.abr}; Descending=$true}, @{Expression={$_.tbr}; Descending=$true} | Select-Object -First 1
            
            # Group video formats by height class
            $groupedVideos = @{}
            foreach ($f in $videoFormats) {
                $h = 0
                if ($f.height) {
                    $h = $f.height
                    # Vertical video check (min of width/height representing shorter dimension)
                    if ($f.width -and $f.width -lt $f.height) { $h = $f.width }
                }
                if ($h -gt 0) {
                    if (-not $groupedVideos.ContainsKey($h)) {
                        $groupedVideos[$h] = @()
                    }
                    $groupedVideos[$h] += $f
                }
            }
            
            $availableQualities = @()
            # Sort heights descending
            $heights = $groupedVideos.Keys | Sort-Object -Descending
            
            $isFirst = $true
            foreach ($height in $heights) {
                # Choose best video format for this height (highest total/video bitrate)
                $bestVideoForHeight = $groupedVideos[$height] | Sort-Object @{Expression={$_.tbr}; Descending=$true}, @{Expression={$_.vbr}; Descending=$true} | Select-Object -First 1
                
                # Size estimation
                $size = $bestVideoForHeight.filesize
                if (-not $size -and $bestVideoForHeight.filesize_approx) { $size = $bestVideoForHeight.filesize_approx }
                
                $vcodec = $bestVideoForHeight.vcodec
                $acodec = "None"
                $formatStr = $bestVideoForHeight.format_id
                
                if ($bestVideoForHeight.acodec -and $bestVideoForHeight.acodec -ne 'none') {
                    # Already merged
                    $acodec = $bestVideoForHeight.acodec
                } elseif ($bestAudio) {
                    # Separated video + audio
                    $acodec = $bestAudio.acodec
                    $formatStr = "$($bestVideoForHeight.format_id)+$($bestAudio.format_id)"
                    
                    $audioSize = $bestAudio.filesize
                    if (-not $audioSize -and $bestAudio.filesize_approx) { $audioSize = $bestAudio.filesize_approx }
                    if ($size -and $audioSize) { $size = $size + $audioSize }
                }
                
                $container = $bestVideoForHeight.ext
                if (-not $container) { $container = "mp4" }
                
                $name = "$($height)p"
                $isBest = $false
                if ($isFirst) {
                    $name = "$($height)p (Best Quality)"
                    $isBest = $true
                    $isFirst = $false
                }
                
                $availableQualities += [PSCustomObject]@{
                    Name = $name
                    FormatId = $formatStr
                    Height = $height
                    Size = $size
                    VideoCodec = $vcodec
                    AudioCodec = $acodec
                    Container = $container
                    IsBest = $isBest
                    VideoFormat = $bestVideoForHeight
                }
            }
            
            $state = 3 # Go to interactive quality selection
        }
        catch {
            Write-Host ""
            Write-Host " X Unsupported URL or Analysis Failed" -ForegroundColor Red
            Write-Host " Error Details: $_" -ForegroundColor DarkGray
            Write-Host ""
            Write-Host " Press any key to go back..."
            [Console]::ReadKey($true) | Out-Null
            $state = 1
        }
    }
    
    # ----------------------------------------------------
    # SCREEN 3: Choose Quality (Arrow Key Menu)
    # ----------------------------------------------------
    elseif ($state -eq 3) {
        $index = 0
        $menuDone = $false
        $goBack = $false
        
        while (-not $menuDone) {
            Clear-Host
            Write-Header "CHOOSE QUALITY"
            Write-Host " Title: $($videoInfo.title)"
            Write-Host ""
            Write-Host " Select Quality:"
            
            # Print menu options
            for ($i = 0; $i -lt $availableQualities.Count; $i++) {
                $prefix = "  "
                if ($i -eq $index) {
                    $prefix = "> "
                }
                $name = $availableQualities[$i].Name
                if ($availableQualities[$i].IsBest) {
                    if ($i -eq $index) {
                        Write-Host "$prefix$name" -ForegroundColor Cyan
                    } else {
                        Write-Host "$prefix$name" -ForegroundColor Cyan
                    }
                } else {
                    if ($i -eq $index) {
                        Write-Host "$prefix$name" -ForegroundColor Green
                    } else {
                        Write-Host "$prefix$name"
                    }
                }
            }
            
            Write-Host ""
            # Print dynamically updated details underneath the menu
            $current = $availableQualities[$index]
            Write-Host " Size:      $(Format-FileSize $current.Size)"
            Write-Host " Duration:  $(Format-Duration $videoInfo.duration)"
            Write-Host " Video:     $(Get-FriendlyCodec $current.VideoCodec)"
            Write-Host " Audio:     $(Get-FriendlyCodec $current.AudioCodec)"
            Write-Host " Container: $($current.Container.ToUpper())"
            if ($current.IsBest) {
                Write-Host " Reason:    Highest Quality Available" -ForegroundColor Green
            }
            
            Write-Host ""
            Write-Host " Up/Down Navigate   [Enter] Select   [Esc] Back" -ForegroundColor DarkGray
            
            # Read single keypress
            $key = [Console]::ReadKey($true)
            if ($key.Key -eq [ConsoleKey]::DownArrow) {
                $index = ($index + 1) % $availableQualities.Count
            } elseif ($key.Key -eq [ConsoleKey]::UpArrow) {
                $index = ($index - 1 + $availableQualities.Count) % $availableQualities.Count
            } elseif ($key.Key -eq [ConsoleKey]::Enter) {
                $selectedFormat = $availableQualities[$index]
                $menuDone = $true
            } elseif ($key.Key -eq [ConsoleKey]::Escape) {
                $menuDone = $true
                $goBack = $true
            }
        }
        
        if ($goBack) {
            $state = 1 # Back to URL paste screen
        } else {
            $state = 4 # Advance to Summary
        }
    }
    
    # ----------------------------------------------------
    # SCREEN 4: Download Summary
    # ----------------------------------------------------
    elseif ($state -eq 4) {
        Clear-Host
        Write-Header "DOWNLOAD SUMMARY"
        
        Write-Host " Title:         $($videoInfo.title)"
        Write-Host " Quality:       $($selectedFormat.Name)"
        Write-Host " Size:          $(Format-FileSize $selectedFormat.Size)"
        Write-Host " Duration:      $(Format-Duration $videoInfo.duration)"
        Write-Host " Location:      downloads\"
        Write-Host ""
        Write-Host " [ Enter ] Download" -ForegroundColor Green
        Write-Host " [ Esc   ] Back" -ForegroundColor Red
        
        $key = [Console]::ReadKey($true)
        if ($key.Key -eq [ConsoleKey]::Enter) {
            $state = 5 # Go to download screen
        } elseif ($key.Key -eq [ConsoleKey]::Escape) {
            $state = 3 # Go back to Quality selection
        }
    }
    
    # ----------------------------------------------------
    # SCREEN 5: Downloading & SCREEN 6: Processing (Merge)
    # ----------------------------------------------------
    elseif ($state -eq 5) {
        Clear-Host
        Write-Header "DOWNLOADING"
        Write-Host " Title: $($videoInfo.title)"
        Write-Host " Task:  Downloading Video..."
        Write-Host ""
        
        $lastTask = "Downloading Video"
        $downloadedFile = ""
        $exitCode = -1
        
        # Prepare yt-dlp arguments
        # Force merge container to mp4 by default if separate video/audio to match MVP format specifications
        $formatIdArg = $selectedFormat.FormatId
        $mergeArg = ""
        if ($selectedFormat.FormatId -match '\+') {
            $mergeArg = "--merge-output-format mp4"
        }
        
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = "internal\runtime\yt-dlp.exe"
        $psi.Arguments = "-f `"$formatIdArg`" $mergeArg --no-playlist `"$url`" -o `"downloads\%(title)s.%(ext)s`" --ffmpeg-location internal\runtime --cache-dir internal\cache"
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $false
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        
        $proc = New-Object System.Diagnostics.Process
        $proc.StartInfo = $psi
        
        try {
            $proc.Start() | Out-Null
            $reader = $proc.StandardOutput
            
            while (-not $reader.EndOfStream) {
                # Check for cancellation
                if ([Console]::KeyAvailable) {
                    $key = [Console]::ReadKey($true)
                    if ($key.Key -eq [ConsoleKey]::Escape) {
                        $proc.Kill()
                        Write-Host "`n Download Cancelled by User." -ForegroundColor Red
                        Start-Sleep -Seconds 1
                        try { $Host.UI.RawUI.WindowTitle = "Universal Video Downloader" } catch {}
                        $state = 4 # Go back to summary
                        break
                    }
                }
                
                $line = $reader.ReadLine()
                Add-Content -Path $logFile -Value $line
                
                # Check task state
                if ($line -match 'Destination:') {
                    if ($line -match '\.(ba|m4a|f140|aac|opus|webm|mp3)\.') {
                        $lastTask = "Downloading Audio"
                    }
                    if ($line -match 'Destination:\s+(.+)') {
                        $downloadedFile = $Matches[1].Trim('"')
                    }
                }
                
                # Check merger state
                if ($line -match '\[Merger\]' -or $line -match 'Merging formats') {
                    if ($line -match 'into "([^"]+)"' -or $line -match 'into\s+(.+)') {
                        $downloadedFile = $Matches[1].Trim('"')
                    }
                    Clear-Host
                    Write-Header "PROCESSING DOWNLOAD"
                    Write-Host " Title: $($videoInfo.title)"
                    Write-Host ""
                    Write-Host " + Video Downloaded" -ForegroundColor Green
                    if ($selectedFormat.FormatId -match '\+') {
                        Write-Host " + Audio Downloaded" -ForegroundColor Green
                    }
                    Write-Host " > Merging Streams... (using ffmpeg)"
                    continue
                }
                
                # Parse progress statistics
                if ($line -match '\[download\]\s+([\d.]+)%\s+of\s+(?:~\s*)?([\d.]+)(\w+)\s+at\s+([^\s]+)\s+ETA\s+([^\s]+)') {
                    $percent = [double]$Matches[1]
                    $speed = $Matches[4]
                    $eta = $Matches[5]
                    
                    # Convert total size to double in MB for math
                    $totalMB = 0.0
                    $numVal = [double]$Matches[2]
                    $unit = $Matches[3].ToLower()
                    if ($unit -eq 'gib' -or $unit -eq 'gb') { $totalMB = $numVal * 1024 }
                    elseif ($unit -eq 'kib' -or $unit -eq 'kb') { $totalMB = $numVal / 1024 }
                    else { $totalMB = $numVal }
                    
                    $downloadedMB = ($percent / 100) * $totalMB
                    $progressStr = "$([Math]::Round($downloadedMB, 1)) MB / $([Math]::Round($totalMB, 1)) MB"
                    
                    # Update window title with progress percentage
                    try { $Host.UI.RawUI.WindowTitle = "[$([int]$percent)%] Downloading..." } catch {}
                    
                    # Drawing progress bar
                    $barWidth = 20
                    $filledCount = [int]($percent / 100 * $barWidth)
                    $bar = ("#" * $filledCount) + ("-" * ($barWidth - $filledCount))
                    
                    Clear-Host
                    Write-Header "DOWNLOADING"
                    Write-Host " Title: $($videoInfo.title)"
                    Write-Host " Task:  $lastTask"
                    Write-Host ""
                    Write-Host " Progress: [$bar] $percent%"
                    Write-Host " Size:     $progressStr"
                    Write-Host " Speed:    Speed: $speed"
                    Write-Host " ETA:      ETA: $eta"
                    Write-Host ""
                    Write-Host " (Press [Esc] to Cancel and Go Back)" -ForegroundColor DarkGray
                }
            }
            
            if ($state -eq 5) {
                $proc.WaitForExit()
                $exitCode = $proc.ExitCode
                $state = 7 # Go to verification screen
            }
        }
        catch {
            Write-Host "`nError during download: $_" -ForegroundColor Red
            Start-Sleep -Seconds 2
            $state = 4
        }
    }
    
    # ----------------------------------------------------
    # SCREEN 7: Verifying Download
    # ----------------------------------------------------
    elseif ($state -eq 7) {
        Clear-Host
        Write-Header "VERIFYING DOWNLOAD"
        Write-Host ""
        
        $validationFailed = $false
        
        # Level 1: Download Exit Code
        Write-Host " > Download Complete..." -NoNewline
        Start-Sleep -Milliseconds 400
        if ($exitCode -eq 0) {
            Write-Host "`r ✅ Download Complete" -ForegroundColor Green
        } else {
            Write-Host "`r ❌ Download Failed" -ForegroundColor Red
            $validationFailed = $true
        }
        
        # Level 2: File Exists & Size > 0
        Write-Host " > File Exists..." -NoNewline
        Start-Sleep -Milliseconds 400
        # If downloadedFile is not captured, find latest modified file in downloads/ matching title
        if (-not $downloadedFile -or -not (Test-Path $downloadedFile)) {
            $downloadedFile = Get-ChildItem "downloads\*" | Sort-Object LastWriteTime -Descending | Select-Object -First 1 | ForEach-Object { $_.FullName }
        }
        
        if ($downloadedFile -and (Test-Path $downloadedFile)) {
            $fileSize = (Get-Item $downloadedFile).Length
            if ($fileSize -gt 0) {
                Write-Host "`r ✅ File Exists" -ForegroundColor Green
            } else {
                Write-Host "`r ❌ File is Empty" -ForegroundColor Red
                $validationFailed = $true
            }
        } else {
            Write-Host "`r ❌ File Not Found" -ForegroundColor Red
            $validationFailed = $true
        }
        
        # Probe using ffprobe
        $hasVideo = $false
        $hasAudio = $false
        $durationValid = $false
        $containerValid = $false
        $probeDuration = 0.0
        $probeResolution = "Unknown"
        $probeVideoCodec = "Unknown"
        $probeAudioCodec = "Unknown"
        $probeContainer = "Unknown"
        
        if (-not $validationFailed) {
            try {
                $probeArgs = "-v error -show_streams -show_format -of json `"$downloadedFile`""
                $probeProc = New-Object System.Diagnostics.ProcessStartInfo
                $probeProc.FileName = "internal\runtime\ffprobe.exe"
                $probeProc.Arguments = $probeArgs
                $probeProc.RedirectStandardOutput = $true
                $probeProc.UseShellExecute = $false
                $probeProc.CreateNoWindow = $true
                
                $p = New-Object System.Diagnostics.Process
                $p.StartInfo = $probeProc
                $p.Start() | Out-Null
                $probeOutput = $p.StandardOutput.ReadToEnd()
                $p.WaitForExit()
                
                if ($p.ExitCode -eq 0 -and -not [string]::IsNullOrWhiteSpace($probeOutput)) {
                    $probeJson = $probeOutput | ConvertFrom-Json
                    
                    $vStream = $probeJson.streams | Where-Object { $_.codec_type -eq "video" } | Select-Object -First 1
                    $aStream = $probeJson.streams | Where-Object { $_.codec_type -eq "audio" } | Select-Object -First 1
                    
                    if ($vStream) {
                        $hasVideo = $true
                        $probeResolution = "$($vStream.width)x$($vStream.height)"
                        $probeVideoCodec = Get-FriendlyCodec $vStream.codec_name
                    }
                    if ($aStream) {
                        $hasAudio = $true
                        $probeAudioCodec = Get-FriendlyCodec $aStream.codec_name
                    }
                    if ($probeJson.format.duration) {
                        $probeDuration = [double]$probeJson.format.duration
                        if ($probeDuration -gt 0) { $durationValid = $true }
                    }
                    if ($probeJson.format.format_name) {
                        $containerValid = $true
                        $probeContainer = $probeJson.format.format_name.Split(',')[0].ToUpper()
                    }
                }
            }
            catch {
                Add-Content -Path $logFile -Value "ffprobe exception: $_"
            }
        }
        
        # Level 3: Video Stream
        Write-Host " > Video Stream Found..." -NoNewline
        Start-Sleep -Milliseconds 400
        if ($hasVideo) {
            Write-Host "`r $tick Video Stream Found" -ForegroundColor Green
        } else {
            Write-Host "`r $cross Video Stream Found" -ForegroundColor Red
            $validationFailed = $true
        }
        
        # Level 4: Audio Stream
        Write-Host " > Audio Stream Found..." -NoNewline
        Start-Sleep -Milliseconds 400
        if ($hasAudio) {
            Write-Host "`r $tick Audio Stream Found" -ForegroundColor Green
        } else {
            Write-Host "`r $cross Audio Stream Found" -ForegroundColor Red
            $validationFailed = $true
        }
        
        # Level 5: Duration
        Write-Host " > Duration Verified..." -NoNewline
        Start-Sleep -Milliseconds 400
        if ($durationValid) {
            Write-Host "`r $tick Duration Verified" -ForegroundColor Green
        } else {
            Write-Host "`r $cross Duration Verified" -ForegroundColor Red
            $validationFailed = $true
        }
        
        # Level 6: Container / Playability
        Write-Host " > Container Verified..." -NoNewline
        Start-Sleep -Milliseconds 400
        if ($containerValid) {
            Write-Host "`r $tick Container Verified" -ForegroundColor Green
        } else {
            Write-Host "`r $cross Container Verified" -ForegroundColor Red
            $validationFailed = $true
        }
        
        Start-Sleep -Seconds 1
        
        # Check validation result
        if (-not $validationFailed) {
            $state = 8 # Proceed to Success screen
        } else {
            # Check for Auto-Recovery
            if (-not $hasRetried) {
                Write-Host ""
                Write-Host " [!] Validation Failed (Audio or stream missing). Triggering Auto Recovery..." -ForegroundColor Yellow
                Write-Host " Retrying download with standard fallback format (bestvideo+bestaudio)..." -ForegroundColor Yellow
                Start-Sleep -Seconds 2
                
                # Force format selection to bestvideo+bestaudio/best
                $selectedFormat = [PSCustomObject]@{
                    Name = "Recovery Best"
                    FormatId = "bestvideo+bestaudio/best"
                    IsBest = $true
                }
                $hasRetried = $true
                $state = 5 # Re-run download
            } else {
                Write-Host ""
                Write-Host " [X] Download Failed: Auto Recovery also failed validation." -ForegroundColor Red
                Write-Host " Press any key to return to home screen..."
                [Console]::ReadKey($true) | Out-Null
                $hasRetried = $false
                $state = 1
            }
        }
    }
    
    # ----------------------------------------------------
    # SCREEN 8: Download Complete
    # ----------------------------------------------------
    elseif ($state -eq 8) {
        $hasRetried = $false # Reset recovery tracker
        $sizeOnDisk = (Get-Item $downloadedFile).Length
        
        try { $Host.UI.RawUI.WindowTitle = "Universal Video Downloader" } catch {}
        
        Clear-Host
        Write-Header "DOWNLOAD COMPLETE"
        Write-Host " Title:      $($videoInfo.title)"
        Write-Host " Resolution: $probeResolution"
        Write-Host " Duration:   $(Format-Duration $probeDuration)"
        Write-Host " Size:       $(Format-FileSize $sizeOnDisk)"
        Write-Host " Video:      $probeVideoCodec"
        Write-Host " Audio:      $probeAudioCodec"
        Write-Host " Container:  $probeContainer"
        Write-Host " Status:     Verified" -ForegroundColor Green
        Write-Host ""
        Write-Host " [1] Open File"
        Write-Host " [2] Open Folder"
        Write-Host " [3] Download Another"
        Write-Host " [0] Exit"
        Write-Host ""
        Write-Host " Enter choice: " -NoNewline
        $choice = Read-Host
        
        if ($choice -eq "1") {
            try {
                Start-Process $downloadedFile
            } catch {
                Write-Host "Could not open file. Try opening the folder instead." -ForegroundColor Red
                Start-Sleep -Seconds 2
            }
        } elseif ($choice -eq "2") {
            Start-Process "explorer.exe" -ArgumentList "/select,`"$downloadedFile`""
        } elseif ($choice -eq "3") {
            $state = 1 # Reset to home screen
        } elseif ($choice -eq "0") {
            Clear-Host
            exit 0
        }
    }
}
