using System;
using System.Collections;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Text;
using System.Web.Script.Serialization;

internal enum MediaOperation { Count, Plan, Extract }

internal static class MediaWorker
{
    internal static ProcessStartInfo StartInfo(string directory, string video, MediaOperation operation, string cancellation, int sampleSeconds = 0, bool timestamps = false, bool recycle = false)
    {
        string script = Path.Combine(directory, "VideoToFrames.ps1");
        if (!File.Exists(script))
            throw new FileNotFoundException("VideoToFrames files are missing. Keep the files together or install the app again.");
        var start = new ProcessStartInfo {
            FileName = Path.Combine(Environment.SystemDirectory, "WindowsPowerShell", "v1.0", "powershell.exe"),
            WorkingDirectory = directory,
            Arguments = "-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File " + Quote(script)
                + " -Video " + Quote(video) + " -Json -ProgressEvents"
                + (operation == MediaOperation.Count ? " -Preflight -CountFrames" : operation == MediaOperation.Plan ? " -Preflight" : " -Resume"),
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            StandardOutputEncoding = Encoding.UTF8,
            StandardErrorEncoding = Encoding.UTF8
        };
        if (sampleSeconds > 0)
            start.Arguments += " -SampleSeconds " + sampleSeconds.ToString(CultureInfo.InvariantCulture);
        if (timestamps) start.Arguments += " -TimestampSheet";
        if (recycle && operation == MediaOperation.Extract) start.Arguments += " -RecycleSource";
        start.EnvironmentVariables["VTF_GUI_CANCEL"] = cancellation;
        return start;
    }

    internal static Dictionary<string, object> Run(string directory, string video, MediaOperation operation,
        string cancellation, IProgress<string> progress, int sampleSeconds = 0, bool timestamps = false, bool recycle = false)
    {
        using (var process = new Process()) {
            process.StartInfo = StartInfo(directory, video, operation, cancellation, sampleSeconds, timestamps, recycle);
            var otherError = new StringBuilder();
            process.ErrorDataReceived += delegate(object sender, DataReceivedEventArgs args) {
                if (String.IsNullOrWhiteSpace(args.Data))
                    return;
                if (args.Data.StartsWith("VTF ", StringComparison.Ordinal)) {
                    if (progress != null) progress.Report(args.Data);
                } else if (otherError.Length < 1200) {
                    otherError.AppendLine(args.Data);
                }
            };
            process.Start();
            var output = process.StandardOutput.ReadToEndAsync();
            process.BeginErrorReadLine();
            process.WaitForExit();
            Dictionary<string, object> result = null;
            try {
                result = new JavaScriptSerializer().Deserialize<Dictionary<string, object>>(output.GetAwaiter().GetResult());
            } catch (ArgumentException) { }
            catch (InvalidOperationException) { }
            if (result == null)
                throw new IOException(otherError.Length == 0 ? "VideoToFrames did not return a result." : otherError.ToString().Trim());
            if (process.ExitCode != 0 || !Object.Equals(Value(result, "ok"), true)) {
                string reason = Value(result, "error") as string;
                string partial = Value(result, "partialFolder") as string;
                if (!String.IsNullOrEmpty(partial))
                    reason += "\r\n\r\nBrowse to the same video again to continue the saved frames.";
                throw new IOException(String.IsNullOrEmpty(reason) ? "VideoToFrames could not finish." : reason);
            }
            return result;
        }
    }

    internal static object Value(Dictionary<string, object> value, string key)
    {
        object item;
        return value != null && value.TryGetValue(key, out item) ? item : null;
    }

    internal static long PositiveCount(Dictionary<string, object> value, string key)
    {
        long result;
        return Int64.TryParse(Convert.ToString(Value(value, key), CultureInfo.InvariantCulture),
            NumberStyles.None, CultureInfo.InvariantCulture, out result) && result > 0 ? result : 0;
    }

    internal static string Warnings(Dictionary<string, object> result)
    {
        var messages = new List<string>();
        var warnings = Value(result, "warnings") as IList;
        if (warnings != null)
            foreach (object entry in warnings) {
                var warning = entry as Dictionary<string, object>;
                string code = Value(warning, "code") as string;
                string detail = Value(warning, "message") as string;
                if (code == "long_extraction")
                    messages.Add("This video may take a few minutes or longer to process and use more disk space.");
                else if (code == "large_contact_sheet" && !String.IsNullOrEmpty(detail))
                    messages.Add(detail);
            }
        return String.Join("\r\n\r\n", messages.ToArray());
    }

    internal static string Quote(string value)
    {
        var quoted = new StringBuilder("\"");
        int slashes = 0;
        foreach (char c in value) {
            if (c == '\\') { slashes++; continue; }
            if (c == '"') quoted.Append('\\', slashes * 2 + 1);
            else quoted.Append('\\', slashes);
            quoted.Append(c);
            slashes = 0;
        }
        return quoted.Append('\\', slashes * 2).Append('"').ToString();
    }
}
