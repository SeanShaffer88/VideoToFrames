using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;

internal static class Launcher
{
    [DllImport("user32.dll")]
    private static extern bool SetProcessDPIAware();

    [STAThread]
    private static void Main()
    {
        SetProcessDPIAware();
        Application.EnableVisualStyles();
        Application.SetCompatibleTextRenderingDefault(false);
        Application.Run(new FramesWindow(AppDomain.CurrentDomain.BaseDirectory));
    }
}

// Follow the Windows contrast theme without changing its palette or the user's settings.
internal sealed class SystemContrastLink : LinkLabel
{
    internal SystemContrastLink() { ApplyContrast(SystemInformation.HighContrast); }

    protected override void OnSystemColorsChanged(EventArgs e)
    {
        base.OnSystemColorsChanged(e);
        ApplyContrast(SystemInformation.HighContrast);
    }

    internal void ApplyContrast(bool highContrast)
    {
        LinkColor = highContrast ? SystemColors.ControlText : Color.Empty;
        ActiveLinkColor = highContrast ? SystemColors.ControlText : Color.Empty;
        VisitedLinkColor = highContrast ? SystemColors.ControlText : Color.Empty;
        DisabledLinkColor = highContrast ? SystemColors.GrayText : Color.Empty;
        LinkBehavior = highContrast ? LinkBehavior.AlwaysUnderline : LinkBehavior.SystemDefault;
    }
}

internal sealed class FramesWindow : Form
{
    private const string Title = "VideoToFrames";
    private readonly string directory;
    private readonly Button browse = new Button { Text = "&Browse\u2026", AutoSize = true, TabIndex = 0 };
    private readonly LinkLabel options = new SystemContrastLink { Text = "&Options", AutoSize = true, Margin = new Padding(12, 10, 3, 3), TabIndex = 1 };
    private readonly Button cancelCount = new Button { Text = "&Stop Counting", AutoSize = true, Visible = false, TabIndex = 2 };
    private readonly Button openFolder = new Button { Text = "&Open Output Folder", AutoSize = true, Visible = false, TabIndex = 3 };
    private readonly Label source = new Label { AutoEllipsis = true, Dock = DockStyle.Fill, TextAlign = ContentAlignment.MiddleLeft };
    private readonly Label counter = new Label { AutoSize = true, AccessibleName = "Frames processed" };
    private readonly Label status = new Label { Dock = DockStyle.Fill, AutoEllipsis = true };
    private readonly ProgressBar meter = new ProgressBar { Minimum = 0, Maximum = 100, Dock = DockStyle.Fill, AccessibleName = "Frame extraction progress" };
    private readonly Func<string, string, MessageBoxButtons, MessageBoxIcon, DialogResult> confirm;
    private readonly Func<bool> offerSkip;
    private EventWaitHandle cancel;
    private bool closePending, counting, countStopped;
    private string output;
    private long total, processed;
    private int sampleSeconds;
    private bool timestamps, recycleSource;

    internal FramesWindow(string appDirectory,
        Func<string, string, MessageBoxButtons, MessageBoxIcon, DialogResult> confirm = null, Func<bool> offerSkip = null)
    {
        directory = appDirectory;
        this.confirm = confirm ?? ((message, title, buttons, icon) =>
            MessageBox.Show(this, message, title, buttons, icon, buttons == MessageBoxButtons.OK
                ? MessageBoxDefaultButton.Button1 : MessageBoxDefaultButton.Button2));
        this.offerSkip = offerSkip;
        Text = Title;
        AutoScaleDimensions = new SizeF(96, 96);
        AutoScaleMode = AutoScaleMode.Dpi;
        StartPosition = FormStartPosition.CenterScreen;
        Font = SystemFonts.MessageBoxFont;
        ClientSize = new Size(442, 207);
        MinimumSize = new Size(374, 244);
        MaximizeBox = false;
        using (var appIcon = Icon.ExtractAssociatedIcon(Application.ExecutablePath)) {
            if (appIcon != null) Icon = (Icon)appIcon.Clone();
        }

        var layout = new TableLayoutPanel { Dock = DockStyle.Fill, Padding = new Padding(16), ColumnCount = 1, RowCount = 6 };
        layout.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        layout.RowStyles.Add(new RowStyle(SizeType.AutoSize));
        layout.RowStyles.Add(new RowStyle(SizeType.Absolute, 29));
        layout.RowStyles.Add(new RowStyle(SizeType.AutoSize));
        layout.RowStyles.Add(new RowStyle(SizeType.Absolute, 24));
        layout.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
        layout.RowStyles.Add(new RowStyle(SizeType.AutoSize));
        browse.Padding = new Padding(8, 3, 8, 3);
        openFolder.Padding = new Padding(8, 3, 8, 3);
        cancelCount.Padding = new Padding(8, 3, 8, 3);
        source.Text = "No file selected.";
        source.AccessibleName = "Selected file";
        counter.Text = "0 Frames Processed";
        status.Text = "Choose one video or GIF.";
        status.Margin = new Padding(3, 5, 3, 0);
        status.AccessibleName = "Current step";
        var actions = new FlowLayoutPanel { AutoSize = true, Margin = Padding.Empty, Dock = DockStyle.Fill, WrapContents = false };
        actions.Controls.Add(browse);
        actions.Controls.Add(options);
        actions.Controls.Add(cancelCount);
        layout.Controls.Add(actions, 0, 0);
        layout.Controls.Add(source, 0, 1);
        layout.Controls.Add(counter, 0, 2);
        layout.Controls.Add(meter, 0, 3);
        layout.Controls.Add(status, 0, 4);
        layout.Controls.Add(openFolder, 0, 5);
        Controls.Add(layout);
        AcceptButton = browse;
        ActiveControl = browse;
        browse.Click += async delegate { await PickFile(); };
        options.LinkClicked += delegate { ShowOptions(); };
        cancelCount.Click += delegate { CancelCount(); };
        openFolder.Click += delegate { OpenResult(); };
        FormClosing += ClosingWindow;
    }

    protected override bool ShowWithoutActivation { get { return !ShowInTaskbar; } }

    private async Task PickFile()
    {
        if (cancel != null) return;
        using (var picker = new OpenFileDialog {
            Title = "Choose a video or GIF",
            Filter = "Videos and GIFs|*.mp4;*.mov;*.mkv;*.avi;*.webm;*.m4v;*.wmv;*.mpg;*.mpeg;*.m2ts;*.mts;*.ts;*.gif|All files|*.*",
            Multiselect = false, CheckFileExists = true, RestoreDirectory = true
        }) {
            if (picker.ShowDialog(this) != DialogResult.OK) return;
            await ProcessFile(picker.FileName);
        }
    }

    internal async Task ProcessFile(string file)
    {
        if (cancel != null) return;
        AcceptButton = null;
        string signal = @"Local\VideoToFrames-" + Guid.NewGuid().ToString("N");
        bool recycle = recycleSource;
        recycleSource = false;
        string recycleNotice = recycle ? "\r\n\r\nAfter success, move the source file to the Recycle Bin." : "";
        cancel = new EventWaitHandle(false, EventResetMode.ManualReset, signal);
        output = null;
        openFolder.Visible = false;
        browse.Enabled = false;
        options.Enabled = false;
        countStopped = false;
        SetCounting(true);
        cancelCount.Select();
        source.Text = Path.GetFileName(file);
        total = processed = 0;
        UpdateCounter(0);
        status.Text = "Counting frames\u2026";
        SetMarquee(true);
        try {
            if (file.StartsWith(@"\\", StringComparison.Ordinal))
                throw new IOException("Copy the video to a local drive first.");
            // Keep the exact counted source unchanged through confirmation and extraction.
            using (File.Open(file, FileMode.Open, FileAccess.Read, recycle ? FileShare.Read | FileShare.Delete : FileShare.Read)) {
                var watch = Stopwatch.StartNew();
                Dictionary<string, object> plan = null;
                try {
                    plan = await Task.Run(() => MediaWorker.Run(directory, file, MediaOperation.Count, signal, null, sampleSeconds, timestamps));
                } catch (IOException) {
                    if (!countStopped && !closePending) throw;
                }
                watch.Stop();
                SetMarquee(false);
                SetCounting(false);
                if (closePending) return;

                if (countStopped) {
                    status.Text = "Frame count stopped.";
                    if (!(offerSkip == null ? AskToSkipCount(recycleNotice) : offerSkip())) {
                        status.Text = "Job canceled. Nothing was saved.";
                        return;
                    }
                    // The first worker has exited. Re-arm the event only for the next step.
                    cancel.Reset();
                    countStopped = false;
                    status.Text = "Checking for large jobs\u2026";
                    SetMarquee(true);
                    plan = await Task.Run(() => MediaWorker.Run(directory, file, MediaOperation.Plan, signal, null, sampleSeconds, timestamps));
                    SetMarquee(false);
                    if (closePending) return;
                } else {
                    var estimate = MediaWorker.Value(plan, "estimate") as Dictionary<string, object>;
                    total = MediaWorker.PositiveCount(estimate, "frames");
                    if (total == 0 || !Object.Equals(MediaWorker.Value(estimate, "frameCountExact"), true))
                        throw new IOException("The frame count did not complete. No images were saved.");
                    UpdateCounter(0);
                    status.Text = "Ready to extract.";
                    string count = total.ToString("N0", CultureInfo.CurrentCulture);
                    if (confirm(
                        "Extract " + count + (total == 1 ? " frame" : " frames") +
                        (timestamps ? " and make a contact sheet with timestamps?" : " and make a contact sheet?") +
                        "\r\n\r\nThe output folder will be next to the video." + recycleNotice,
                        Title, MessageBoxButtons.OKCancel, MessageBoxIcon.Question) != DialogResult.OK) {
                        status.Text = "Nothing was saved.";
                        return;
                    }
                }
                string warnings = MediaWorker.Warnings(plan);
                if (watch.Elapsed.TotalSeconds >= 60 && warnings.IndexOf("few minutes", StringComparison.Ordinal) < 0)
                    warnings = "This video took a while to count. Extracting it may take a few minutes or longer.\r\n\r\n" + warnings;
                if (!String.IsNullOrWhiteSpace(warnings) && confirm(
                    warnings.Trim() + "\r\n\r\nChoose No to stop. Use Options to save fewer frames.\r\n\r\nContinue?",
                    "Check This Job", MessageBoxButtons.YesNo, MessageBoxIcon.Warning) != DialogResult.Yes) {
                    status.Text = "Nothing was saved.";
                    return;
                }
                status.Text = "Extracting frames\u2026";
                var progress = new Progress<string>(ReadProgress);
                var result = await Task.Run(() => MediaWorker.Run(directory, file, MediaOperation.Extract, signal, progress, sampleSeconds, timestamps, recycle));
                if (closePending) return;
                long saved = MediaWorker.PositiveCount(result, "frames");
                output = MediaWorker.Value(result, "folder") as string;
                if (saved <= 0 || !Directory.Exists(output))
                    throw new IOException("The saved output folder could not be found.");
                bool totalChanged = total > 0 && saved != total;
                total = saved;
                UpdateCounter(saved);
                status.Text = totalChanged ? "Finished. Updated the total to match the saved frames." : "Frames and contact sheet are ready.";
                if (recycle) {
                    status.Text = Object.Equals(MediaWorker.Value(result, "sourceRecycled"), true)
                        ? "Frames saved. Source moved to the Recycle Bin."
                        : "Frames saved. The source is still in its original folder.";
                }
                openFolder.Visible = true;
            }
        } catch (Exception error) {
            if (!closePending && !countStopped) {
                status.Text = "Could not finish. Check the message for details.";
                confirm(error.Message, Title, MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        } finally {
            SetMarquee(false);
            SetCounting(false);
            cancel.Dispose();
            cancel = null;
            browse.Enabled = true;
            options.Enabled = true;
            if (closePending) {
                BeginInvoke((Action)Close);
            } else if (output != null && Directory.Exists(output) && total > 0 && processed == total) {
                AcceptButton = openFolder;
                openFolder.Select();
            } else {
                AcceptButton = browse;
                browse.Select();
            }
        }
    }

    internal void ReadProgress(string line)
    {
        if (closePending || cancel == null) return;
        string[] parts = line.Split(' ');
        long value;
        if (parts.Length != 3 || parts[0] != "VTF" ||
            !Int64.TryParse(parts[2], NumberStyles.None, CultureInfo.InvariantCulture, out value) ||
            (parts[1] != "frames" && parts[1] != "sheet")) return;
        if (value >= processed) UpdateCounter(value);
        if (parts[1] == "sheet") status.Text = "Making the contact sheet\u2026";
    }

    private void UpdateCounter(long frames)
    {
        processed = frames;
        string value = frames.ToString("N0", CultureInfo.CurrentCulture);
        if (total > 0 && frames <= total) value += "/" + total.ToString("N0", CultureInfo.CurrentCulture);
        counter.Text = value + " Frames Processed";
        meter.Value = total > 0 ? (int)Math.Min(100, 100.0 * frames / total) : 0;
    }

    private void ShowOptions()
    {
        using (var dialog = new Form {
            Text = "Options", StartPosition = FormStartPosition.CenterParent,
            FormBorderStyle = FormBorderStyle.FixedDialog, ClientSize = new Size(410, 217),
            AutoScaleDimensions = new SizeF(96, 96), AutoScaleMode = AutoScaleMode.Dpi,
            MinimizeBox = false, MaximizeBox = false, ShowInTaskbar = false
        }) {
            var panel = new TableLayoutPanel { ColumnCount = 1, RowCount = 6, Dock = DockStyle.Fill, Padding = new Padding(14) };
            panel.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            for (int row = 0; row < 5; row++) panel.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            panel.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            var every = new RadioButton { Text = "Every &Frame", Checked = sampleSeconds == 0, AutoSize = true };
            var selected = new RadioButton { Text = "&One frame every", Checked = sampleSeconds != 0, AutoSize = true };
            var seconds = new NumericUpDown {
                Minimum = 1, Maximum = 3600, Value = sampleSeconds > 0 ? sampleSeconds : 10,
                Width = 64, Enabled = selected.Checked, AccessibleName = "Seconds between saved frames"
            };
            var unit = new Label { Text = "seconds", AutoSize = true, Margin = new Padding(3, 5, 3, 3) };
            var optionsGroup = new TableLayoutPanel { ColumnCount = 3, RowCount = 2, AutoSize = true, Dock = DockStyle.Fill };
            optionsGroup.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
            optionsGroup.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
            optionsGroup.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            optionsGroup.Controls.Add(every, 0, 0);
            optionsGroup.Controls.Add(selected, 0, 1);
            optionsGroup.Controls.Add(seconds, 1, 1);
            optionsGroup.Controls.Add(unit, 2, 1);
            selected.CheckedChanged += delegate { seconds.Enabled = selected.Checked; };
            var stamp = new CheckBox { Text = "Show &timestamps on the contact sheet", Checked = timestamps, AutoSize = true };
            var buttons = new FlowLayoutPanel { Dock = DockStyle.Bottom, AutoSize = true, WrapContents = false, FlowDirection = FlowDirection.RightToLeft };
            var no = new Button { Text = "Cancel", AutoSize = true, DialogResult = DialogResult.Cancel };
            var yes = new Button { Text = "OK", AutoSize = true, DialogResult = DialogResult.OK };
            buttons.Controls.Add(no);
            buttons.Controls.Add(yes);
            panel.Controls.Add(new Label { Text = "Frames to Save", AutoSize = true }, 0, 0);
            panel.Controls.Add(optionsGroup, 0, 1);
            panel.Controls.Add(stamp, 0, 2);
            panel.Controls.Add(new Label { Text = "Timestamps do not change the saved frame images.", AutoSize = true }, 0, 3);
            var recycle = new CheckBox { Text = "Move source to the &Recycle Bin after this job", Checked = recycleSource, AutoSize = true };
            panel.Controls.Add(recycle, 0, 4);
            panel.Controls.Add(buttons, 0, 5);
            dialog.Controls.Add(panel);
            dialog.AcceptButton = yes;
            dialog.CancelButton = no;
            if (dialog.ShowDialog(this) != DialogResult.OK) return;
            sampleSeconds = selected.Checked ? (int)seconds.Value : 0;
            timestamps = stamp.Checked;
            recycleSource = recycle.Checked;
            status.Text = sampleSeconds > 0 ? "One frame every " + sampleSeconds + " seconds." : "Choose one video or GIF.";
        }
    }

    private bool AskToSkipCount(string notice)
    {
        using (var choice = new Form {
            Text = "Stop Counting", StartPosition = FormStartPosition.CenterParent,
            FormBorderStyle = FormBorderStyle.FixedDialog, ClientSize = new Size(442, String.IsNullOrEmpty(notice) ? 122 : 160),
            AutoScaleDimensions = new SizeF(96, 96), AutoScaleMode = AutoScaleMode.Dpi,
            MinimizeBox = false, MaximizeBox = false, ShowInTaskbar = false
        }) {
            var layout = new TableLayoutPanel { ColumnCount = 1, RowCount = 2, Dock = DockStyle.Fill, Padding = new Padding(15) };
            layout.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            layout.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            layout.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            var message = new Label {
                Text = "Extract frames now without a total, or cancel the job without saving anything?" + notice,
                Dock = DockStyle.Fill
            };
            var buttons = new FlowLayoutPanel { Dock = DockStyle.Fill, AutoSize = true, WrapContents = false, FlowDirection = FlowDirection.RightToLeft };
            var no = new Button { Text = "&Cancel Job", AutoSize = true, DialogResult = DialogResult.Cancel };
            var yes = new Button { Text = "&Skip Count and Extract", AutoSize = true, DialogResult = DialogResult.Yes };
            buttons.Controls.Add(no);
            buttons.Controls.Add(yes);
            layout.Controls.Add(message, 0, 0);
            layout.Controls.Add(buttons, 0, 1);
            choice.Controls.Add(layout);
            choice.AcceptButton = no;
            choice.CancelButton = no;
            choice.ActiveControl = no;
            return choice.ShowDialog(this) == DialogResult.Yes;
        }
    }

    private void SetCounting(bool active)
    {
        counting = active;
        cancelCount.Visible = active;
        cancelCount.Enabled = active;
        CancelButton = active ? cancelCount : null;
    }

    internal void CancelCount()
    {
        if (!counting || cancel == null || countStopped) return;
        countStopped = true;
        cancelCount.Enabled = false;
        status.Text = "Stopping the count\u2026";
        cancel.Set();
    }

    private void SetMarquee(bool active)
    {
        meter.Style = active ? ProgressBarStyle.Marquee : ProgressBarStyle.Continuous;
        meter.MarqueeAnimationSpeed = active ? 25 : 0;
    }

    private void ClosingWindow(object sender, FormClosingEventArgs args)
    {
        if (cancel == null) return;
        args.Cancel = true;
        if (closePending) return;
        if (MessageBox.Show(this, "Stop the current job and close VideoToFrames?",
            Title, MessageBoxButtons.YesNo, MessageBoxIcon.Question,
            MessageBoxDefaultButton.Button2) == DialogResult.Yes) {
            closePending = true;
            status.Text = "Stopping\u2026";
            cancel.Set();
        }
    }

    private void OpenResult()
    {
        try {
            if (!Directory.Exists(output)) throw new DirectoryNotFoundException("The output folder is no longer available. Select Browse to choose the video again.");
            using (Process.Start(new ProcessStartInfo(output) { UseShellExecute = true, Verb = "open" })) { }
        } catch (Exception error) {
            MessageBox.Show(this, error.Message, Title, MessageBoxButtons.OK, MessageBoxIcon.Warning);
        }
    }
}
