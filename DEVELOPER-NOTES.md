# Developer notes

## Windows GUI and timestamped sheets (PR #7)

- The GUI uses Windows PowerShell with no console window. Exact pre-count runs FFmpeg with the same stream selection and frame sampling as extraction, but writes no images. Skipping the count leaves the total unknown until saving ends. Frame progress counts completed images and goes to standard error so JSON on standard output stays intact.
- Collect selected-frame times during the extraction pass. Put the timestamp filter before the resume filter so retained images and newly saved images get the correct labels. Bind sampling and labels to the resume manifest. In the local comparison, all PNG and contact-sheet hashes matched the two-pass version.
- Recycle only when requested and only after saving or verifying a completed job. Recheck the source hash. Use the Windows recycle-only API; never fall back to deletion. A synthetic video was verified by hash in the Recycle Bin after its frames and contact sheet were saved. A failed job and a changed source were both left in place.
- All 85 local Windows checks passed. The [Windows package run](https://github.com/SeanShaffer88/VideoToFrames/actions/runs/48965324264) passed tests, built Setup and PortableApps packages, and ran the packaged root-launcher test. The earlier CI attempt copied a Chocolatey shim, which broke when moved away from its installation. Use the real FFmpeg and ffprobe pair in tests that copy the tools. This merge did not publish a release or test a new installer on a physical Windows PC.

## Resume checkpoints

- Keep FFmpeg's atomic image writes enabled. Each process writes to its own `attempt-*` folder. A process that survives a closed window must not write into the new process's folder.
- The hidden manifest binds the source path digest, source bytes, format, FFmpeg executable, and extraction rules. Bump the recipe number when extraction rules change. A checkpoint journal saves a 64-character SHA-256 and one LF per frame. Flush the record before moving its image into `ready`. An incomplete record or a record without its image must not advance the verified frame count.
- Re-decode from the start and select by frame number, not time. [FFmpeg's filter reset](https://ffmpeg.org/ffmpeg.html#Advanced-Video-options) can restart its frame count after a stream change, so disable reset during resume. Check VFR and looping GIF output against a fresh extraction.
- Only an explicit `-Resume` command can return a completed result. It must check every frame and the contact sheet. Leave a changed result untouched; start a new folder instead. Hold the checkpoint lock while using a partial result.

## 1.1.0: Contact sheets, batch jobs, and warnings

- The launcher opens `VideoToFrames.cmd`. The CMD file opens `VideoToFrames.ps1` in Windows PowerShell 5.1. Keep these three files together in the release ZIP. FFmpeg and FFprobe are not in the ZIP.
- Windows PowerShell's `-File` switch cannot pass an array as a script parameter. Use a JSON file with `-BatchList` instead. Keep the input order and the single-video JSON fields. If a batch item fails, report the failure and continue with the next item.
- In Windows PowerShell 5.1, an empty return can appear as `{}` in JSON. Return an explicit `$null` for unknown numbers. Do not report missing probe data as zero.
- The warning and the saved sheet use the same size calculation. FFprobe reads video details without decoding each frame. Those details do not give the run time or the PNG size.
- Do not create staging folders before the picker warning. When two inputs have the same base name, keep their results in separate folders. Do not replace earlier results.

Run `Test.ps1` with FFmpeg and FFprobe. On Windows 11, select the long-job and large-sheet fixtures in one picker. Check for one warning. Cancel and make sure there are no output folders or changes to the inputs.

## 1.2.0 package verification

- Code merge: 66d293095c3fc0eb3eb937e23d7de60e62d14655. Tested source: dfb3e825e9d2ec391716e61b2272d9e6b4c7e1ee. Trees matched before these notes were added. All 44 local Windows checks passed. A separate process-stop test reused 128 verified frames and matched all 600 output frame hashes. A true power cut was not simulated.
- The [Windows package build](https://github.com/SeanShaffer88/VideoToFrames/actions/runs/48723570176) passed. Hosted FFmpeg was unavailable; that runner tested launcher routing and a JSON error only. Local and Windows 11 guest checks exercised actual extraction.
- The real Windows 11 x64 guest installed and uninstalled Setup, extracted 16 frames, and reused the verified result. The official PortableApps wizard upgraded a locally built 1.1.0 fixture in place, kept its Data marker and user-provided FFmpeg, and opened the new video/GIF picker from the installer. The moved portable folder extracted all eight GIF frames from a path with spaces. Both sources kept their original hashes.
- Compare the embedded icon frames in the app, Setup, final .paf.exe, and installed root launcher. Icon metadata alone does not prove the file icon. The package build compared all four sizes; an independent Windows shell check compared the default large and small icons. An unrelated icon failed the check.
- Setup SHA-256: 632DDDF4D4CDB4BE3BA130CFADFDB27CFEF20A9AFC6FAFD5008C266BFCAAFDDD. PAF SHA-256: 662B56E94F72DA5B49A06344CE7ADD3871B463CAD98ACA1D881E32341CAAA31A. FFmpeg is supplied separately.

### Release build with CrimsonInstall 0.16.0

- The selected Setup is pinned by SHA-256. The earlier proof above used 0.15.0 and is not evidence for Setup bytes in this release.
- PowerShell 5.1 can return an empty exit code for a short-lived installer tool started with `Start-Process` and redirected output. Start the tool directly with a retained process handle and drain both streams before reading the exit code.
- Render PortableApps preview PNGs from the original art. Legacy GDI+ can fail when converting a PNG-backed ICO entry to a bitmap. The EXE icon retains all four original sizes. Verify the final PortableApps installer and its root launcher against that source icon.
- The rebuilt Setup passed a per-user install, all 11 installer verification checks, extraction and resume of eight test frames, and removal without deleting the source or its images. The extracted PortableApps launcher used FFmpeg from its own `Data` folder and left the test video unchanged. The extraction suite passed all 47 checks.

## 1.3.0 Windows package qualification

- GitHub run 48971515851 built both final packages from 2a2902d218a69ca5d6c92465a5905cb15ccfdfe4. The merge at 51a88ba71decda8906c6db6f94bc5065bc5be9c3 has the same tree. The Windows extraction and GUI checks and portable root launcher passed.
- The release pins CrimsonInstall 0.16.1. A disposable Windows runner installed the published 1.2.0 and upgraded it in place. The replacement passed 13 installer checks and made two timestamped samples. Uninstall left the source, result, and unrelated files at both tested depths intact.
- The original installer swept the custom install folder during uninstall. Do not use that stub for this version. Reuse the real, paired FFmpeg path across CI steps instead of rediscovering a Chocolatey shim or multiple command matches.
- PortableApps uses the same app icon on its installer and launcher. The CI check ran the actual packaged root launcher with the local FFmpeg pair in Data. Inspection confirmed the installer keeps Data on upgrade. The 1.3.0 PortableApps wizard was not re-qualified on a physical Windows PC.
- Setup SHA-256: 241f683badbf3136430ba57adad0676d75ca585a7d6c7d41bdabac9d1100a9ee.
- PortableApps SHA-256: c7b943372ba3163e22e708029c181399171235ffbadfb3563cf5a11998e5180b.
