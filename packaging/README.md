# Build the Windows packages

VideoToFrames keeps its name for both video and animated GIF input. This build makes a normal Windows x64 Setup EXE, a real PortableApps.com installer, and SHA-256 checksums. Neither package includes FFmpeg or downloads it on the user's computer.

## Build and check

Run this on Windows x64 with Windows PowerShell 5.1, its .NET Framework compiler, Python 3, and 7-Zip available. Use an empty output path:

    .\packaging\Build-Packages.ps1 -Version 1.1.0 -OutputDirectory .\dist\package-proof -FetchBuildTools

Use the current changelog version, not necessarily the example above. The optional flag allows the build to fetch SHA-256-pinned compiler files and the shared DevTools packaging scripts. To build offline, pass a directory containing the five exact files listed in build-tools.json using -ToolCache and omit -FetchBuildTools. If a pin fails, the build stops.

The normal Setup is built using the pinned CrimsonInstall runtime. The portable installer uses the official pinned PortableApps.com Installer and shared DevTools preflight. Both contain the same launcher and scripts as the normal app. The original application icon is checked byte-for-byte at all four sizes in the app executable, normal Setup, final PAF installer, and the extracted package's root launcher. Verification reads executable resources without opening the installer. The compiler license and PortableApps.com installer source and license travel with their respective packages. For the fonts used by Setup, run the Setup EXE with `--third-party-notices` to read their licenses.

For a real headless check of the extracted PAF entry:

    .\packaging\Test-PackagedLaunch.ps1 -PortableRoot '.\dist\package-proof\work\verified package with spaces' -FFmpegDirectory C:\FFmpeg\bin

Omit -FFmpegDirectory for the JSON and error-code check only. The test uses a copy of the extracted package and synthetic media. Actual install, uninstall, relocation to another drive, and Data-preserving upgrades require separate isolated Windows verification.

## Run from PortableApps

Open VideoToFramesPortable.exe at the top level of the installed folder. FFmpeg 6 or later is required. Use an existing FFmpeg installation, or place your self-contained FFmpeg build with both ffmpeg.exe and ffprobe.exe in Data\FFmpeg\bin. The launcher adds this path for its own process only. A package upgrade does not replace that Data directory. Do not add personal data or FFmpeg binaries to App: a PortableApps upgrade replaces it.

The normal Windows PowerShell script is the supported command-line interface, including -BatchList. For a portable automation caller that captures native process stdout/stderr, the root launcher can forward a single -Video or -BatchList along with -Json to that same script. Use JSON batch lists instead of PowerShell arrays at the native executable boundary.

The Windows packages GitHub workflow builds proof artifacts. It does not create a tag or publish a release.
