using System.Diagnostics;
using System.Text.Json;

namespace Scena.Windows.Services;

public sealed record YtDlpProbeResult(bool Available, string? BinaryPath, string? Version, string? Error);

/// <summary>
/// Safe external stdio JSON-RPC / subprocess plugin runner (supports <c>yt-dlp</c>).
/// Strictly passes arguments via <see cref="ProcessStartInfo.ArgumentList"/> (zero shell interpolation),
/// validates HTTPS-only URLs, enforces timeouts, and fails closed when <c>yt-dlp</c> is absent.
/// </summary>
public static class ExternalStdioPluginService
{
    public static string? LocateBinary(string baseName = "yt-dlp")
    {
        string pathEnv = Environment.GetEnvironmentVariable("PATH") ?? string.Empty;
        string[] names = OperatingSystem.IsWindows()
            ? [$"{baseName}.exe", $"{baseName}.cmd", baseName]
            : [baseName];
        foreach (string dir in pathEnv.Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries))
        {
            foreach (string name in names)
            {
                try
                {
                    string candidate = Path.Combine(dir.Trim(), name);
                    if (File.Exists(candidate))
                    {
                        return candidate;
                    }
                }
                catch { }
            }
        }
        return null;
    }

    internal static async Task<(int ExitCode, string Stdout, string Stderr, bool TimedOut, string? StartError)> RunProcessCaptureAsync(
        string fileName,
        IReadOnlyList<string> arguments,
        TimeSpan timeout,
        CancellationToken ct = default)
    {
        using var cts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        cts.CancelAfter(timeout);
        var psi = new ProcessStartInfo
        {
            FileName = fileName,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            UseShellExecute = false,
            CreateNoWindow = true,
        };
        foreach (string arg in arguments)
        {
            psi.ArgumentList.Add(arg);
        }
        using var proc = Process.Start(psi);
        if (proc is null)
        {
            return (-1, string.Empty, string.Empty, false, $"Failed to spawn {Path.GetFileName(fileName)} process.");
        }
        try
        {
            Task<string> stdoutTask = proc.StandardOutput.ReadToEndAsync(cts.Token);
            Task<string> stderrTask = proc.StandardError.ReadToEndAsync(cts.Token);
            await Task.WhenAll(stdoutTask, stderrTask);
            await proc.WaitForExitAsync(cts.Token);
            return (proc.ExitCode, stdoutTask.Result, stderrTask.Result, false, null);
        }
        catch (OperationCanceledException)
        {
            try { if (!proc.HasExited) proc.Kill(entireProcessTree: true); } catch { }
            return (-1, string.Empty, string.Empty, true, null);
        }
    }

    public static async Task<YtDlpProbeResult> ProbeYtDlpAsync(CancellationToken ct = default)
    {
        string? bin = LocateBinary("yt-dlp");
        if (bin is null)
        {
            return new YtDlpProbeResult(false, null, null, "yt-dlp binary not found on PATH.");
        }

        try
        {
            var result = await RunProcessCaptureAsync(bin, ["--version"], TimeSpan.FromSeconds(5), ct);
            if (result.StartError is not null)
            {
                return new YtDlpProbeResult(false, bin, null, result.StartError);
            }
            if (result.TimedOut)
            {
                return new YtDlpProbeResult(false, bin, null, "yt-dlp --version timed out.");
            }
            return result.ExitCode == 0
                ? new YtDlpProbeResult(true, bin, result.Stdout.Trim(), null)
                : new YtDlpProbeResult(false, bin, null, string.IsNullOrWhiteSpace(result.Stderr)
                    ? $"yt-dlp exited with code {result.ExitCode}."
                    : result.Stderr.Trim());
        }
        catch (Exception ex)
        {
            return new YtDlpProbeResult(false, bin, null, ex.Message);
        }
    }

    /// <summary>
    /// Resolves metadata JSON for an HTTPS media page via <c>yt-dlp --dump-single-json --no-warnings</c>.
    /// </summary>
    public static async Task<(bool Ok, JsonDocument? Metadata, string? Error)> FetchMetadataJsonAsync(
        string pageUrl,
        TimeSpan? timeout = null,
        CancellationToken ct = default)
    {
        if (!Uri.TryCreate(pageUrl?.Trim(), UriKind.Absolute, out var uri)
            || !string.Equals(uri.Scheme, Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase))
        {
            return (false, null, "yt-dlp extraction requires an https:// URL.");
        }

        string? bin = LocateBinary("yt-dlp");
        if (bin is null)
        {
            return (false, null, "yt-dlp is not installed on PATH.");
        }

        try
        {
            var result = await RunProcessCaptureAsync(
                bin,
                ["--dump-single-json", "--no-warnings", "--no-playlist", "--", uri.AbsoluteUri],
                timeout ?? TimeSpan.FromSeconds(25),
                ct);
            if (result.StartError is not null)
            {
                return (false, null, result.StartError);
            }
            if (result.TimedOut)
            {
                return (false, null, "yt-dlp metadata extraction timed out.");
            }
            if (result.ExitCode != 0 || string.IsNullOrWhiteSpace(result.Stdout))
            {
                return (false, null, string.IsNullOrWhiteSpace(result.Stderr)
                    ? $"yt-dlp failed (exit {result.ExitCode})."
                    : result.Stderr.Trim());
            }
            return (true, JsonDocument.Parse(result.Stdout), null);
        }
        catch (Exception ex)
        {
            return (false, null, ex.Message);
        }
    }
}
