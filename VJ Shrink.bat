<# :
@echo off
rem VJ Shrink - one-file app. Double-click to open. These lines start PowerShell on this same file.
set "VJ_SELF=%~f0"
start "" powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -STA -Command "& ([scriptblock]::Create((Get-Content -LiteralPath $env:VJ_SELF -Raw)))"
exit /b
#>
# VJ Shrink 2.0.1 - video converter for VJ loops (needs ffmpeg + ffprobe on PATH)
# Made by Chintu (https://github.com/chintu-izwi). MIT license.
# Keep this file plain ASCII: Windows PowerShell reads it without an encoding mark.
param([switch]$NoShow)  # test.ps1 loads the app with this: everything is built, no window opens

$VideoExt = '.mp4', '.mov', '.avi', '.mkv', '.webm', '.m4v', '.wmv', '.mpg', '.mpeg', '.ts', '.mts', '.m2ts', '.mxf', '.flv', '.3gp', '.gif'
$Modes = [ordered]@{
    'Small'         = @{ Crf = 27; Info = 'H.264. Smallest files. Good for 1-2 layers.' }
    'Medium'        = @{ Crf = 23; Info = 'H.264. Balance of size and picture quality.' }
    'High quality'  = @{ Crf = 19; Info = 'H.264. Best picture, bigger files.' }
    'Smooth small'  = @{ Crf = 26; Intra = $true; Half = $true; Info = 'H.264, every frame is a keyframe, max 30 fps. Instant jumps, scratching and reverse play. About 4x the size of Small.' }
    'Smooth medium' = @{ Gpu = 'hap'; Half = $true; Info = 'HAP, max 30 fps. Graphics card decodes it: best for many layers. Keeps see-through (alpha). VERY big: play it from the laptop, not a pendrive. 720p halves the size.' }
    'Smooth high'   = @{ Gpu = 'hap_q'; Half = $true; Info = 'HAP Q, max 30 fps. Like Smooth medium with a cleaner picture (soft colours, dark skies), but twice as big. See-through videos become HAP Alpha.' }
    'Resolume DXV'  = @{ Gpu = 'dxv'; Half = $true; Info = 'DXV, max 30 fps. Same picture as Smooth medium, about a quarter smaller. Only for Resolume. No see-through.' }
}
$SampleSec = 4        # estimate = this many seconds from the middle, scaled to the full length
$PendriveMBps = 10    # above this a typical pendrive may not keep up
$SettingsFile = Join-Path $env:LOCALAPPDATA 'VJShrink.json'
$ffmpeg = (Get-Command ffmpeg -ErrorAction SilentlyContinue).Source

function Get-Info($in) {
    $show = 'stream=index,codec_type,codec_name,width,height,pix_fmt,avg_frame_rate,nb_frames,duration,field_order,color_space,color_transfer:stream_tags=alpha_mode:stream_disposition=attached_pic:format=duration'
    $p = try { (& ffprobe -v error -show_entries $show -of json $in 2>$null) -join "`n" | ConvertFrom-Json } catch { $null }
    $v = @($p.streams | Where-Object { $_.codec_type -eq 'video' -and -not $_.disposition.attached_pic })[0]
    if (-not $v -or -not $v.width) { return @{ Ok = $false; Dur = 0 } }
    $n, $d = [long[]]("$($v.avg_frame_rate)" -split '/')
    if (-not $n -or -not $d) { $n = 0; $d = 1 }
    $dur = if ($v.duration) { [double]$v.duration } else { [double]$p.format.duration }
    $vpxAlpha = $v.codec_name -in 'vp8', 'vp9' -and $v.tags.alpha_mode -eq '1'
    $alpha = $vpxAlpha -or $v.pix_fmt -match '^(yuva|gbrap|rgba|bgra|argb|abgr|ya)'
    @{ Ok = $true; Index = $v.index; Codec = $v.codec_name; W = [int]$v.width; H = [int]$v.height; FpsN = $n; FpsD = $d; Fps = $n / $d
       Dur = $dur; Frames = [long]$v.nb_frames; Alpha = $alpha; Interlaced = $v.field_order -in 'tt', 'bb', 'tb', 'bt'
       Hdr = $v.color_transfer -in 'smpte2084', 'arib-std-b67'; Audio = [bool]@($p.streams | Where-Object codec_type -eq 'audio').Count
       Ycgco = $v.color_space -eq 'ycgco'  # Resolume's DXV High Quality
       Untagged = -not $v.color_space -or $v.color_space -eq 'unknown'
       Decoder = if ($vpxAlpha) { "-c:v libvpx-$($v.codec_name) " -replace 'libvpx-vp8', 'libvpx' } else { '' } }  # only these read vp8/vp9 alpha
}

# Named sizes fit inside a long x short box (portrait videos get a portrait box). "1460x600" fills that shape and cuts off the rest. Never enlarges.
function Get-Scale($res, $div) {
    if ($res -match '^\s*(\d{2,5})\s*[x*]\s*(\d{2,5})\s*$') {
        $w = $Matches[1]; $h = $Matches[2]
        return "crop='min(iw,ih*$w/$h)':'min(ih,iw*$h/$w)',scale='trunc(min($w,iw)/$div)*$div':'trunc(min($h,ih)/$div)*$div'"
    }
    $box = @{ '4K' = 3840, 2160; '1080p' = 1920, 1080; '720p' = 1280, 720 }[$res]
    if (-not $box) { return "scale='trunc(iw/$div)*$div':'trunc(ih/$div)*$div'" }
    "scale='min(iw,if(gte(iw,ih),$($box[0]),$($box[1])))':'min(ih,if(gte(iw,ih),$($box[1]),$($box[0])))':force_original_aspect_ratio=decrease:force_divisible_by=$div"
}

# $o = @{ Res; Mode; Fps; Audio; Loop; Fast }
function Get-Job($in, $out, $o, $info, [switch]$Sample) {
    $m = $Modes[$o.Mode]; $div = if ($m.Gpu) { 4 } else { 2 }  # HAP needs sizes divisible by 4
    $keepAlpha = $info.Alpha -and $m.Gpu -like 'hap*'

    # Smooth modes halve 50/60 fps to 25/30: half the work for Resolume, half the size. Only lowers, never adds frames.
    $n = $info.FpsN; $d = $info.FpsD; $change = $false
    if ($o.Fps -eq 'Auto') { if ($m.Half -and $info.Fps -gt 31) { $d *= 2; $change = $true } }
    elseif ($o.Fps -ne 'Original' -and $info.Fps -gt [double]$o.Fps + 0.5) { $n = [long]$o.Fps; $d = 1; $change = $true }

    $loop = $o.Loop -and -not $Sample -and $n -and $info.Dur -ge 1
    $f = @()
    if ($info.Ycgco) { $f += 'zscale=matrixin=ycgco:rangein=full:matrix=gbr:range=full', $(if ($info.Alpha) { 'format=gbrap' } else { 'format=gbrp' }) }  # the scale filter cannot read these colours
    if ($info.Interlaced) { $f += 'bwdif=mode=send_frame' }
    if ($change -or $loop) { $f += "fps=$n/$d" }
    $scale = Get-Scale $o.Res $div
    if ($info.Hdr) {  # phone HDR looks grey and washed out without this
        $f += $scale, 'zscale=t=linear:npl=100', 'format=gbrpf32le', 'zscale=p=bt709', 'tonemap=hable:desat=0', 'zscale=t=bt709:m=bt709:r=tv', 'format=yuv444p'
    } else {
        # untagged video: HD is bt709, SD is bt601; ffmpeg would take bt601 for all and shift the colours
        if ($info.Untagged) { $scale += ':in_color_matrix=' + $(if ($info.H -ge 720 -or $info.W -ge 1280) { 'bt709' } else { 'bt601' }) }
        $f += "$scale`:out_color_matrix=bt709:out_range=tv"
    }
    if ($info.Alpha -and -not $keepAlpha) { $f += 'format=gbrap', 'premultiply=inplace=1', 'scale=out_color_matrix=bt709:out_range=tv' }  # see-through parts become black
    $pix = if ($m.Gpu) { 'format=rgba' } else { 'format=yuv420p' }
    $vf = ($f + $pix) -join ','

    if ($m.Gpu) {
        $ext = 'mov'
        $v = if ($m.Gpu -eq 'dxv') { '-c:v dxv' } elseif ($keepAlpha) { '-c:v hap -format hap_alpha' } else { "-c:v hap -format $($m.Gpu)" }
        $a = '-c:a pcm_s16le'
    } else {
        $ext = 'mp4'
        $nv = $o.Fast -and [math]::Max($info.W, $info.H) -le 4096  # NVIDIA cards stop at 4096
        # keyframes every 0.5s (or every frame; NVIDIA calls that 0, x264 calls it 1) + no B-frames = fast clip triggering and scrubbing
        $gop = if ($m.Intra) { '-g ' + [int](-not $nv) } else { '-force_key_frames expr:gte(t,n_forced*0.5)' }
        $v = if ($nv) {
            "-c:v h264_nvenc -preset p7 -rc vbr -cq $($m.Crf + 7) -b:v 0 -spatial-aq 1 -forced-idr 1"  # +7 = same VMAF as x264 below, measured on 3 loops
        } else { "-c:v libx264 -preset slow -crf $($m.Crf) -tune fastdecode" }
        $v += " $gop -bf 0 -colorspace bt709 -color_primaries bt709 -color_trc bt709 -color_range tv -movflags +faststart"
        $a = '-c:a aac -b:a 160k'
    }
    $audio = $o.Audio -and $info.Audio
    if (-not $audio) { $a = '-an' }
    $map = "-map 0:$($info.Index)" + $(if ($audio) { ' -map 0:a:0' })

    $outDur = $info.Dur; $sampleDur = $info.Dur; $seek = ''
    $write = if ($Sample) { Join-Path $env:TEMP ("vjshrink_sample_" + [guid]::NewGuid().ToString('N') + ".$ext") } else { "$out.vjpart" }
    if ($Sample -and $info.Dur -gt $SampleSec * 2) { $seek = "-ss $($info.Dur / 2) -t $SampleSec "; $sampleDur = $SampleSec }
    $src = "$seek$($info.Decoder)-i `"$in`""
    $filter = "-vf `"$vf`""

    if ($loop) {  # the end fades into the start, and the video then begins where that fade ended
        $frames = $info.Frames
        if (-not $frames) { $frames = [long](& ffprobe -v error -select_streams $info.Index -count_packets -show_entries stream=nb_read_packets -of default=nk=1:nw=1 $in 2>$null | Select-Object -First 1) }
        $rate = $n / $d; $total = [math]::Round($frames / $info.Fps * $rate)
        $fade = [math]::Max(1, [math]::Round([math]::Min(1.0, $info.Dur / 4) * $rate)); $sec = $fade / $rate
        $outDur = ($total - $fade) / $rate
        $src = "$($info.Decoder)-i `"$in`" -t $($sec + 1) $($info.Decoder)-i `"$in`""
        $g = "[0:$($info.Index)]$vf,trim=start_frame=$fade,setpts=PTS-STARTPTS[b];[1:$($info.Index)]$vf,trim=end_frame=$fade,setpts=PTS-STARTPTS[a];[b][a]xfade=duration=$sec`:offset=$(($total - 2 * $fade) / $rate),$pix[v]"
        $map = '-map [v]'
        if ($audio) {
            $g += ";[0:a:0]atrim=start=$sec,asetpts=PTS-STARTPTS[y];[1:a:0]atrim=end=$sec,asetpts=PTS-STARTPTS[x];[y][x]acrossfade=d=$sec[s]"
            $map += ' -map [s]'
        }
        $filter = "-filter_complex `"$g`""
    }
    @{ In = $in; Out = $out; Write = $write; Sample = [bool]$Sample; Dur = $info.Dur; OutDur = $outDur; SampleDur = $sampleDur; Src = $src; Vf = $vf; Mode = $o.Mode
       LostAlpha = $info.Alpha -and -not $keepAlpha
       Args = "-hide_banner -loglevel error -nostats -progress pipe:1 -y $src $map $filter $v $a -f $ext `"$write`"" }
}

# Where each video goes. Two videos never get the same name, and a result never lands on a source video.
function Set-OutPaths($rows, $outDir, $mode) {
    $ext = if ($Modes[$mode].Gpu) { '.mov' } else { '.mp4' }
    $taken = @{}; foreach ($r in $rows) { $taken[$r.Path] = 1 }
    foreach ($r in $rows) {
        $own = Split-Path $r.Path; $name = [IO.Path]::GetFileNameWithoutExtension($r.Path)
        $dir = if ($outDir) { [IO.Path]::GetFullPath((Join-Path $outDir $r.Rel)) } else { Join-Path $own 'small' }
        if ($dir.TrimEnd('\') -eq $own.TrimEnd('\')) { $name += ' (small)' }
        $out = Join-Path $dir "$name$ext"
        if ($taken[$out]) { $name += " ($([IO.Path]::GetExtension($r.Path).Trim('.')))"; $out = Join-Path $dir "$name$ext" }
        for ($i = 2; $taken[$out]; $i++) { $out = Join-Path $dir "$name $i$ext" }
        $taken[$out] = 1; $r.Out = $out
    }
}

function Get-MB($path) { (Get-Item -LiteralPath $path).Length / 1MB }
function Format-MB($mb) { if ($mb -ge 1024) { '{0:N1} GB' -f ($mb / 1024) } else { '{0:N1} MB' -f $mb } }
function Get-EstimateMB($j) { (Get-MB $j.Write) * $j.OutDur / [math]::Max($j.SampleDur, 0.001) }
function Get-FreeMB($path) { try { ([IO.DriveInfo][IO.Path]::GetPathRoot($path)).AvailableFreeSpace / 1MB } catch { [double]::MaxValue } }  # network folders: unknown
function Invoke-Quiet($arguments) { (Start-Process $ffmpeg "-hide_banner -loglevel error -y $arguments" -WindowStyle Hidden -Wait -PassThru).ExitCode -eq 0 }

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type -Namespace VJ -Name Win -MemberDefinition '[DllImport("user32.dll")] public static extern bool SetProcessDPIAware(); [DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint f);'
[void][VJ.Win]::SetProcessDPIAware()  # sharp letters on laptops set to 125% or 150%
[Windows.Forms.Application]::EnableVisualStyles()

if (-not $ffmpeg) {
    [Windows.Forms.MessageBox]::Show("ffmpeg was not found.`nInstall it with:  winget install Gyan.FFmpeg", 'VJ Shrink') | Out-Null
    return
}

$form = New-Object Windows.Forms.Form -Property @{ Text = 'VJ Shrink 2.0.1'; StartPosition = 'CenterScreen'; Font = New-Object Drawing.Font('Segoe UI', 9); AllowDrop = $true; KeyPreview = $true }
$form.SuspendLayout()
$form.AutoScaleDimensions = '96,96'; $form.AutoScaleMode = 'Dpi'; $form.ClientSize = '900,610'
function Add-Ctl($type, $props) { $c = New-Object "Windows.Forms.$type" -Property $props; $form.Controls.Add($c); $c }
$bold = New-Object Drawing.Font('Segoe UI', 10, [Drawing.FontStyle]::Bold)

$lblTop = Add-Ctl Label @{ Text = 'Drop videos or folders here:'; Location = '12,10'; AutoSize = $true }
$list = Add-Ctl ListView @{ Location = '12,30'; Size = '774,250'; View = 'Details'; FullRowSelect = $true; HideSelection = $false; ShowItemToolTips = $true; Anchor = 'Top,Bottom,Left,Right' }
[Windows.Forms.Control].GetProperty('DoubleBuffered', [Reflection.BindingFlags]'NonPublic,Instance').SetValue($list, $true, $null)  # no flicker
$zoom = $form.CreateGraphics().DpiX / 96
foreach ($c in @('Video', 205), @('Now', 65), @('Picture', 125), @('Length', 50), @('New size', 145), @('Result', 160)) { [void]$list.Columns.Add($c[0], [int]($c[1] * $zoom)) }

$btnFiles   = Add-Ctl Button @{ Text = 'Add files...';  Location = '796,30';  Size = '92,28'; Anchor = 'Top,Right' }
$btnFolder  = Add-Ctl Button @{ Text = 'Add folder...'; Location = '796,62';  Size = '92,28'; Anchor = 'Top,Right' }
$btnRemove  = Add-Ctl Button @{ Text = 'Remove';        Location = '796,94';  Size = '92,28'; Anchor = 'Top,Right' }
$btnClear   = Add-Ctl Button @{ Text = 'Clear';         Location = '796,126'; Size = '92,28'; Anchor = 'Top,Right' }
$btnCompare = Add-Ctl Button @{ Text = 'Compare...';    Location = '796,174'; Size = '92,28'; Anchor = 'Top,Right' }

Add-Ctl Label @{ Text = 'Mode'; Location = '12,290'; AutoSize = $true; Anchor = 'Bottom,Left' } | Out-Null
$cbMode = Add-Ctl ComboBox @{ Location = '12,308'; Width = 130; DropDownStyle = 'DropDownList'; Anchor = 'Bottom,Left' }
$cbMode.Items.AddRange([string[]]$Modes.Keys); $cbMode.SelectedIndex = 1

Add-Ctl Label @{ Text = 'Size, or type your wall: 1460x600'; Location = '156,290'; AutoSize = $true; Anchor = 'Bottom,Left' } | Out-Null
$cbRes = Add-Ctl ComboBox @{ Location = '156,308'; Width = 180; Anchor = 'Bottom,Left' }
$cbRes.Items.AddRange(@('4K', '1080p', '720p', 'Keep original')); $cbRes.SelectedIndex = 1

Add-Ctl Label @{ Text = 'Frame rate (max)'; Location = '352,290'; AutoSize = $true; Anchor = 'Bottom,Left' } | Out-Null
$cbFps = Add-Ctl ComboBox @{ Location = '352,308'; Width = 100; DropDownStyle = 'DropDownList'; Anchor = 'Bottom,Left' }
$cbFps.Items.AddRange(@('Auto', 'Original', '60', '50', '30', '25', '24')); $cbFps.SelectedIndex = 0

$chkFast  = Add-Ctl CheckBox @{ Text = 'Fast (NVIDIA card)'; Location = '470,309'; AutoSize = $true; Checked = $true; Anchor = 'Bottom,Left' }
$chkLoop  = Add-Ctl CheckBox @{ Text = 'Make it loop'; Location = '620,309'; AutoSize = $true; Anchor = 'Bottom,Left' }
$chkAudio = Add-Ctl CheckBox @{ Text = 'Keep audio'; Location = '736,309'; AutoSize = $true; Anchor = 'Bottom,Left' }
$tip = New-Object Windows.Forms.ToolTip
$tip.SetToolTip($chkFast, 'The graphics card makes the H.264 files: several times faster, same picture. HAP and DXV do not use it.')
$tip.SetToolTip($chkLoop, 'For videos that jump when they start again: the last second fades into the first. The video becomes 1 second shorter. Leave it off for real loops.')
$tip.SetToolTip($btnCompare, 'Shows one picture of the chosen video, before and after, with the settings below.')

$lblInfo = Add-Ctl Label @{ Location = '12,336'; Size = '876,34'; ForeColor = [Drawing.Color]::DimGray; Anchor = 'Bottom,Left,Right' }
$cbMode.Add_SelectedIndexChanged({ $lblInfo.Text = $Modes[$cbMode.Text].Info })
$lblInfo.Text = $Modes[$cbMode.Text].Info

Add-Ctl Label @{ Text = 'Save to (empty = "small" folder next to each video):'; Location = '12,374'; AutoSize = $true; Anchor = 'Bottom,Left' } | Out-Null
$txtOut = Add-Ctl TextBox @{ Location = '12,392'; Width = 774; Anchor = 'Bottom,Left,Right' }
$btnOut = Add-Ctl Button @{ Text = 'Browse...'; Location = '796,390'; Size = '92,26'; Anchor = 'Bottom,Right' }

$btnEst  = Add-Ctl Button @{ Text = 'Estimate size'; Location = '12,428'; Size = '110,34'; Anchor = 'Bottom,Left' }
$btnGo   = Add-Ctl Button @{ Text = 'Convert'; Location = '130,428'; Size = '110,34'; Font = $bold; Anchor = 'Bottom,Left' }
$btnStop = Add-Ctl Button @{ Text = 'Stop'; Location = '248,428'; Size = '70,34'; Enabled = $false; Anchor = 'Bottom,Left' }
$bar     = Add-Ctl ProgressBar @{ Location = '328,428'; Size = '458,16'; Maximum = 1000; Anchor = 'Bottom,Left,Right' }
$lblTime = Add-Ctl Label @{ Location = '326,446'; Size = '460,18'; Anchor = 'Bottom,Left,Right' }
$btnOpen = Add-Ctl Button @{ Text = 'Open folder'; Location = '796,428'; Size = '92,34'; Enabled = $false; Anchor = 'Bottom,Right' }
$log     = Add-Ctl TextBox @{ Location = '12,472'; Size = '876,126'; Multiline = $true; ReadOnly = $true; ScrollBars = 'Vertical'; Anchor = 'Bottom,Left,Right' }
$log.Height = 126  # again: a text box forgets its height while it is still one line
$form.ResumeLayout($true)
$form.MinimumSize = $form.Size

# --- list ---
$S = @{ Queue = New-Object Collections.Queue; Proc = $null; Paths = @{} }

function Write-Log($s) { $log.AppendText("$s`r`n") }
function Get-Rows { foreach ($i in $list.Items) { $i.Tag } }
function Set-Result($r, $text, $color = 'Black') { $r.Item.SubItems[5].Text = $text; $r.Item.ForeColor = $color; $r.Item.ToolTipText = "$($r.Path)`n$text" }

function Add-Paths($paths) {
    $skipped = 0; $list.BeginUpdate()
    foreach ($p in $paths) {
        $dir = Test-Path -LiteralPath $p -PathType Container
        $files = if ($dir) { Get-ChildItem -LiteralPath $p -File -Recurse -ErrorAction SilentlyContinue | ForEach-Object FullName } else { $p }
        foreach ($f in $files) {
            if ($VideoExt -notcontains [IO.Path]::GetExtension($f) -or $S.Paths[$f]) { continue }
            $rel = if ($dir) { (Split-Path $f).Substring($p.TrimEnd('\').Length).Trim('\') } else { '' }
            if (($rel -split '\\') -contains 'small') { $skipped++; continue }
            $item = New-Object Windows.Forms.ListViewItem ([IO.Path]::GetFileName($f))
            foreach ($t in (Format-MB (Get-MB $f)), '...', '', '', '') { [void]$item.SubItems.Add($t) }
            $item.ToolTipText = $f; $item.Tag = @{ Path = $f; Rel = $rel; Item = $item; Info = $null; Out = $null; EstMB = 0 }
            $S.Paths[$f] = 1; [void]$list.Items.Add($item)
        }
    }
    $list.EndUpdate(); $lblTop.Text = "Drop videos or folders here:   ($($list.Items.Count) in the list)"
    if ($skipped) { Write-Log "$skipped videos in folders called `"small`" left out: they are already converted." }
    $probe.Start()
}

function Update-Info($r) {
    if ($r.Info) { return }
    $i = $r.Info = Get-Info $r.Path
    if (-not $i.Ok) { $r.Item.SubItems[2].Text = '-'; Set-Result $r 'No picture in this file' 'Firebrick'; return }
    $r.Item.SubItems[2].Text = "$($i.W)x$($i.H)  $([math]::Round($i.Fps, 1)) fps" + $(if ($i.Alpha) { ' +alpha' })
    $r.Item.SubItems[3].Text = '{0}:{1:00}' -f [math]::Floor($i.Dur / 60), [math]::Floor($i.Dur % 60)
}
$probe = New-Object Windows.Forms.Timer -Property @{ Interval = 30 }  # one file per tick, so the window stays alive with hundreds of videos
$probe.Add_Tick({ $r = Get-Rows | Where-Object { -not $_.Info } | Select-Object -First 1; if ($r) { Update-Info $r } else { $probe.Stop() } })

$form.Add_DragEnter({ if (-not $btnStop.Enabled -and $_.Data.GetDataPresent('FileDrop')) { $_.Effect = 'Copy' } })
$form.Add_DragDrop({ Add-Paths $_.Data.GetData('FileDrop') })
$btnFiles.Add_Click({
    $d = New-Object Windows.Forms.OpenFileDialog -Property @{ Multiselect = $true; Filter = 'Videos|' + (($VideoExt | ForEach-Object { "*$_" }) -join ';') }
    if ($d.ShowDialog() -eq 'OK') { Add-Paths $d.FileNames }
})
$btnFolder.Add_Click({ $d = New-Object Windows.Forms.FolderBrowserDialog; if ($d.ShowDialog() -eq 'OK') { Add-Paths @($d.SelectedPath) } })
function Remove-Rows($items) { foreach ($i in $items) { $S.Paths.Remove($i.Tag.Path); $i.Remove() }; $lblTop.Text = "Drop videos or folders here:   ($($list.Items.Count) in the list)" }
$btnRemove.Add_Click({ Remove-Rows @($list.SelectedItems) })
$list.Add_KeyDown({ if ($_.KeyCode -eq 'Delete' -and $btnRemove.Enabled) { Remove-Rows @($list.SelectedItems) } })
$btnClear.Add_Click({ Remove-Rows @($list.Items) })
$btnOut.Add_Click({ $d = New-Object Windows.Forms.FolderBrowserDialog; if ($d.ShowDialog() -eq 'OK') { $txtOut.Text = $d.SelectedPath } })
$btnOpen.Add_Click({ if (Test-Path -LiteralPath $S.LastDir) { Start-Process explorer.exe "`"$($S.LastDir)`"" } })

# --- work ---
$timer = New-Object Windows.Forms.Timer -Property @{ Interval = 250 }

function Set-Busy($busy) {
    foreach ($c in $btnGo, $btnEst, $btnFiles, $btnFolder, $btnRemove, $btnClear, $btnCompare, $cbRes, $cbMode, $cbFps, $chkAudio, $chkLoop, $chkFast, $txtOut, $btnOut) { $c.Enabled = -not $busy }
    $btnStop.Enabled = $busy
    [void][VJ.Win]::SetThreadExecutionState($(if ($busy) { [uint32]2147483649 } else { [uint32]2147483648 }))  # the PC does not fall asleep halfway
    if (-not $busy) { $form.Text = 'VJ Shrink 2.0.1'; $lblTime.Text = '' }
}

function Get-Options { @{ Mode = $cbMode.Text; Res = $cbRes.Text.Trim(); Fps = $cbFps.Text; Audio = $chkAudio.Checked; Loop = $chkLoop.Checked; Fast = $chkFast.Checked } }

# 1.0 and not 1 in Min/Max: PowerShell rounds the other number when the first is a whole one
# Work left is counted in seconds x picture size: a 4K minute takes longer than a 720p minute
function Get-Weight($r) { if ($r.Info.Ok) { $r.Info.Dur * $r.Info.W * $r.Info.H } else { 0 } }
function Show-Progress($part) {
    $n = $S.Rows.Count; $known = -not ($S.Rows | Where-Object { -not $_.Info })
    if ($known -and $S.Kind -eq 'Convert') {
        if (-not $S.Total) { $S.Total = ($S.Rows | ForEach-Object { Get-Weight $_ } | Measure-Object -Sum).Sum }
        $all = if ($S.Total) { ($S.DoneWeight + $part * (Get-Weight $S.Row)) / $S.Total } else { 0 }
    } else { $all = ($S.Done + $part) / $n }
    $all = [math]::Min(1.0, $all); $bar.Value = [int]($all * 1000)
    $text = 'Video {0} of {1}' -f [math]::Min($S.Done + 1, $n), $n
    $sec = $S.Clock.Elapsed.TotalSeconds
    if ($known -and $sec -gt 5 -and $all -gt 0.02) {
        $left = $sec * (1 - $all) / $all
        $text += if ($left -ge 3600) { ' - about {0:N1} hours left' -f ($left / 3600) } elseif ($left -ge 60) { ' - about {0:N0} min left' -f ($left / 60) } else { ' - less than a minute left' }
    }
    $lblTime.Text = $text; $form.Text = '{0:P0} - VJ Shrink' -f $all
}

function Complete-Job {
    $j = $S.Job; $r = $S.Row; $errors = $S.Err.Result.Trim(); $name = Split-Path $r.Path -Leaf
    $S.Proc = $null
    if ($S.ExitCode -ne 0) {
        Remove-Item -LiteralPath $j.Write -ErrorAction SilentlyContinue  # no half-written files
        $S.Failed++; Set-Result $r 'FAILED (see below)' 'Firebrick'; Write-Log "FAIL $name : $errors"; return
    }
    if ($S.Kind -eq 'Compare') { Set-Result $r ''; try { Show-Compare $j } finally { Remove-Item -LiteralPath $j.Write }; return }
    $was = Get-MB $r.Path
    if ($j.Sample) {
        $mb = Get-EstimateMB $j; Remove-Item -LiteralPath $j.Write
        $r.EstMB = $mb; $S.EstTotal += $mb
        $rate = if ($j.OutDur) { $mb / $j.OutDur } else { 0 }
        $r.Item.SubItems[4].Text = '~{0}, {1:N1} MB/s' -f (Format-MB $mb), $rate
        if ($rate -gt $PendriveMBps) { Set-Result $r 'Too heavy for a pendrive' 'DarkOrange' } elseif ($mb -gt $was) { Set-Result $r 'Bigger than now' 'DarkOrange' } else { Set-Result $r '' }
        return
    }
    if (Test-Path -LiteralPath $j.Out) { [IO.File]::Replace($j.Write, $j.Out, [NullString]::Value) } else { [IO.File]::Move($j.Write, $j.Out) }
    $mb = Get-MB $j.Out; $S.WasTotal += $was; $S.NewTotal += $mb; $S.LastDir = Split-Path $j.Out; $btnOpen.Enabled = $true
    $r.Item.SubItems[4].Text = '{0}, {1:N1} MB/s' -f (Format-MB $mb), ($mb / [math]::Max($j.OutDur, 0.1))
    # the new video must be as long as it should be
    $got = (Get-Info $j.Out).Dur; $short = [math]::Abs($got - $j.OutDur) -gt [math]::Max(0.5, $j.OutDur * 0.02)
    $S.Good++
    if ($short) { $S.Check++; Set-Result $r 'CHECK: other length' 'DarkOrange'; Write-Log ('CHECK {0} : {1:N1} s long, should be {2:N1} s. Look at it before you use it.' -f $name, $got, $j.OutDur) }
    elseif ($errors) { $S.Check++; Set-Result $r 'CHECK: damaged source' 'DarkOrange'; Write-Log "CHECK $name : the original has damaged parts. Look at the new one before you use it." }
    elseif ($j.LostAlpha) { Set-Result $r 'OK, see-through is black' 'DarkOrange'; Write-Log "$name is a see-through video; $($j.Mode) cannot keep that. Use Smooth medium." }
    elseif ($mb -gt $was) { Set-Result $r 'OK, but bigger' 'DarkOrange' }
    else { Set-Result $r ('OK, {0:N1}x smaller' -f ($was / $mb)) 'DarkGreen' }
}

function Complete-Queue {
    $timer.Stop(); Set-Busy $false; $bar.Value = 0
    if ($S.Kind -eq 'Estimate') {
        $free = Get-FreeMB $S.Rows[0].Out
        $line = "TOTAL about $(Format-MB $S.EstTotal)"
        if ($free -lt [double]::MaxValue) { $line += ' - free on {0} {1}' -f [IO.Path]::GetPathRoot($S.Rows[0].Out), (Format-MB $free) }
        if ($S.EstTotal -gt $free) { $line += '  NOT ENOUGH SPACE!' }
        Write-Log $line
    } elseif ($S.Kind -eq 'Convert') {
        Write-Log "--- Done: $($S.Good) converted, $($S.Failed) failed, $($S.Check) to check. $(Format-MB $S.WasTotal) -> $(Format-MB $S.NewTotal) ---"
    }
}

function Start-Next {
    $r = $S.Row = $S.Queue.Dequeue(); Update-Info $r
    if (-not $r.Info.Ok) { $S.Failed++; Set-Result $r 'No picture in this file' 'Firebrick'; Write-Log "FAIL $(Split-Path $r.Path -Leaf) : no picture in this file"; $S.Done++; return }
    $convert = $S.Kind -eq 'Convert'
    if ($convert) {
        $free = Get-FreeMB $r.Out
        if ($free -lt [math]::Max(1024.0, $r.EstMB + 500)) {
            Write-Log "STOPPED: only $(Format-MB $free) free on $([IO.Path]::GetPathRoot($r.Out)). Make room, then press Convert again."
            Set-Result $r 'Disk is full' 'Firebrick'; $S.Queue.Clear(); return
        }
        [void][IO.Directory]::CreateDirectory((Split-Path $r.Out))
    }
    $j = $S.Job = Get-Job $r.Path $r.Out $S.Options $r.Info -Sample:(-not $convert)
    $psi = New-Object Diagnostics.ProcessStartInfo -Property @{ FileName = $ffmpeg; Arguments = $j.Args; UseShellExecute = $false; CreateNoWindow = $true
        RedirectStandardError = $true; RedirectStandardOutput = $true; StandardErrorEncoding = [Text.Encoding]::UTF8 }
    $S.Proc = [Diagnostics.Process]::Start($psi)
    $S.Err = $S.Proc.StandardError.ReadToEndAsync()  # keep reading so ffmpeg never blocks on a full pipe
    $S.Line = $S.Proc.StandardOutput.ReadLineAsync(); $S.Part = 0
    try { $S.Proc.PriorityClass = 'BelowNormal' } catch {}  # Resolume and the rest of the PC go first
    Set-Result $r '...'; $r.Item.EnsureVisible()
}

$timer.Add_Tick({
    try {
        if ($S.Proc) {
            while ($S.Line -and $S.Line.IsCompleted) {
                $l = $S.Line.Result
                if ($null -eq $l) { $S.Line = $null; break }
                if ($l -match '^out_time_us=(\d+)') { $S.Part = [math]::Min(1.0, [long]$Matches[1] / 1e6 / [math]::Max($(if ($S.Job.Sample) { $S.Job.SampleDur } else { $S.Job.OutDur }), 0.1)) }
                $S.Line = $S.Proc.StandardOutput.ReadLineAsync()
            }
            if (-not $S.Proc.HasExited) { $S.Row.Item.SubItems[5].Text = '{0:P0}' -f $S.Part; Show-Progress $S.Part; return }
            $S.ExitCode = $S.Proc.ExitCode
            Complete-Job; $S.Done++; $S.DoneWeight += Get-Weight $S.Row
        }
        if ($S.Queue.Count -eq 0) { Complete-Queue; return }
        Start-Next
    } catch {
        $S.Proc = $null; $S.Failed++; $S.Done++
        Set-Result $S.Row 'FAILED (see below)' 'Firebrick'; Write-Log "FAIL $(Split-Path $S.Row.Path -Leaf) : $_"
        if ($S.Job.Write) { Remove-Item -LiteralPath $S.Job.Write -ErrorAction SilentlyContinue }
    }
})

function Confirm-Replace($n, $names) {
    [Windows.Forms.MessageBox]::Show("$n of the new videos are already there:`n`n$names`n`nYes = make them again (the old results are replaced)`nNo = skip those`nCancel = do nothing", 'VJ Shrink', 'YesNoCancel', 'Question', 'Button2')
}

function Start-Queue($kind, $rows) {
    $o = Get-Options; $outDir = $txtOut.Text.Trim().Trim('"')
    if (-not $rows) { Write-Log 'Add some videos first.'; return }
    if ($cbRes.Items -notcontains $o.Res -and $o.Res -notmatch '^\d{2,5}\s*[x*]\s*\d{2,5}$') { Write-Log "Size `"$($o.Res)`" is not clear. Pick one, or type it like 1460x600."; return }
    if ($outDir -and $outDir -notmatch '^([a-zA-Z]:\\|\\\\)') { Write-Log "`"Save to`" must be a full folder, like D:\Loops."; return }
    try { Set-OutPaths $rows $outDir $o.Mode } catch { Write-Log "`"Save to`" is not a good folder name: $_"; return }

    if ($kind -eq 'Convert') {
        $there = @($rows | Where-Object { Test-Path -LiteralPath $_.Out })
        if ($there) {
            $names = (@($there | Select-Object -First 5 | ForEach-Object { Split-Path $_.Out -Leaf }) + $(if ($there.Count -gt 5) { '...' })) -join "`n"
            $answer = Confirm-Replace $there.Count $names
            if ($answer -eq 'Cancel') { return }
            if ($answer -eq 'No') { foreach ($r in $there) { Set-Result $r 'Skipped, already there' 'Gray' }; $rows = @($rows | Where-Object { $there -notcontains $_ }) }
            if (-not $rows) { Write-Log 'Nothing to do: all of them are already there.'; return }
        }
    }
    if ($o.Fast -and $Modes[$o.Mode].Crf) {
        if ($null -eq $S.Nvenc) { $S.Nvenc = Invoke-Quiet '-f lavfi -i color=s=256x256 -frames:v 1 -c:v h264_nvenc -f null -' }
        if (-not $S.Nvenc) { $o.Fast = $chkFast.Checked = $false; Write-Log 'No NVIDIA card that can do this: the processor makes the files (slower, same picture).' }
    }
    $S.Options = $o; $S.Kind = $kind; $S.Rows = @($rows); $S.Clock = [Diagnostics.Stopwatch]::StartNew(); $S.Job = $null
    foreach ($k in 'Done', 'DoneWeight', 'Total', 'Good', 'Failed', 'Check', 'EstTotal', 'WasTotal', 'NewTotal') { $S[$k] = 0 }
    $S.Queue.Clear(); foreach ($r in $rows) { $S.Queue.Enqueue($r); if ($kind -ne 'Compare') { Set-Result $r '' } }
    if ($kind -ne 'Compare') { Write-Log "--- $(if ($kind -eq 'Estimate') { 'Estimating' } else { 'Converting' }) $(@($rows).Count): $($o.Mode), $($o.Res), fps $($o.Fps)$(if ($o.Loop) { ', make it loop' }) ---" }
    Set-Busy $true; $timer.Start()
}
$btnGo.Add_Click({ Start-Queue 'Convert' @(Get-Rows) })
$btnEst.Add_Click({ Start-Queue 'Estimate' @(Get-Rows) })
$btnCompare.Add_Click({
    $i = if ($list.SelectedItems.Count) { $list.SelectedItems[0] } elseif ($list.Items.Count) { $list.Items[0] }
    Start-Queue 'Compare' @(if ($i) { $i.Tag })
})

# --- before / after: the very same frame from the original and from the converted sample ---
function Get-ComparePictures($j) {
    $at = [math]::Min(1.0, $j.SampleDur / 2)
    foreach ($a in "$($j.Src) -vf `"$($j.Vf)`"", "-i `"$($j.Write)`"") {
        $png = Join-Path $env:TEMP ("vjshrink_" + [guid]::NewGuid().ToString('N') + '.png')
        if (-not (Invoke-Quiet "$a -an -ss $at -frames:v 1 -pix_fmt rgb24 `"$png`"")) { throw 'no picture to compare' }
        $bytes = [IO.File]::ReadAllBytes($png); Remove-Item -LiteralPath $png
        [Drawing.Image]::FromStream((New-Object IO.MemoryStream (, $bytes)))
    }
}
function Show-Compare($j) {
    $C = @{}; $C.Before, $C.After = Get-ComparePictures $j
    $C.Name = "$($j.Mode), {0:N1} MB/s" -f ((Get-MB $j.Write) / [math]::Max($j.SampleDur, 0.1))
    $w = New-Object Windows.Forms.Form -Property @{ WindowState = 'Maximized'; BackColor = 'Black'; KeyPreview = $true; Font = $form.Font }
    $pic = New-Object Windows.Forms.PictureBox -Property @{ Dock = 'Fill'; SizeMode = 'Zoom' }
    $lbl = New-Object Windows.Forms.Label -Property @{ Dock = 'Top'; Height = [int](34 * $zoom); ForeColor = 'White'; BackColor = 'Black'; TextAlign = 'MiddleCenter'; Font = $bold }
    $w.Controls.Add($pic); $w.Controls.Add($lbl)
    $flip = { param($before)
        $pic.Image = if ($before) { $C.Before } else { $C.After }
        $lbl.Text = if ($before) { 'ORIGINAL' } else { "NEW ($($C.Name))   -   hold the mouse button or the space bar to see the original, Esc closes" }
        $w.Text = $lbl.Text }
    $pic.Add_MouseDown({ & $flip $true }); $pic.Add_MouseUp({ & $flip $false })
    $w.Add_KeyDown({ if ($_.KeyCode -eq 'Escape') { $w.Close() } elseif ($_.KeyCode -eq 'Space') { & $flip $true } })
    $w.Add_KeyUp({ if ($_.KeyCode -eq 'Space') { & $flip $false } })
    & $flip $false
    $timer.Stop(); try { [void]$w.ShowDialog($form) } finally { $timer.Start(); $C.Before.Dispose(); $C.After.Dispose(); $w.Dispose() }
}

function Stop-Current {
    $timer.Stop(); $S.Queue.Clear()
    if ($S.Proc) {
        if (-not $S.Proc.HasExited) { $S.Proc.Kill(); $S.Proc.WaitForExit() }
        Remove-Item -LiteralPath $S.Job.Write -ErrorAction SilentlyContinue
        Set-Result $S.Row 'Stopped' 'Gray'; $S.Proc = $null
    }
}
$btnStop.Add_Click({ Stop-Current; Set-Busy $false; $bar.Value = 0; Write-Log '--- Stopped ---' })

# --- remembers the last settings ---
function Save-Settings { try { (Get-Options) + @{ Out = $txtOut.Text } | ConvertTo-Json | Set-Content -LiteralPath $SettingsFile -Encoding UTF8 } catch {} }
function Restore-Settings {
    try { $o = Get-Content -LiteralPath $SettingsFile -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json } catch { return }
    if ($Modes.Contains("$($o.Mode)")) { $cbMode.Text = $o.Mode }
    if ($o.Res) { $cbRes.Text = $o.Res }
    if ($cbFps.Items -contains $o.Fps) { $cbFps.Text = $o.Fps }
    $chkAudio.Checked = $o.Audio; $chkLoop.Checked = $o.Loop; $chkFast.Checked = $o.Fast; $txtOut.Text = $o.Out
}
$form.Add_FormClosing({
    if ($btnStop.Enabled -and $S.Kind -eq 'Convert' -and [Windows.Forms.MessageBox]::Show('Still converting. Stop and close?', 'VJ Shrink', 'YesNo', 'Question', 'Button2') -ne 'Yes') { $_.Cancel = $true; return }
    Stop-Current; Save-Settings
})

if ($NoShow) { return }
Restore-Settings
[void]$form.ShowDialog()
