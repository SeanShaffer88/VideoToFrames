# Developer notes

## 1.1.0: Contact sheets, batch jobs, and warnings

- The launcher opens `VideoToFrames.cmd`. The CMD file opens `VideoToFrames.ps1` in Windows PowerShell 5.1. Keep these three files together in the release ZIP. FFmpeg and FFprobe are not in the ZIP.
- Windows PowerShell's `-File` switch cannot pass an array as a script parameter. Use a JSON file with `-BatchList` instead. Keep the input order and the single-video JSON fields. If a batch item fails, report the failure and continue with the next item.
- In Windows PowerShell 5.1, an empty return can appear as `{}` in JSON. Return an explicit `$null` for unknown numbers. Do not report missing probe data as zero.
- The warning and the saved sheet use the same size calculation. FFprobe reads video details without decoding each frame. Those details do not give the run time or the PNG size.
- Do not create staging folders before the picker warning. When two inputs have the same base name, keep their results in separate folders. Do not replace earlier results.

Run `Test.ps1` with FFmpeg and FFprobe. On Windows 11, select the long-job and large-sheet fixtures in one picker. Check for one warning. Cancel and make sure there are no output folders or changes to the inputs.
