# VideoToFrames roadmap

## Available now

Version 1.2.0 is available as Windows Setup and a PortableApps package. It extracts numbered frames from videos and GIFs, builds a contact sheet, and can resume a verified partial job. FFmpeg is supplied separately.

## In development

The Windows window adds exact frame counts, progress, a choice to skip counting, interval sampling, and timestamped contact sheets. Check the new window and packages on Windows before release.

## Next checks

- Compare an app-owned FFmpeg bundle with the current local-tool setup. Keep video and GIF coverage, frame order, and resume results intact. Review size and licensing before choosing a bundle; do not download tools silently.
- Test interrupted batches and full disks with mixed inputs, including variable frame rates and looping GIFs. A resumed job should match a fresh run.
- Check that estimates explain long jobs and large sheets without claiming an exact time or file size.

See [the guide](README.md) and [release checks](DEVELOPER-NOTES.md).
