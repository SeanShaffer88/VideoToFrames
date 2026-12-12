# Changelog

## 1.3.0

- Use Browse to select a video. See the frame count before you start.
- Stop the count to start without a total or cancel the job.
- Follow the frame counter without a command window. Open the output folder when the job ends.
- Use Tab and Enter to operate the window. The app follows the Windows contrast theme.
- Save one frame at set intervals. Add timestamps to the contact sheet if you need them.
- Send the source to the Recycle Bin after a successful job. This option is off by default.

## 1.2.0

- Continue an interrupted extraction without saving the same frames again. The app checks earlier frames before it uses them.
- Select animated GIFs in the file picker. The app saves one pass through the animation.
- Choose Windows Setup or a PortableApps installer. The installer and the portable launcher show the app icon.
- Keep your own copy of FFmpeg next to the app. Setup and PortableApps do not include it.

## 1.1.0

- View all frames in one grid called `contact-sheet.png`. The app also saves each frame as a separate image.
- Select more than one video at a time. If one video fails, the other videos still run.
- Get an optional warning if extraction can take a long time or make a large contact sheet. Cancel to save nothing.

## 1.0.0

- Save every video frame as a numbered PNG or JPG beside the original video.
- Run again without overwriting earlier frames. The original video stays untouched.
- Open the Windows launcher with its own icon, or run from the command line with JSON output.
