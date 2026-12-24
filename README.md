<div align="center">

<h1>VideoToFrames</h1>
<p><strong>Extract video or GIF frames locally, then browse them in a contact sheet.</strong></p>
<p><a href="https://github.com/SeanShaffer88/VideoToFrames/releases/download/v1.3.0/VideoToFrames-v1.3.0-x64-Setup.exe">Windows Setup</a> · <a href="https://github.com/SeanShaffer88/VideoToFrames/releases/download/v1.3.0/VideoToFramesPortable_1.3.0.paf.exe">PortableApps</a> · <a href="https://github.com/SeanShaffer88/VideoToFrames/releases/download/v1.3.0/SHA256SUMS.txt">SHA-256</a> · <a href="https://github.com/SeanShaffer88/VideoToFrames/releases/tag/v1.3.0">Release notes v1.3.0</a> · <a href="#start-here">Quick start</a> · <a href="CHANGELOG.md">Changelog</a></p>
<p><a href="https://github.com/SeanShaffer88/VideoToFrames/releases/tag/v1.3.0"><img src="https://img.shields.io/github/v/release/SeanShaffer88/VideoToFrames" alt="Latest release"></a>
<a href="#start-here"><img src="https://img.shields.io/badge/platform-Windows-555555" alt="Supported target"></a>
<a href="LICENSE"><img src="https://img.shields.io/github/license/SeanShaffer88/VideoToFrames" alt="MIT license"></a>
<a href="https://github.com/SeanShaffer88/VideoToFrames/releases"><img src="https://img.shields.io/github/downloads/SeanShaffer88/VideoToFrames/total?label=asset%20downloads" alt="Release asset downloads"></a>
<a href="https://github.com/SeanShaffer88/VideoToFrames/actions/runs/48971515851"><img src="https://img.shields.io/badge/v1.3.0%20package%20checks-passed-brightgreen" alt="v1.3.0 package checks passed"></a></p>
<p>Quick guides: <a href="#start-here">English</a> · <a href="docs/i18n/README.es.md">Español</a> · <a href="docs/i18n/README.fr.md">Français</a> · <a href="docs/i18n/README.de.md">Deutsch</a> · <a href="docs/i18n/README.it.md">Italiano</a> · <a href="docs/i18n/README.pt-BR.md">Português (Brasil)</a> · <a href="docs/i18n/README.pl.md">Polski</a> · <a href="docs/i18n/README.ja.md">日本語</a> · <a href="docs/i18n/README.zh-Hans.md">简体中文</a></p>
<p><sub>Localized quick guides are machine-assisted and pending native-language review; they do not imply app-interface localization.</sub></p>
</div>

Extract every frame from a video or an animated GIF as a numbered PNG or JPG on Windows. A separate `contact-sheet.png` shows all frames in one grid. VideoToFrames works locally and leaves the original file in place by default.

**On this page:** [Start here](#start-here) · [Guide](#help-and-reference) · [Changelog](CHANGELOG.md)

## Start here

1. Choose [Windows Setup or PortableApps](https://github.com/SeanShaffer88/VideoToFrames/releases).
2. Install [FFmpeg 6 or newer](https://ffmpeg.org/download.html) if you do not already have it. The packages do not include FFmpeg. Put its folder on PATH, or put a complete local build with its DLLs and license in the app's tools/ffmpeg folder. PortableApps also accepts Data/FFmpeg/bin.
3. Open **VideoToFrames.exe** (or **VideoToFramesPortable.exe** for PortableApps).

### Extract frames

- Select **Browse** to choose one video or GIF. VideoToFrames counts the frames first. It saves nothing until you confirm.
- Select **Stop Counting** to choose **Skip Count and Extract** or **Cancel Job**. If you skip, the counter shows the processed frames without guessing a total.
- For long jobs and large contact sheets, check the separate warning. To save fewer frames, stop the job and change the interval in **Options**. No command window opens.
- Use Tab to move between controls and Enter to activate a button. Press Esc to stop counting. Choose **Open Output Folder** when the job finishes. The window follows the Windows contrast theme.
- Use **Options** to save one frame every few seconds or show timestamps on the contact sheet. **Every Frame** is the default. A video with gaps saves only real frames, not duplicates to fill empty intervals.

The output is next to the video. For holiday.mp4, open holiday_frames/contact-sheet.png to see the grid. Full-size images are also saved. The GUI continues a verified partial job and can reuse a verified finished job. It does not overwrite previous work.

Use VideoToFrames.cmd for the original multi-file picker. The command-line interface still supports batches, PNG, and JPG. An animated GIF gives one pass through the animation.

In **Options**, select **Move source to the Recycle Bin after this job** for an opt-in cleanup. It applies only to the next job. VideoToFrames keeps the source if extraction fails or Windows cannot move the file safely. It never falls back to permanent deletion.

## Help and reference

<details>
<summary>Build, tests and automation</summary>

## Command line and local AI

```powershell
powershell.exe -NoProfile -File .\VideoToFrames.ps1 -Video "C:\Videos\holiday.mp4" -Format jpg -Json
```

With `-Json` the script doesn't open a window. It returns one JSON object with `ok`, `folder`, `frames`, `format` and `contactSheet` on success (exit 0). Extraction errors return `error` and any `partialFolder` (exit 1). Use `-FFmpegPath` to select a local FFmpeg executable. The caller needs permission to read the source and write beside it.

To use a batch, save an ordered list of paths in a UTF-8 JSON file, for example `["C:/Videos/first.mp4", "C:/Videos/second.mkv"]`. Relative paths use your current folder.

```powershell
powershell.exe -NoProfile -File .\VideoToFrames.ps1 -BatchList .\videos.json -Format jpg -Json
powershell.exe -NoProfile -File .\VideoToFrames.ps1 -BatchList .\videos.json -Format jpg -Resume -Json
powershell.exe -NoProfile -File .\VideoToFrames.ps1 -BatchList .\videos.json -Preflight -Json
```

Batch JSON includes `ok`, `total`, `succeeded`, `failed`, and a `results` array in input order. An item has the same fields as a single-video result. Exit code 1 means at least one input failed or the list could not be read.

Add `-Resume` to the same `-Video` or `-BatchList` command to continue a job. This also reuses a finished result if all its images still pass the checks. If the input, image format, FFmpeg executable, or saved result changed, the app starts fresh. It does not overwrite earlier work. JSON includes `resume.status` (`continued`, `completed`, `new`, or `failed`) and `resume.reusedFrames` for each extraction attempt. In an incomplete job's `partialFolder`, the `ready` folder holds checked frames. Leave the hidden check files in place if you want to resume.

Commands run without warnings by default. Add `-WarnLarge` for optional notices without a prompt. Use `-Preflight` to see the estimates without saving any files. Both switches add `estimate` and `warnings` to each JSON result. A preflight success means the input file is accessible, not that it will extract. Video estimates use `ffprobe.exe` beside FFmpeg or on PATH; if it cannot read the details, the estimates are unknown. The contact sheet dimensions are estimates, not a PNG file size or a promise of how long the job will take.

Add -CountFrames to -Preflight to get an exact count instead of a metadata estimate. This can take time, but it creates no images. Use -SampleSeconds 10 for one saved frame per ten-second interval, or -TimestampSheet to label the grid. Timestamps use the video timing, not frame number divided by frame rate. They do not change the individual images. Use a larger sampling interval on long videos to keep labels readable.

Command-line examples for the new options:

    powershell.exe -NoProfile -File .\VideoToFrames.ps1 -Video .\clip.mkv -Preflight -CountFrames -SampleSeconds 10 -Json
    powershell.exe -NoProfile -File .\VideoToFrames.ps1 -Video .\clip.mkv -SampleSeconds 10 -TimestampSheet -Resume -ProgressEvents -Json
    powershell.exe -NoProfile -File .\VideoToFrames.ps1 -BatchList .\videos.json -SampleSeconds 10 -TimestampSheet -Resume -ProgressEvents -Json

Run an extraction without CountFrames to skip pre-count. Add WarnLarge for non-interactive warnings. Add -RecycleSource for a single input or batch to move each successfully processed source to the Recycle Bin. Check sourceRecycled and sourceRecycleError in JSON. A failed move does not discard successful output. Cancel command-line work with Ctrl+C; use Resume to continue verified output with the same options. With ProgressEvents, JSON stays on standard output. Standard error carries VTF frames 46 when frames are saved and VTF sheet 46 when work on the contact sheet begins. Batch events include the one-based item number, for example VTF 2 frames 46.

The first real video track is extracted in display order without converting it to a constant frame rate. Cover art is ignored. Filenames show order, not timestamps. An incomplete run never gets the finished `_frames` name.

## Build and test

Use Windows PowerShell 5.1 or newer. Run `.\Build-Launcher.ps1` to build the icon-bearing launcher and icon in `dist\`. Keep the EXE, both scripts, and RecycleSource.cs together. Run `.\Test.ps1` to test extraction, batch results, and large-job warnings with generated videos. It does not use your videos.

See [Windows packaging](packaging/README.md) for package builds, and [developer notes](DEVELOPER-NOTES.md) for release checks and known limits.

[Changelog](CHANGELOG.md) · [MIT license](LICENSE)

</details>
