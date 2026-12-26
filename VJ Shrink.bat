<# :
@echo off
rem VJ Shrink - one-file app. Double-click to open. These lines start PowerShell on this same file.
set "VJ_SELF=%~f0"
start "" powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -STA -Command "& ([scriptblock]::Create((Get-Content -LiteralPath $env:VJ_SELF -Raw)))"
exit /b
#>
# VJ Shrink 1.1 - video converter for VJ loops (needs ffmpeg + ffprobe on PATH)
# Made by Chintu (https://github.com/chintu-izwi). MIT license.
param([string]$SelfTest)  # -SelfTest <video>: estimate + convert in every mode without a window, check results

$VideoExt = '.mp4', '.mov', '.avi', '.mkv', '.webm', '.m4v', '.wmv'
$Modes = [ordered]@{
    'Small'         = @{ Crf = 27; Info = 'H.264. Smallest files. Good for 1-2 layers.' }
    'Medium'        = @{ Crf = 23; Info = 'H.264. Balance of size and picture quality.' }
    'High quality'  = @{ Crf = 19; Info = 'H.264. Best picture, bigger files.' }
    'Smooth small'  = @{ Crf = 26; Intra = $true; Half = $true; Info = 'H.264, every frame is a keyframe, max 30 fps. Instant jumps, scratching and reverse play. About 4x the size of Small.' }
    'Smooth medium' = @{ Hap = $true; Half = $true; Info = 'HAP, max 30 fps. Graphics card decodes it: best for many layers. VERY big: play it from the laptop, not a pendrive. 720p halves the size.' }
}
$SampleSec = 4        # estimate = this many seconds from the middle, scaled to the full length
$PendriveMBps = 10    # above this a typical pendrive may not keep up

function Get-Info($in) {
    $t = (& ffprobe -v error -select_streams v:0 -show_entries stream=avg_frame_rate:format=duration -of default=nw=1 $in 2>$null) -join "`n"
    $fps = $null; $dur = 0
    if ($t -match 'avg_frame_rate=(\d+)/(\d+)' -and [int]$Matches[2]) { $fps = [int]$Matches[1], [int]$Matches[2] }
    if ($t -match 'duration=([\d.]+)') { $dur = [double]$Matches[1] }
    @{ Fps = $fps; Dur = $dur }
}

# Fits inside long x short; portrait videos get a portrait box so they are not shrunk twice
function Get-Scale($long, $short, $div) {
    "scale='min(iw,if(gte(iw,ih),$long,$short))':'min(ih,if(gte(iw,ih),$short,$long))':force_original_aspect_ratio=decrease:force_divisible_by=$div"
}

function Get-Job($in, $outDir, $res, $mode, $audio, $fps = 'Auto', [switch]$Sample) {
    $m = $Modes[$mode]; $info = Get-Info $in
    $name = [IO.Path]::GetFileNameWithoutExtension($in)
    if (-not $outDir) { $outDir = Join-Path (Split-Path $in) 'small' }
    $div = if ($m.Hap) { 4 } else { 2 }  # HAP needs sizes divisible by 4
    $vf = switch ($res) {
        '1080p' { Get-Scale 1920 1080 $div }
        '720p'  { Get-Scale 1280 720 $div }
        default { "scale=trunc(iw/$div)*$div:trunc(ih/$div)*$div" }
    }
    # Smooth modes halve 50/60 fps to 25/30: half the work for Resolume, half the size
    $src = if ($info.Fps) { $info.Fps[0] / $info.Fps[1] } else { 0 }
    if ($fps -eq 'Auto') {
        if ($m.Half -and $src -gt 31) { $vf += ",fps=$($info.Fps[0])/$($info.Fps[1] * 2)" }
    } elseif ($fps -ne 'Original' -and $src -gt [double]$fps + 0.5) { $vf += ",fps=$fps" }  # only lowers, never adds frames
    if ($m.Hap) {
        $ext = '.mov'; $v = '-c:v hap -format hap'
        $a = if ($audio) { '-c:a pcm_s16le' } else { '-an' }
    } else {
        $ext = '.mp4'
        # keyframes every 0.5s (or every frame) + no B-frames = fast clip triggering and scrubbing
        $gop = if ($m.Intra) { '-g 1' } else { '-force_key_frames expr:gte(t,n_forced*0.5)' }
        $v = "-c:v libx264 -preset slow -crf $($m.Crf) -pix_fmt yuv420p $gop -bf 0 -tune fastdecode -movflags +faststart"
        $a = if ($audio) { '-c:a aac -b:a 160k' } else { '-an' }
    }
    $out = Join-Path $outDir "$name$ext"; $seek = ''; $sampleDur = $info.Dur
    if ($Sample) {
        $out = Join-Path $env:TEMP ("vjshrink_sample_" + [guid]::NewGuid().ToString('N') + $ext)
        if ($info.Dur -gt $SampleSec * 2) { $seek = "-ss $($info.Dur / 2) -t $SampleSec"; $sampleDur = $SampleSec }
    }
    @{ In = $in; Out = $out; OutDir = $outDir; Sample = [bool]$Sample; Dur = $info.Dur; SampleDur = $sampleDur
       Args = "-hide_banner -loglevel error -nostats -y $seek -i `"$in`" $a -vf `"$vf`" $v `"$out`"" }
}

function Format-MB($path) { '{0:N1} MB' -f ((Get-Item -LiteralPath $path).Length / 1MB) }
function Get-EstimateMB($j) { (Get-Item -LiteralPath $j.Out).Length / 1MB * $j.Dur / [math]::Max($j.SampleDur, 0.001) }

$ffmpeg = (Get-Command ffmpeg -ErrorAction SilentlyContinue).Source

if ($SelfTest) {
    $tmp = Join-Path $env:TEMP 'vjshrink_selftest'
    foreach ($mode in $Modes.Keys) {
        $s = Get-Job $SelfTest '' '1080p' $mode $false -Sample
        $p = Start-Process $ffmpeg $s.Args -NoNewWindow -Wait -PassThru
        if ($p.ExitCode -ne 0) { throw "$mode estimate failed" }
        $est = Get-EstimateMB $s; Remove-Item -LiteralPath $s.Out
        $j = Get-Job $SelfTest $tmp '1080p' $mode $false
        New-Item -ItemType Directory -Force $tmp | Out-Null
        $p = Start-Process $ffmpeg $j.Args -NoNewWindow -Wait -PassThru
        if ($p.ExitCode -ne 0) { throw "$mode failed" }
        $probe = & ffprobe -v error -select_streams v:0 -show_entries stream=codec_name,width,height,avg_frame_rate -of csv=p=0 $j.Out
        $want = if ($Modes[$mode].Hap) { 'hap' } else { 'h264' }
        if ($probe -notlike "$want,*") { throw "$mode wrong codec: $probe" }
        '{0,-14} estimate {1,7:N1} MB   real {2,10}   {3}' -f $mode, $est, (Format-MB $j.Out), $probe
        Remove-Item -LiteralPath $j.Out
    }
    return
}

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
[Windows.Forms.Application]::EnableVisualStyles()

if (-not $ffmpeg) {
    [Windows.Forms.MessageBox]::Show("ffmpeg was not found.`nInstall it with:  winget install Gyan.FFmpeg", 'VJ Shrink') | Out-Null
    return
}

$form = New-Object Windows.Forms.Form -Property @{ Text = 'VJ Shrink'; Size = '620,600'; StartPosition = 'CenterScreen'; Font = New-Object Drawing.Font('Segoe UI', 9); MinimumSize = '620,600' }
function Add-Ctl($type, $props) { $c = New-Object "Windows.Forms.$type" -Property $props; $form.Controls.Add($c); $c }

Add-Ctl Label @{ Text = 'Drop videos or folders here:'; Location = '12,10'; AutoSize = $true } | Out-Null
$list = Add-Ctl ListBox @{ Location = '12,30'; Size = '480,180'; AllowDrop = $true; HorizontalScrollbar = $true; SelectionMode = 'MultiExtended'; Anchor = 'Top,Left,Right' }
$btnFiles  = Add-Ctl Button @{ Text = 'Add files...';  Location = '502,30';  Size = '90,28'; Anchor = 'Top,Right' }
$btnFolder = Add-Ctl Button @{ Text = 'Add folder...'; Location = '502,62';  Size = '90,28'; Anchor = 'Top,Right' }
$btnRemove = Add-Ctl Button @{ Text = 'Remove';        Location = '502,94';  Size = '90,28'; Anchor = 'Top,Right' }
$btnClear  = Add-Ctl Button @{ Text = 'Clear';         Location = '502,126'; Size = '90,28'; Anchor = 'Top,Right' }

Add-Ctl Label @{ Text = 'Resolution'; Location = '12,222'; AutoSize = $true } | Out-Null
$cbRes = Add-Ctl ComboBox @{ Location = '12,240'; Width = 110; DropDownStyle = 'DropDownList' }
$cbRes.Items.AddRange(@('1080p', '720p', 'Keep original')); $cbRes.SelectedIndex = 0

Add-Ctl Label @{ Text = 'Mode'; Location = '135,222'; AutoSize = $true } | Out-Null
$cbMode = Add-Ctl ComboBox @{ Location = '135,240'; Width = 140; DropDownStyle = 'DropDownList' }
$cbMode.Items.AddRange([string[]]$Modes.Keys); $cbMode.SelectedIndex = 1

Add-Ctl Label @{ Text = 'Frame rate (max)'; Location = '288,222'; AutoSize = $true } | Out-Null
$cbFps = Add-Ctl ComboBox @{ Location = '288,240'; Width = 100; DropDownStyle = 'DropDownList' }
$cbFps.Items.AddRange(@('Auto', 'Original', '60', '50', '30', '25', '24')); $cbFps.SelectedIndex = 0

$chkAudio = Add-Ctl CheckBox @{ Text = 'Keep audio'; Location = '402,241'; AutoSize = $true }
$lblInfo = Add-Ctl Label @{ Location = '12,268'; Size = '580,32'; ForeColor = [Drawing.Color]::DimGray; Anchor = 'Top,Left,Right' }
$cbMode.Add_SelectedIndexChanged({ $lblInfo.Text = $Modes[$cbMode.Text].Info })
$lblInfo.Text = $Modes[$cbMode.Text].Info

Add-Ctl Label @{ Text = 'Save to (empty = "small" folder next to each video):'; Location = '12,305'; AutoSize = $true } | Out-Null
$txtOut = Add-Ctl TextBox @{ Location = '12,323'; Width = 480; Anchor = 'Top,Left,Right' }
$btnOut = Add-Ctl Button @{ Text = 'Browse...'; Location = '502,321'; Size = '90,26'; Anchor = 'Top,Right' }

$btnEst  = Add-Ctl Button @{ Text = 'Estimate size'; Location = '12,360'; Size = '110,34' }
$btnGo   = Add-Ctl Button @{ Text = 'Convert'; Location = '130,360'; Size = '110,34'; Font = New-Object Drawing.Font('Segoe UI', 10, [Drawing.FontStyle]::Bold) }
$btnStop = Add-Ctl Button @{ Text = 'Stop'; Location = '248,360'; Size = '70,34'; Enabled = $false }
$bar = Add-Ctl ProgressBar @{ Location = '328,366'; Size = '264,22'; Anchor = 'Top,Left,Right' }
$log = Add-Ctl TextBox @{ Location = '12,404'; Size = '580,145'; Multiline = $true; ReadOnly = $true; ScrollBars = 'Vertical'; Anchor = 'Top,Bottom,Left,Right' }

function Write-Log($s) { $log.AppendText("$s`r`n") }
function Add-Paths($paths) {
    foreach ($p in $paths) {
        $files = if (Test-Path -LiteralPath $p -PathType Container) { Get-ChildItem -LiteralPath $p -File | ForEach-Object FullName } else { $p }
        foreach ($f in $files) {
            if ($VideoExt -contains [IO.Path]::GetExtension($f).ToLower() -and -not $list.Items.Contains($f)) { [void]$list.Items.Add($f) }
        }
    }
}

$list.Add_DragEnter({ if ($_.Data.GetDataPresent('FileDrop')) { $_.Effect = 'Copy' } })
$list.Add_DragDrop({ Add-Paths $_.Data.GetData('FileDrop') })
$btnFiles.Add_Click({
    $d = New-Object Windows.Forms.OpenFileDialog -Property @{ Multiselect = $true; Filter = 'Videos|' + (($VideoExt | ForEach-Object { "*$_" }) -join ';') }
    if ($d.ShowDialog() -eq 'OK') { Add-Paths $d.FileNames }
})
$btnFolder.Add_Click({ $d = New-Object Windows.Forms.FolderBrowserDialog; if ($d.ShowDialog() -eq 'OK') { Add-Paths @($d.SelectedPath) } })
$btnRemove.Add_Click({ @($list.SelectedItems) | ForEach-Object { $list.Items.Remove($_) } })
$btnClear.Add_Click({ $list.Items.Clear() })
$btnOut.Add_Click({ $d = New-Object Windows.Forms.FolderBrowserDialog; if ($d.ShowDialog() -eq 'OK') { $txtOut.Text = $d.SelectedPath } })

$script:queue = New-Object Collections.Queue
$script:cur = $null; $script:proc = $null; $script:err = $null
$script:estTotal = 0; $script:estimating = $false; $script:outRoot = $null
$timer = New-Object Windows.Forms.Timer -Property @{ Interval = 300 }

function Set-Busy($busy) {
    $btnGo.Enabled = -not $busy; $btnEst.Enabled = -not $busy; $btnStop.Enabled = $busy
    foreach ($c in $btnFiles, $btnFolder, $btnRemove, $btnClear, $cbRes, $cbMode, $cbFps, $chkAudio, $txtOut, $btnOut) { $c.Enabled = -not $busy }
}

function Write-EstimateTotal {
    $line = 'TOTAL about {0:N0} MB' -f $script:estTotal
    if ($script:estTotal -ge 1024) { $line += ' ({0:N1} GB)' -f ($script:estTotal / 1024) }
    try {
        $drive = [IO.DriveInfo]([IO.Path]::GetPathRoot($script:outRoot))
        $free = $drive.AvailableFreeSpace / 1MB
        $line += ' - free on {0} {1:N1} GB' -f $drive.Name, ($free / 1024)
        if ($script:estTotal -gt $free) { $line += '  NOT ENOUGH SPACE!' }
    } catch {}
    Write-Log $line
}

$timer.Add_Tick({
    if ($script:proc) {
        if (-not $script:proc.HasExited) { return }
        $j = $script:cur; $name = Split-Path $j.In -Leaf
        if ($script:proc.ExitCode -eq 0) {
            if ($j.Sample) {
                $mb = Get-EstimateMB $j; $script:estTotal += $mb
                $rate = if ($j.Dur) { $mb / $j.Dur } else { 0 }
                $warn = if ($rate -gt $PendriveMBps) { '  (too heavy for a pendrive)' } else { '' }
                Write-Log ('EST  {0} : {1} -> about {2:N0} MB, {3:N1} MB/s{4}' -f $name, (Format-MB $j.In), $mb, $rate, $warn)
            } else { Write-Log "OK   $name : $(Format-MB $j.In) -> $(Format-MB $j.Out)" }
        } else {
            Write-Log "FAIL $name : $($script:err.Result.Trim())"
        }
        if ($j.Sample -or $script:proc.ExitCode -ne 0) { Remove-Item -LiteralPath $j.Out -ErrorAction SilentlyContinue }  # no half-written files
        $script:proc = $null; $bar.Value++
    }
    if ($script:queue.Count -eq 0) {
        $timer.Stop(); Set-Busy $false
        if ($script:estimating) { Write-EstimateTotal } else { Write-Log '--- Done ---' }
        return
    }

    $script:cur = $script:queue.Dequeue()
    if (-not $script:cur.Sample -and (Test-Path -LiteralPath $script:cur.Out)) { Write-Log "SKIP $(Split-Path $script:cur.Out -Leaf) already exists"; $bar.Value++; return }
    try {
        New-Item -ItemType Directory -Force $script:cur.OutDir | Out-Null
        if (-not $script:cur.Sample) { Write-Log "...  $(Split-Path $script:cur.In -Leaf)" }
        $psi = New-Object Diagnostics.ProcessStartInfo -Property @{ FileName = $ffmpeg; Arguments = $script:cur.Args; UseShellExecute = $false; CreateNoWindow = $true; RedirectStandardError = $true }
        $script:proc = [Diagnostics.Process]::Start($psi)
        $script:err = $script:proc.StandardError.ReadToEndAsync()  # keep reading so ffmpeg never blocks on a full pipe
    } catch { Write-Log "FAIL $(Split-Path $script:cur.In -Leaf) : $_"; $bar.Value++ }
})

function Start-Queue([switch]$Estimate) {
    if ($list.Items.Count -eq 0) { Write-Log 'Add some videos first.'; return }
    $form.Cursor = 'WaitCursor'
    $script:queue.Clear(); $script:estTotal = 0; $script:estimating = [bool]$Estimate
    foreach ($f in $list.Items) { $script:queue.Enqueue((Get-Job $f $txtOut.Text.Trim() $cbRes.Text $cbMode.Text $chkAudio.Checked $cbFps.Text -Sample:$Estimate)) }
    $form.Cursor = 'Default'
    $script:outRoot = if ($txtOut.Text.Trim()) { $txtOut.Text.Trim() } else { $list.Items[0] }
    Write-Log "--- $(if ($Estimate) { 'Estimating' } else { 'Converting' }): $($cbMode.Text), $($cbRes.Text), fps $($cbFps.Text) ---"
    $bar.Maximum = $script:queue.Count; $bar.Value = 0
    Set-Busy $true; $timer.Start()
}
$btnGo.Add_Click({ Start-Queue })
$btnEst.Add_Click({ Start-Queue -Estimate })

function Stop-Current {
    $timer.Stop(); $script:queue.Clear()
    if ($script:proc -and -not $script:proc.HasExited) {
        $script:proc.Kill(); $script:proc.WaitForExit()
        Remove-Item -LiteralPath $script:cur.Out -ErrorAction SilentlyContinue
    }
    $script:proc = $null
}
$btnStop.Add_Click({ Stop-Current; Set-Busy $false; Write-Log '--- Stopped ---' })
$form.Add_FormClosing({ Stop-Current })

[void]$form.ShowDialog()
