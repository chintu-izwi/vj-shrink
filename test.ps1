# Test for VJ Shrink: makes its own small videos in the TEMP folder, converts them and checks the results (under a minute per part).
#   powershell -NoProfile -ExecutionPolicy Bypass -STA -File test.ps1            (everything)
#   ... -File test.ps1 -Part Convert   and   -Part Window   can run at the same time
param([ValidateSet('All', 'Convert', 'Window')]$Part = 'All')
$bat = Join-Path $PSScriptRoot 'VJ Shrink.bat'
. ([scriptblock]::Create((Get-Content -LiteralPath $bat -Raw))) -NoShow
$T = Join-Path $env:TEMP ('vjshrink_test_' + $PID); [void][IO.Directory]::CreateDirectory("$T\in\sub")
$SettingsFile = "$T\settings.json"
$S.Bad = 0
function Check($ok, $what) { if ($ok) { "  ok    $what" } else { $S.Bad++; "  WRONG $what" } }
function Run-All($jobs) {  # a few at a time
    $running = @()
    foreach ($a in $jobs) {
        while (@($running | Where-Object { -not $_.HasExited }).Count -ge 4) { Start-Sleep -Milliseconds 50 }
        $p = Start-Process $ffmpeg "-hide_banner -loglevel error -y $($a -replace '-progress pipe:1 ')" -NoNewWindow -PassThru; [void]$p.Handle; $running += $p
    }
    foreach ($p in $running) { $p.WaitForExit(); $p.ExitCode }
}
function Get-Pixel($file, $x, $y, $sec = 0, $fmt = 'rgba') {  # colour of one dot, read as bt709 like Resolume and players do for HD
    $raw = "$T\px$([guid]::NewGuid().ToString('N')).raw"
    [void](Invoke-Quiet "-ss $sec -i `"$file`" -vf `"scale=in_color_matrix=bt709,format=$fmt,crop=1:1:$x`:$y`" -frames:v 1 -f rawvideo `"$raw`"")
    [int[]][IO.File]::ReadAllBytes($raw)
}
function Near($a, $b, $max = 8) { -not (0..($b.Count - 1) | Where-Object { [math]::Abs($a[$_] - $b[$_]) -gt $max }) }
function Opt($mode, $more = @{}) { $o = @{ Mode = $mode; Res = '1080p'; Fps = 'Auto'; Audio = $false; Loop = $false; Fast = $false }; foreach ($k in $more.Keys) { $o[$k] = $more[$k] }; $o }

try {
    $odd = "It's 100% [a] & " + [string][char]0x0C2A + [char]0x0C4D + [char]0x0C30 + '.mp4'  # Telugu letters and signs in the name
    $odds = "$T\in\$odd"
    $x264 = '-c:v libx264 -preset ultrafast -pix_fmt yuv420p'
    $codes = Run-All @(
        "-f lavfi -i testsrc2=s=1280x720:r=60:d=9 -f lavfi -i sine=d=9 $x264 -c:a aac `"$T\in\$odd`""
        "-f lavfi -i testsrc2=s=1080x1920:r=30:d=2 $x264 `"$T\in\portrait.mp4`""
        "-f lavfi -i testsrc2=s=640x360:r=30:d=2 $x264 `"$T\in\same.mp4`""
        "-f lavfi -i testsrc2=s=640x360:r=30:d=2 $x264 `"$T\in\same.mov`""
        "-f lavfi -i testsrc2=s=640x360:r=25:d=2 $x264 `"$T\in\sub\deep.mkv`""
        "-f lavfi -i color=c=0xC82828@0.5:s=640x360:r=30:d=1,format=rgba -vf `"geq=r=200:g=40:b=40:a='if(lt(X,320),0,255)'`" -c:v prores_ks -profile:v 4444 -pix_fmt yuva444p10le `"$T\alpha.mov`""
        "-f lavfi -i color=c=0xC82828:s=640x360:r=30:d=1,format=rgba -vf `"geq=r=200:g=40:b=40:a='if(lt(X,320),0,255)'`" -c:v libvpx-vp9 -pix_fmt yuva420p `"$T\alpha.webm`""
        "-f lavfi -i color=c=0xC82828:s=1280x720:r=30:d=1 -vf scale=out_color_matrix=bt709:out_range=tv,format=yuv420p,setparams=colorspace=unknown $x264 `"$T\untagged.mp4`""
        "-f lavfi -i color=c=0xC82828:s=1280x720:r=30:d=1,format=rgb24 -c:v png `"$T\rgb.mov`""
        "-f lavfi -i testsrc2=s=720x576:r=50:d=2 -vf interlace,setfield=tff -c:v mpeg2video -b:v 8M -flags +ildct+ilme `"$T\interlaced.mpg`""
        "-f lavfi -i testsrc2=s=1280x720:r=30:d=1 -vf format=yuv420p10le,setparams=colorspace=bt2020nc:color_primaries=bt2020:color_trc=arib-std-b67 -c:v libx265 -x265-params log-level=error `"$T\hdr.mp4`""
        "-f lavfi -i color=black:s=320x180:r=60:d=4.05 -f lavfi -i sine=d=4.05 -vf `"geq=lum='16+50*T':cb=128:cr=128`" $x264 -c:a aac `"$T\ramp.mp4`""
        "-f lavfi -i color=c=0xC82828:s=640x360:r=30:d=1 -vf format=gbrp,zscale=matrix=ycgco:range=full,format=yuv420p $x264 -colorspace ycgco -color_range pc `"$T\ycgco.mp4`""
        "-f lavfi -i testsrc2=s=5120x720:r=30:d=1 $x264 `"$T\wide.mp4`""
    )
    Check (-not ($codes | Where-Object { $_ })) 'test videos made'

    if ($Part -ne 'Window') {
    # name, source, options, checks on the finished file ($i = its info, $out = its path)
    $nv = Invoke-Quiet '-f lavfi -i color=s=256x256 -frames:v 1 -c:v h264_nvenc -f null -'
    $red = 200, 40, 40
    $cases = @(
        foreach ($m in $Modes.Keys) { , @("mode $m", $odds, (Opt $m), { $want = if ($Modes[$c[2].Mode].Gpu) { $Modes[$c[2].Mode].Gpu -replace '_.*' } else { 'h264' }
            $i.Codec -eq $want -and $i.W -eq 1280 -and $i.H -eq 720 -and [math]::Abs($i.Dur - 9) -lt 0.05 -and $i.Fps -eq $(if ($Modes[$c[2].Mode].Half) { 30 } else { 60 }) -and -not $i.Audio }) }
        if ($nv) { , @('NVIDIA Medium', $odds, (Opt 'Medium' @{ Fast = $true }), { $i.Codec -eq 'h264' -and -not $i.Untagged -and $i.Fps -eq 60 })
                   , @('NVIDIA Smooth small: all keyframes', $odds, (Opt 'Smooth small' @{ Fast = $true }), { -not (& ffprobe -v error -select_streams v -show_entries packet=flags -of csv=p=0 $out | Where-Object { $_ -notlike 'K*' }) }) }
        , @('wide wall with Fast on: processor instead', "$T\wide.mp4", (Opt 'Small' @{ Fast = $true; Res = 'Keep original' }), { $i.W -eq 5120 })
        , @('sound kept', $odds, (Opt 'Smooth medium' @{ Audio = $true }), { $i.Audio })
        , @('portrait 720p', "$T\in\portrait.mp4", (Opt 'Small' @{ Res = '720p' }), { $i.W -eq 720 -and $i.H -eq 1280 })
        , @('own size 1460x600', "$T\wide.mp4", (Opt 'Smooth medium' @{ Res = '1460x600' }), { $i.W -eq 1460 -and $i.H -eq 600 })
        , @('own size never enlarges', "$T\in\same.mp4", (Opt 'Small' @{ Res = '1460x600' }), { $i.W -eq 640 -and [math]::Abs($i.H - 263) -le 2 })
        , @('see-through kept (ProRes)', "$T\alpha.mov", (Opt 'Smooth medium'), { (Get-Pixel $out 100 100)[3] -lt 8 -and (Near (Get-Pixel $out 500 100) ($red + 255)) })
        , @('see-through kept (WebM)', "$T\alpha.webm", (Opt 'Smooth high'), { (Get-Pixel $out 100 100)[3] -lt 8 -and (Get-Pixel $out 500 100)[3] -gt 247 })
        , @('see-through becomes black in H.264', "$T\alpha.mov", (Opt 'Medium'), { $j.LostAlpha -and (Near (Get-Pixel $out 100 100) (0, 0, 0)) -and (Near (Get-Pixel $out 500 100) $red) })
        , @('see-through becomes black in DXV', "$T\alpha.mov", (Opt 'Resolume DXV'), { $j.LostAlpha -and (Near (Get-Pixel $out 100 100) (0, 0, 0)) })
        , @('colour: untagged HD to HAP', "$T\untagged.mp4", (Opt 'Smooth medium'), { Near (Get-Pixel $out 9 9) $red })
        , @('colour: untagged HD to H.264', "$T\untagged.mp4", (Opt 'Medium'), { (Near (Get-Pixel $out 9 9) $red) -and -not $i.Untagged })
        , @('colour: RGB to H.264', "$T\rgb.mov", (Opt 'Medium'), { Near (Get-Pixel $out 9 9) $red })
        , @('colour: DXV High Quality (YCoCg) to H.264', "$T\ycgco.mp4", (Opt 'Medium'), { (Get-Info $c[1]).Ycgco -and (Near (Get-Pixel $out 9 9) $red) })
        , @('colour: DXV High Quality (YCoCg) to HAP', "$T\ycgco.mp4", (Opt 'Smooth medium'), { Near (Get-Pixel $out 9 9) $red })
        , @('colour: RGB to HAP', "$T\rgb.mov", (Opt 'Smooth medium'), { Near (Get-Pixel $out 9 9) $red })
        , @('interlaced', "$T\interlaced.mpg", (Opt 'Medium'), { -not $i.Interlaced -and $i.Fps -eq 25 })
        , @('phone HDR', "$T\hdr.mp4", (Opt 'Medium'), { -not $i.Hdr -and $i.W -eq 1280 })
        , @('make it loop: 60 fps', "$T\ramp.mp4", (Opt 'High quality' @{ Loop = $true; Audio = $true }), { $first = (Get-Pixel $out 9 9)[0]; $last = (Get-Pixel $out 9 9 3.03)[0]
            $i.Frames -eq 183 -and $i.Audio -and [math]::Abs($first - $last) -le 5 })
        , @('make it loop: a 2 second video fades half a second', "$T\in\same.mp4", (Opt 'Small' @{ Loop = $true }), { $i.Frames -eq 45 })
        , @('make it loop: HAP 30 fps', "$T\ramp.mp4", (Opt 'Smooth medium' @{ Loop = $true }), { $i.Frames -in 91, 92 -and [math]::Abs((Get-Pixel $out 9 9)[0] - (Get-Pixel $out 9 9 3)[0]) -le 8 })
    )
    $n = 0; $jobs = foreach ($c in $cases) { $n++; $out = "$T\out$n"; $o = $c[2]; , @{ C = $c; J = (Get-Job $c[1] $out $o (Get-Info $c[1])) } }
    $codes = @(Run-All ($jobs | ForEach-Object { $_.J.Args }))
    for ($k = 0; $k -lt $jobs.Count; $k++) {
        $c = $jobs[$k].C; $j = $jobs[$k].J; $out = $j.Write; $i = Get-Info $out
        Check ($codes[$k] -eq 0 -and $i.Ok -and [math]::Abs($i.Dur - $j.OutDur) -lt 0.1 -and (& $c[3])) $c[0]
    }

    }
    if ($Part -ne 'Convert') {
    # the window itself, with its real buttons
    $form.StartPosition = 'Manual'; $form.Location = '-3000,0'; $form.ShowInTaskbar = $false; $form.Show()
    function Wait-Done { $w = [Diagnostics.Stopwatch]::StartNew(); do { [Windows.Forms.Application]::DoEvents(); if ($S.Part -gt 0 -and $S.Part -lt 1) { $S.Halfway = $true }; Start-Sleep -Milliseconds 20 } while ($btnStop.Enabled -and $w.Elapsed.TotalSeconds -lt 60) }
    function Confirm-Replace { $S.Asked++; $S.Answer }
    'not a video' | Set-Content "$T\in\fake.mp4"
    $b = [IO.File]::ReadAllBytes("$T\in\portrait.mp4"); for ($k = [int]($b.Length * 0.4); $k -lt $b.Length * 0.6; $k++) { $b[$k] = 7 }; [IO.File]::WriteAllBytes("$T\in\damaged.mp4", $b)
    Add-Paths @("$T\in"); Add-Paths @("$T\in"); Check ($list.Items.Count -eq 7) 'folder with subfolders added once'
    $txtOut.Text = "$T\result"; $cbMode.Text = 'Small'
    $btnEst.PerformClick(); Wait-Done; Check ($log.Text -match 'TOTAL about' -and $list.Items[0].SubItems[4].Text -like '~*MB/s') 'estimate'
    $btnGo.PerformClick(); Wait-Done
    $made = @(Get-ChildItem -LiteralPath "$T\result" -Recurse -File | ForEach-Object { $_.FullName.Substring("$T\result\".Length) })
    Check ($made -contains 'sub\deep.mp4' -and $made -contains 'same.mp4' -and $made -contains $odd -and @($made -like 'same (m*').Count -eq 1 -and $made.Count -eq 6) "results: folders kept, no name used twice"
    $byName = @{}; Get-Rows | ForEach-Object { $byName[(Split-Path $_.Path -Leaf)] = $_.Item.SubItems[5].Text }
    Check ($byName['fake.mp4'] -like 'No picture*' -and $byName['damaged.mp4'] -like 'CHECK*') "broken files are named ($($byName['damaged.mp4']))"
    Check $S.Halfway 'progress moves between 0 and 100%'
    Check ($log.Text -match 'Done: 6 converted, 1 failed') 'summary'
    $time = { (Get-ChildItem -LiteralPath "$T\result" -Recurse -File | Measure-Object LastWriteTimeUtc -Maximum).Maximum }; $before = & $time
    $S.Asked = 0; $S.Answer = 'Cancel'; $btnGo.PerformClick(); Wait-Done; $S.Answer = 'No'; $btnGo.PerformClick(); Wait-Done
    Check ($S.Asked -eq 2 -and (& $time) -eq $before) 'asks before replacing; Cancel and No replace nothing'
    $S.Answer = 'Yes'; $btnGo.PerformClick(); Wait-Done; Check ((& $time) -gt $before) 'Yes replaces'
    $kept = (Get-Item -LiteralPath "$T\result\$odd").Length; $cbMode.Text = 'High quality'; $chkFast.Checked = $false
    $btnGo.PerformClick(); $w = [Diagnostics.Stopwatch]::StartNew(); while (-not $S.Proc -and $w.Elapsed.TotalSeconds -lt 10) { [Windows.Forms.Application]::DoEvents() }
    $btnStop.PerformClick()
    Check (-not (Get-ChildItem -LiteralPath $T -Recurse -Filter *.vjpart | Where-Object FullName -like '*\result\*') -and (Get-Item -LiteralPath "$T\result\$odd").Length -eq $kept) 'Stop leaves the finished file and no half one'
    $txtOut.Text = "$T\in"; Set-OutPaths @(Get-Rows) "$T\in" 'Small'
    Check (-not (Get-Rows | Where-Object { Test-Path -LiteralPath $_.Out })) 'never lands on a source video'
    $cbRes.Text = 'big'; $btnGo.PerformClick(); Check (-not $btnStop.Enabled -and $log.Text -match 'is not clear') 'wrong size is refused'
    $cbRes.Text = '1460x600'; $chkLoop.Checked = $true; Save-Settings; $cbRes.Text = '720p'; $chkLoop.Checked = $false; Restore-Settings
    Check ($cbRes.Text -eq '1460x600' -and $chkLoop.Checked -and $cbMode.Text -eq 'High quality') 'settings remembered'
    $js = Get-Job $odds '' (Opt 'Smooth medium') (Get-Info $odds) -Sample; [void](Run-All @($js.Args)); $pics = @(Get-ComparePictures $js); Remove-Item -LiteralPath $js.Write
    $d = 0; foreach ($x in 100, 700, 1200) { $p = $pics[0].GetPixel($x, 500); $q = $pics[1].GetPixel($x, 500); $d = [math]::Max($d, [math]::Abs($p.R - $q.R) + [math]::Abs($p.G - $q.G) + [math]::Abs($p.B - $q.B)) }
    Check ($pics.Count -eq 2 -and $d -lt 40) "compare shows the same frame twice"
    $pics | ForEach-Object { $_.Dispose() }
    $form.Hide()
    }
} finally { Stop-Current; Remove-Item -LiteralPath $T -Recurse -Force -ErrorAction SilentlyContinue }
if ($S.Bad) { "$($S.Bad) WRONG"; exit 1 } else { 'ALL OK' }
