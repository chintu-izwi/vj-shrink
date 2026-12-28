# VJ Shrink

Makes video loops smaller and smoother for Resolume and other VJ software. One file, Windows, free.

Made by **Chintu** ([@chintu-izwi](https://github.com/chintu-izwi)).

## Start

1. Install ffmpeg once. Open PowerShell and run: `winget install Gyan.FFmpeg`
2. Download `VJ Shrink.bat` (open it here on GitHub, then press the download button).
3. Double-click it. Windows may warn you about a file from the internet: you can open the file in Notepad and read all of it first.
4. Drop videos or folders in the window, pick a mode, press **Convert**.

Your original videos are not changed. The new ones go in a folder called `small` next to them, or where you choose.

## Modes

| Mode | What it makes | Good for |
|---|---|---|
| Small | H.264 | The smallest files, 1-2 layers |
| Medium | H.264 | Balance of size and picture |
| High quality | H.264 | Best picture, bigger files |
| Smooth small | H.264, every frame a keyframe, max 30 fps | Instant jumps, scratching, reverse play |
| Smooth medium | HAP, max 30 fps | Many layers at once. Keeps see-through (alpha). Very big files |
| Smooth high | HAP Q, max 30 fps | Like Smooth medium with a cleaner picture, twice as big |
| Resolume DXV | DXV, max 30 fps | Same picture as Smooth medium, about a quarter smaller. Only for Resolume, no see-through |

The 30 fps limit is for frame rate **Auto**; you can choose another one.

## What the buttons do

- **Estimate size** converts 4 seconds from the middle of each video and tells you about how big the result will be, and if it is too heavy for a pendrive.
- **Compare...** shows one picture of a video, before and after.
- **Size**: 4K, 1080p, 720p or original, or type the shape of your LED wall, like `1460x600`: the video fills it and the rest is cut off. It never enlarges a video.
- **Frame rate**: only lowers, never adds frames.
- **Fast (NVIDIA card)**: the graphics card makes the H.264 files. Without such a card the processor does it.
- **Make it loop**: for videos that jump when they start again. The last second fades into the first, so the video gets 1 second shorter. Leave it off for real loops.
- **Keep audio**: without it the sound is removed.

It asks before it replaces a file, never leaves half a file behind, and tells you when a source video is damaged.

## Not tested yet

Version 2.0.1 passes its own tests (`test.ps1`), but its files, above all **Resolume DXV**, have not been tried in Resolume itself yet. Try one video before you convert a whole folder.

## Something wrong?

Open an [issue](https://github.com/chintu-izwi/vj-shrink/issues) and paste the line that starts with `FAIL`.

MIT license. Not connected to Resolume. ffmpeg is a separate program with its own license.
