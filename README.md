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
| Smooth medium | HAP, max 30 fps | Many layers at once. Very big files |

- **Estimate size** converts 4 seconds from the middle of each video and tells you about how big the result will be, and if it is too heavy for a pendrive.
- Resolution: 1080p, 720p or original. It never makes a video bigger.
- Frame rate: only lowers, never adds frames.
- Sound is removed unless you tick **Keep audio**.

## Something wrong?

Open an [issue](https://github.com/chintu-izwi/vj-shrink/issues) and paste the line that starts with `FAIL`.

MIT license. Not connected to Resolume. ffmpeg is a separate program with its own license.
