# VideoToFrames

Extract every frame from a video as a numbered PNG or JPG on Windows. A separate `contact-sheet.png` shows all frames in one grid. The original video stays untouched, and the app works locally.

**On this page:** [Start here](#start-here) · [Guide](#help-and-reference) · [Changelog](CHANGELOG.md)

## Start here

## Quick start

1. Download `VideoToFrames-1.0.0-windows.zip` from [Releases](https://github.com/SeanShaffer88/VideoToFrames/releases) and extract the entire ZIP.
2. Install [FFmpeg 6 or newer](https://ffmpeg.org/download.html) if you don't have it. Add it to PATH, or place `ffmpeg.exe` beside the scripts. The app also checks `C:\FFmpeg\bin` on a typical Windows installation. FFmpeg isn't bundled.
3. Open **VideoToFrames.exe** and choose a video. If you downloaded the source instead, open **VideoToFrames.cmd**.

For `holiday.mp4`, the first image is `holiday_frames\frame_000000001.png`. Open `holiday_frames\contact-sheet.png` to see all frames from left to right, then top to bottom. Thumbnails get smaller for long videos; the full-size frames do not change. A rerun makes `holiday_frames-2` rather than overwriting earlier images. PNGs can take a lot of space; use JPG for smaller files.

**Using the current source?** Open **VideoToFrames.cmd** and hold **Ctrl** or **Shift** to select more than one video. Each video gets its own folder, even if two videos share a name. If one video fails, the others still run. The picker warns once before a batch if extraction may take a while or a contact sheet may be large. Select **OK** to continue or **Cancel** to save nothing. To open the picker without warnings, run `powershell.exe -NoProfile -STA -File .\VideoToFrames.ps1 -SkipLargeWarnings`.

## Help and reference

<details>
<summary>Build, tests and automation</summary>

## Command line and local AI

```powershell
powershell.exe -NoProfile -File .\VideoToFrames.ps1 -Video "C:\Videos\holiday.mp4" -Format jpg -Json
```

With `-Json` the script doesn't open a window. It returns one JSON object with `ok`, `folder`, `frames`, `format` and `contactSheet` on success (exit 0). Extraction errors return `error` and any `partialFolder` (exit 1). Use `-FFmpegPath` to select a local FFmpeg executable. The caller needs permission to read the source and write beside it.

To use a batch from the current source, save an ordered list of paths in a UTF-8 JSON file, for example `["C:/Videos/first.mp4", "C:/Videos/second.mkv"]`. Relative paths use your current folder.

```powershell
powershell.exe -NoProfile -File .\VideoToFrames.ps1 -BatchList .\videos.json -Format jpg -Json
powershell.exe -NoProfile -File .\VideoToFrames.ps1 -BatchList .\videos.json -Preflight -Json
```

Batch JSON includes `ok`, `total`, `succeeded`, `failed`, and a `results` array in input order. An item has the same fields as a single-video result. Exit code 1 means at least one input failed or the list could not be read.

Commands run without warnings by default. Add `-WarnLarge` for optional notices without a prompt. Use `-Preflight` to see the estimates without saving any files. Both switches add `estimate` and `warnings` to each JSON result. A preflight success means the input file is accessible, not that it will extract. Video estimates use `ffprobe.exe` beside FFmpeg or on PATH; if it cannot read the details, the estimates are unknown. The contact sheet dimensions are estimates, not a PNG file size or a promise of how long the job will take.

The first real video track is extracted in display order without converting it to a constant frame rate. Cover art is ignored. Filenames show order, not timestamps. An incomplete run never gets the finished `_frames` name.

## Build and test

Use Windows PowerShell 5.1 or newer. Run `.\Build-Launcher.ps1` to build the icon-bearing launcher and icon in `dist\`. The EXE needs both scripts beside it. Run `.\Test.ps1` to test extraction, batch results, and large-job warnings with generated videos. It does not use your videos.

[Changelog](CHANGELOG.md) · [MIT license](LICENSE)

</details>
