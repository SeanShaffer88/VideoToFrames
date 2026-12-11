using System;
using System.Diagnostics;
using System.IO;
using System.Text;
using System.Threading.Tasks;
using System.Windows.Forms;

internal static class PortableLauncher
{
    [STAThread]
    private static int Main(string[] arguments)
    {
        try
        {
            string root = AppDomain.CurrentDomain.BaseDirectory;
            string app = Path.Combine(root, "App", "VideoToFrames");
            string executable = Path.Combine(app, "VideoToFrames.exe");
            string command = Path.Combine(app, "VideoToFrames.cmd");
            string script = Path.Combine(app, "VideoToFrames.ps1");
            if (!File.Exists(executable) || !File.Exists(command) || !File.Exists(script))
                throw new FileNotFoundException("VideoToFrames files are missing. Keep the entire portable folder together or install it again.");
            var start = new ProcessStartInfo { UseShellExecute = false, WorkingDirectory = app };
            if (arguments.Length == 0)
            {
                start.FileName = executable;
            }
            else
            {
                // Avoid cmd.exe so paths and arguments are never parsed as shell commands.
                start.FileName = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System),
                    "WindowsPowerShell", "v1.0", "powershell.exe");
                var line = new StringBuilder("-NoLogo -NoProfile -STA -ExecutionPolicy Bypass -File ");
                line.Append(Quote(script));
                foreach (string argument in arguments) line.Append(' ').Append(Quote(argument));
                start.Arguments = line.ToString();
                start.CreateNoWindow = true;
                start.RedirectStandardOutput = true;
                start.RedirectStandardError = true;
                // Script-relative data lookup does not depend on caller location,
                // but CLI file arguments that are relative must keep caller semantics.
                start.WorkingDirectory = Environment.CurrentDirectory;
            }
            string tools = Path.Combine(root, "Data", "FFmpeg", "bin");
            if (File.Exists(Path.Combine(tools, "ffmpeg.exe")) && File.Exists(Path.Combine(tools, "ffprobe.exe")))
                start.EnvironmentVariables["PATH"] = tools + Path.PathSeparator + (start.EnvironmentVariables["PATH"] ?? "");
            using (Process child = Process.Start(start))
            {
                if (start.RedirectStandardOutput)
                {
                    // GUI subsystem apps must explicitly forward the child streams
                    // when called by an automation host using redirected handles.
                    using (Stream output = Console.OpenStandardOutput())
                    using (Stream error = Console.OpenStandardError())
                    {
                        Task copyOutput = child.StandardOutput.BaseStream.CopyToAsync(output);
                        Task copyError = child.StandardError.BaseStream.CopyToAsync(error);
                        Task.WaitAll(copyOutput, copyError);
                    }
                }
                child.WaitForExit();
                return child.ExitCode;
            }
        }
        catch (Exception error)
        {
            if (arguments.Length == 0)
                MessageBox.Show(error.Message, "VideoToFrames", MessageBoxButtons.OK, MessageBoxIcon.Error);
            else
                Console.Error.WriteLine(error.Message);
            return 1;
        }
    }

    private static string Quote(string value)
    {
        var quoted = new StringBuilder("\"");
        int slashes = 0;
        foreach (char c in value)
        {
            if (c == '\\') { slashes++; continue; }
            if (c == '"') quoted.Append('\\', slashes * 2 + 1);
            else quoted.Append('\\', slashes);
            quoted.Append(c);
            slashes = 0;
        }
        return quoted.Append('\\', slashes * 2).Append('"').ToString();
    }
}
