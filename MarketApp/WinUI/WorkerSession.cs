using System.Diagnostics;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace DeployRMarket;

public sealed class WorkerUnavailableException(string message) : IOException(message);

public sealed class WorkerSession(string workerPath, string dataRoot) : IDisposable
{
    private Process? process;
    private readonly StringBuilder diagnostics = new();
    private readonly object outputLock = new();
    private bool running;

    public async Task<WorkerResult> RunAsync(string action, object request, string passcode, bool resetConnection,
        IProgress<string> progress, CancellationToken cancellationToken)
    {
        if (running) throw new InvalidOperationException("Another market operation is already running.");
        running = true;
        try
        {
            var run = Path.Combine(dataRoot, "Runs", $"{DateTime.Now:yyyyMMdd-HHmmss}-{Guid.NewGuid():N}");
            Directory.CreateDirectory(run);
            await File.WriteAllTextAsync(Path.Combine(run, "request.json"),
                JsonSerializer.Serialize(request, MarketJson.Options), cancellationToken);
            Start();
            lock (outputLock) diagnostics.Clear();
            var command = JsonSerializer.Serialize(new { action, workDirectory = run, passcode, resetConnection });
            await process!.StandardInput.WriteLineAsync(command.AsMemory(), cancellationToken);
            await process.StandardInput.FlushAsync(cancellationToken);
            var completionPath = Path.Combine(run, "completion.json");
            var activityPath = Path.Combine(run, "activity.log");
            while (!File.Exists(completionPath))
            {
                cancellationToken.ThrowIfCancellationRequested();
                if (process.HasExited)
                    throw new WorkerUnavailableException($"The PowerShell worker exited. {RecentOutput()}");
                await ReportActivityAsync(activityPath, progress, cancellationToken);
                await Task.Delay(200, cancellationToken);
            }
            await ReportActivityAsync(activityPath, progress, cancellationToken);
            var completion = JsonSerializer.Deserialize<WorkerCompletion>(
                await File.ReadAllTextAsync(completionPath, cancellationToken), MarketJson.Options)
                ?? throw new InvalidDataException("The worker returned an empty completion.");
            JsonObject? result = null;
            if (completion.Success)
            {
                result = JsonNode.Parse(await File.ReadAllTextAsync(Path.Combine(run, "result.json"), cancellationToken)) as JsonObject
                    ?? throw new InvalidDataException("The worker returned an invalid result.");
            }
            return new WorkerResult(run, completion, result);
        }
        finally { running = false; }
    }

    private void Start()
    {
        if (process is { HasExited: false }) return;
        process?.Dispose();
        if (!File.Exists(workerPath)) throw new FileNotFoundException("The portable app's Worker folder is missing. Copy the complete release folder.", workerPath);
        var info = new ProcessStartInfo("pwsh.exe")
        {
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardInput = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            StandardInputEncoding = new UTF8Encoding(false)
        };
        foreach (var argument in new[] { "-NoLogo", "-NoProfile", "-NonInteractive", "-File", workerPath, "-Action", "Session", "-WorkDirectory", dataRoot })
            info.ArgumentList.Add(argument);
        process = new Process { StartInfo = info };
        process.OutputDataReceived += CaptureOutput;
        process.ErrorDataReceived += CaptureOutput;
        try
        {
            if (!process.Start()) throw new WorkerUnavailableException("Could not start the PowerShell worker.");
        }
        catch (System.ComponentModel.Win32Exception exception)
        {
            process.Dispose();
            process = null;
            throw new WorkerUnavailableException($"PowerShell 7 (pwsh.exe) could not start. Install PowerShell 7 and check PATH. {exception.Message}");
        }
        process.BeginOutputReadLine();
        process.BeginErrorReadLine();
    }

    private void CaptureOutput(object sender, DataReceivedEventArgs args)
    {
        if (args.Data is null) return;
        lock (outputLock)
        {
            diagnostics.AppendLine(args.Data);
            if (diagnostics.Length > 32768) diagnostics.Remove(0, diagnostics.Length - 32768);
        }
    }

    private string RecentOutput()
    {
        lock (outputLock) return diagnostics.ToString();
    }

    private async Task ReportActivityAsync(string path, IProgress<string> progress, CancellationToken cancellationToken)
    {
        var text = "";
        if (File.Exists(path))
        {
            await using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            using var reader = new StreamReader(stream);
            text = await reader.ReadToEndAsync(cancellationToken);
        }
        progress.Report(text + Environment.NewLine + RecentOutput());
    }

    public void Stop()
    {
        if (process is null) return;
        if (!process.HasExited)
        {
            // End only this worker; do not terminate its sign-in browser or other PowerShell sessions.
            process.Kill();
            if (!process.WaitForExit(5000)) throw new IOException("The market worker did not exit after cancellation.");
        }
        process.Dispose();
        process = null;
    }

    public void Dispose() => Stop();
}
