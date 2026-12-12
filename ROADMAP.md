# VideoToFrames roadmap

## Available now

Version 1.3.0 has a small Windows window with exact frame counts, progress, and a choice to skip counting. It can save frames at intervals, add timestamps to the contact sheet, and resume a verified partial job. Windows Setup and PortableApps do not include FFmpeg.

## Next checks

- Compare an app-owned FFmpeg bundle with the current local-tool setup. Keep video and GIF coverage, frame order, and resume results intact. Review size and licensing before choosing a bundle; do not download tools silently.
- Test interrupted batches and full disks with mixed inputs, including variable frame rates and looping GIFs. A resumed job should match a fresh run.
- Check that estimates explain long jobs and large sheets without claiming an exact time or file size.

See [the guide](README.md) and [release checks](DEVELOPER-NOTES.md).
