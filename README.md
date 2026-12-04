# VideoToFrames

Double-click **VideoToFrames.cmd** and choose a video. The tool saves numbered PNG images beside it. For example, `holiday.mp4` creates `holiday_frames\frame_000000001.png`. Run it again and you get a new folder rather than overwriting anything.

Requires Windows PowerShell 5.1 or newer and FFmpeg 6 or newer. The tool checks for FFmpeg on PATH, alongside the script, and in the Windows drive's FFmpeg folder. No video leaves your computer. Only the first real video track is extracted; cover art is ignored. Every decoded frame is exported in display order without converting to a constant frame rate. PNGs can use a lot of space; choose JPG for smaller files.

## Command line and AI

```powershell
powershell.exe -NoProfile -File .\VideoToFrames.ps1 -Video "C:\Videos\holiday.mp4" -Format png -Json
```

Use `-Format jpg` for JPEG, or `-FFmpegPath` for a different local FFmpeg executable. With `-Json`, read one JSON object from standard output. Exit code 0 means success and includes `folder` and `frames`; exit code 1 includes `error` and `partialFolder` (if an incomplete run left images). No GUI opens in JSON mode. A local AI needs shell access to this script, permission to read the video, and permission to write beside it.

An incomplete run never gets the finished `_frames` name. Numbered files represent frame order, not timestamps.

## What's new

- Turn a video into one image per frame without changing the original.
- Extract the same video again without losing your previous images.

Run Test.ps1 to check extraction on a generated variable-frame-rate clip. Nothing in your video folders is used by the test.
