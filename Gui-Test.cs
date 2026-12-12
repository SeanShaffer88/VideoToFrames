using System;
using System.Collections.Concurrent;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;

internal static class GuiTest
{
    [STAThread]
    private static int Main(string[] args)
    {
        try {
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            Verify(args[0], args[1], args[2], args[3], args[4]);
            return 0;
        } catch (Exception error) {
            Console.Error.WriteLine(error);
            return 1;
        }
    }

    private static void Verify(string app, string vfr, string gif, string longClip, string evidence)
    {
        var start = MediaWorker.StartInfo(app, vfr, MediaOperation.Count, "");
        Check(start.CreateNoWindow && !start.UseShellExecute && start.RedirectStandardOutput &&
              start.RedirectStandardError && !start.FileName.EndsWith("cmd.exe"), "GUI starts a hidden worker directly");
        string signal = @"Local\VideoToFrames-" + Guid.NewGuid().ToString("N");
        using (var stop = new EventWaitHandle(false, EventResetMode.ManualReset, signal)) {
            var count = MediaWorker.Run(app, vfr, MediaOperation.Count, signal, null);
            var info = MediaWorker.Value(count, "estimate") as System.Collections.Generic.Dictionary<string, object>;
            Check(MediaWorker.PositiveCount(info, "frames") == 6 &&
                  Object.Equals(MediaWorker.Value(info, "frameCountExact"), true), "VFR total is six decoded frames");
            Check(!Directory.Exists(Stem(vfr)), "counting did not write images");
            var progress = new ProgressCollector();
            var result = MediaWorker.Run(app, vfr, MediaOperation.Extract, signal, progress);
            Check(MediaWorker.PositiveCount(result, "frames") == 6, "completed count agrees with VFR preflight");
            Check(progress.Events.Contains("VTF frames 6") && progress.Events.Contains("VTF sheet 6"), "live events include saved frames and contact sheet");
            Check(Directory.GetFiles(Stem(vfr), "frame_*.png").Length == 6 &&
                  File.Exists(Path.Combine(Stem(vfr), "contact-sheet.png")), "worker writes exact outputs for a Unicode path");
            Check(Stem(vfr) == (string)MediaWorker.Value(result, "folder"), "GUI receives the correct Unicode output folder");
            var gifPlan = MediaWorker.Run(app, gif, MediaOperation.Count, signal, null);
            var gifInfo = MediaWorker.Value(gifPlan, "estimate") as System.Collections.Generic.Dictionary<string, object>;
            Check(MediaWorker.PositiveCount(gifInfo, "frames") == 6, "looping GIF counts one pass");
            Check(!Directory.Exists(Stem(gif)), "GIF count did not create a folder");
            var gifResult = MediaWorker.Run(app, gif, MediaOperation.Extract, signal, null);
            Check(MediaWorker.PositiveCount(gifResult, "frames") == 6, "looping GIF count agrees with extraction");
            string untouched = Convert.ToBase64String(File.ReadAllBytes(longClip));
            stop.Set();
            Reject(() => MediaWorker.Run(app, longClip, MediaOperation.Count, signal, null), "Processing stopped", "count cancellation returns without extracting");
            Reject(() => MediaWorker.Run(app, longClip, MediaOperation.Extract, signal, null, recycle: true), "Processing stopped", "extraction cancellation returns without extracting");
            Check(File.Exists(longClip) && Convert.ToBase64String(File.ReadAllBytes(longClip)) == untouched,
                "canceling extraction with recycling selected keeps the original bytes");
            Check(!Directory.Exists(Stem(longClip)), "cancel left no finished output");

            stop.Reset();
            var samplePlan = MediaWorker.Run(app, longClip, MediaOperation.Count, signal, null, 120, true);
            var sampleInfo = MediaWorker.Value(samplePlan, "estimate") as System.Collections.Generic.Dictionary<string, object>;
            Check(MediaWorker.PositiveCount(sampleInfo, "frames") == 3, "exact pre-count selects only the interval frames");
            Check(!Directory.Exists(Stem(longClip)), "sample pre-count created no output");
        }

        using (var link = new SystemContrastLink()) {
            link.ApplyContrast(true);
            Check(link.LinkColor == SystemColors.ControlText && link.VisitedLinkColor == SystemColors.ControlText &&
                link.ActiveLinkColor == SystemColors.ControlText && link.LinkBehavior == LinkBehavior.AlwaysUnderline,
                "the contrast palette uses Windows text and underlines Options");
            link.ApplyContrast(false);
            Check(link.LinkBehavior == LinkBehavior.SystemDefault, "normal mode restores native link styling");
        }

        int prompts = 0;
        using (var window = new FramesWindow(app, (body, title, buttons, icon) => {
            prompts++;
            if (prompts == 1) {
                Check(buttons == MessageBoxButtons.OKCancel && body.Contains("Extract 6 frames"), "first dialog uses the exact total");
                return DialogResult.OK;
            }
            Check(prompts == 2 && buttons == MessageBoxButtons.YesNo && body.Contains("few minutes"),
                "long job gets a separate confirmation");
            Check(body.Contains("Choose No to stop") && body.Contains("Use Options"), "large-job warning explains how to save fewer frames");
            return DialogResult.No;
        })) {
            var handle = window.Handle;
            Check(((Button)window.AcceptButton).Text.StartsWith("&Browse") &&
                window.ActiveControl == window.AcceptButton, "the initial Enter action and focus are Browse");
            // Pump the WinForms context without opening a desktop window.
            Task work = window.ProcessFile(longClip);
            var timeout = Stopwatch.StartNew();
            while (!work.IsCompleted && timeout.ElapsedMilliseconds < 30000) {
                Application.DoEvents();
                Thread.Sleep(15);
            }
            if (!work.IsCompleted) throw new TimeoutException("GUI confirmation test timed out.");
            work.GetAwaiter().GetResult();
            Check(prompts == 2 && !Directory.Exists(Stem(longClip)), "declining the second warning writes no output");
            var layout = window.Controls.OfType<TableLayoutPanel>().Single();
            var labels = layout.Controls.OfType<Label>().Select(x => x.Text).ToArray();
            Check(labels.Contains("0/6 Frames Processed"), "counter uses the confirmed exact denominator");
            Check(labels.Contains("Nothing was saved."), "window explains a declined job");
            Check(((Button)window.AcceptButton).Text.StartsWith("&Browse"), "declining a job restores Browse as the Enter action");
            Check(window.ClientSize.Width <= 500 && layout.Controls.OfType<FlowLayoutPanel>().Single().Controls.OfType<Button>().Count(x => x.Text.Contains("Browse")) == 1,
                "window stays compact and has one Browse button");

        }

        using (var window = new FramesWindow(app, (body, title, buttons, icon) => {
            throw new InvalidOperationException("A canceled count must not display an extraction confirmation.");
        }, () => false)) {
            var handle = window.Handle;
            Task work = window.ProcessFile(longClip);
            var layout = window.Controls.OfType<TableLayoutPanel>().Single();
            Check(window.CancelButton != null && ((Button)window.CancelButton).Text == "&Stop Counting",
                "Stop Counting and Escape are available during the count");
            Check(window.AcceptButton == null, "a busy window does not assign Enter to a destructive action");
            window.CancelCount();
            var timeout = Stopwatch.StartNew();
            while (!work.IsCompleted && timeout.ElapsedMilliseconds < 30000) {
                Application.DoEvents();
                Thread.Sleep(15);
            }
            if (!work.IsCompleted) throw new TimeoutException("GUI cancellation test timed out.");
            work.GetAwaiter().GetResult();
            Check(window.CancelButton == null && layout.Controls.OfType<Label>().Any(x => x.Text == "Job canceled. Nothing was saved."),
                "Cancel restores Browse without starting extraction");
            Check(!Directory.Exists(Stem(longClip)), "Cancel during the count creates no output folder");
        }

        int warnings = 0;
        TableLayoutPanel controlsInSkip = null;
        using (var window = new FramesWindow(app, (body, title, buttons, icon) => {
            warnings++;
            Check(buttons == MessageBoxButtons.YesNo && body.Contains("few minutes"),
                "skip keeps the slow-file warning but does not ask for extraction twice");
            var layout = controlsInSkip;
            Check(layout.Controls.OfType<Label>().Any(x => x.Text == "0 Frames Processed"),
                "skip does not substitute an estimated denominator");
            return DialogResult.Yes;
        }, () => true)) {
            var handle = window.Handle;
            controlsInSkip = window.Controls.OfType<TableLayoutPanel>().Single();
            if (evidence != "none") {
                // Layout and paint without displaying or activating a desktop window.
                window.ShowInTaskbar = false;
                window.Opacity = 0;
                window.Show();
            }
            Task work = window.ProcessFile(longClip);
            window.CancelCount();
            var timeout = Stopwatch.StartNew();
            while (!work.IsCompleted && timeout.ElapsedMilliseconds < 30000) {
                Application.DoEvents();
                Thread.Sleep(15);
            }
            if (!work.IsCompleted) throw new TimeoutException("GUI skip test timed out.");
            work.GetAwaiter().GetResult();
            Check(warnings == 1 && Directory.GetFiles(Stem(longClip), "frame_*.png").Length == 6 &&
                File.Exists(Path.Combine(Stem(longClip), "contact-sheet.png")), "skip extracts all frames and a contact sheet");
            Check(((Button)window.AcceptButton).Text == "&Open Output Folder", "Enter opens the finished output folder");
            Check(controlsInSkip.Controls.OfType<Label>().Any(x => x.Text == "6/6 Frames Processed"),
                "skip shows the actual total when extraction finishes");
            if (evidence != "none") {
                using (var bitmap = new Bitmap(window.Width, window.Height)) {
                    window.DrawToBitmap(bitmap, new Rectangle(0, 0, bitmap.Width, bitmap.Height));
                    bitmap.Save(evidence);
                }
            }
        }

        string optionsSignal = @"Local\VideoToFrames-" + Guid.NewGuid().ToString("N");
        using (var stop = new EventWaitHandle(false, EventResetMode.ManualReset, optionsSignal)) {
            var sampled = MediaWorker.Run(app, longClip, MediaOperation.Extract, optionsSignal, null, 120, true);
            string sampledFolder = (string)MediaWorker.Value(sampled, "folder");
            Check(MediaWorker.PositiveCount(sampled, "frames") == 3 && sampledFolder == Stem(longClip) + "-2",
                "sampling keeps the every-frame job separate");
            var actual = Directory.GetFiles(sampledFolder, "frame_*.png").OrderBy(x => x).ToArray();
            Check(actual.Length == 3, "sampling writes exactly three numbered frames");
            using (var sheet = new Bitmap((string)MediaWorker.Value(sampled, "contactSheet"))) {
                Check(sheet.Width == 210 && sheet.Height == 102, "the contact sheet has a timestamp strip per row");
                int white = 0;
                for (int y = 33; y < 47; y++)
                    for (int x = 0; x < 104; x++) {
                        Color c = sheet.GetPixel(x, y);
                        if (c.R > 200 && c.G > 200 && c.B > 200) white++;
                    }
                Check(white > 20, "timestamps are drawn below the thumbnails");
            }
            var resumed = MediaWorker.Run(app, longClip, MediaOperation.Extract, optionsSignal, null, 120, true);
            Check((string)MediaWorker.Value(resumed, "folder") == sampledFolder, "matching sample and timestamp settings reuse verified results");
        }
    }


    private static string Stem(string video)
    {
        return Path.Combine(Path.GetDirectoryName(video), Path.GetFileNameWithoutExtension(video) + "_frames");
    }

    private static void Check(bool value, string detail)
    {
        if (!value) throw new InvalidOperationException(detail);
        Console.WriteLine("PASS: " + detail);
    }

    private static void Reject(Action call, string expected, string detail)
    {
        try { call(); } catch (IOException ex) {
            Check(ex.Message.Contains(expected), detail);
            return;
        }
        Check(false, detail);
    }

    private sealed class ProgressCollector : IProgress<string>
    {
        internal readonly ConcurrentQueue<string> Events = new ConcurrentQueue<string>();
        public void Report(string value) { Events.Enqueue(value); }
    }
}
