using System;
using System.Diagnostics;
using System.IO;
using System.Windows.Forms;

internal static class Launcher
{
    [STAThread]
    private static void Main()
    {
        try
        {
            string directory = AppDomain.CurrentDomain.BaseDirectory;
            string command = Path.Combine(directory, "VideoToFrames.cmd");
            string script = Path.Combine(directory, "VideoToFrames.ps1");
            if (!File.Exists(command) || !File.Exists(script))
                throw new FileNotFoundException("VideoToFrames files are missing. Keep the app files together, or install the app again.");
            var start = new ProcessStartInfo(command) { WorkingDirectory = directory, UseShellExecute = true };
            using (Process.Start(start)) { }
        }
        catch (Exception error)
        {
            MessageBox.Show(error.Message, "VideoToFrames", MessageBoxButtons.OK, MessageBoxIcon.Error);
        }
    }
}
