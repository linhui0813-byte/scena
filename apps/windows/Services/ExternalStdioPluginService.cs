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

    public static async Task<YtDlpProbeResult> ProbeYtDlpAsync(CancellationToken ct = default)
    {
        string? bin = LocateBinary("yt-dlp");
        if (bin is null)
        {
            return new YtDlpProbeResult(false, null, null, "yt-dlp binary not found on PATH.");
        }

        try
        {
            using var cts = CancellationTokenSource.CreateLinkedTokenSource(ct);
            cts.CancelAfter(TimeSpan.FromSeconds(5));
            var psi = new ProcessStartInfo
            {
                FileName = bin,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                UseShellExecute = false,
                CreateNoWindow = true,
            };
            psi.ArgumentList.Add("--version");
            using var proc = Process.Start(psi);
            if (proc is null)
            {
                return new YtDlpProbeResult(false, bin, null, "Failed to spawn yt-dlp process.");
            }
            try
            {
                string stdout = await proc.StandardOutput.ReadToEndAsync(cts.Token);
                await proc.WaitForExitAsync(cts.Token);
                return proc.ExitCode == 0
                    ? new YtDlpProbeResult(true, bin, stdout.Trim(), null)
                    : new YtDlpProbeResult(false, bin, null, $"yt-dlp exited with code {proc.ExitCode}.");
            }
            catch (OperationCanceledException)
            {
                try { if (!proc.HasExited) proc.Kill(entireProcessTree: true); } catch { }
                return new YtDlpProbeResult(false, bin, null, "yt-dlp --version timed out.");
            }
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
            using var cts = CancellationTokenSource.CreateLinkedTokenSource(ct);
            cts.CancelAfter(timeout ?? TimeSpan.FromSeconds(25));
            var psi = new ProcessStartInfo
            {
                FileName = bin,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                UseShellExecute = false,
                CreateNoWindow = true,
            };
            psi.ArgumentList.Add("--dump-single-json");
            psi.ArgumentList.Add("--no-warnings");
            psi.ArgumentList.Add("--no-playlist");
            psi.ArgumentList.Add("--");
            psi.ArgumentList.Add(uri.AbsoluteUri);

            using var proc = Process.Start(psi);
            if (proc is null)
            {
                return (false, null, "Failed to start yt-dlp.");
            }
            try
            {
                string stdout = await proc.StandardOutput.ReadToEndAsync(cts.Token);
                string stderr = await proc.StandardError.ReadToEndAsync(cts.Token);
                await proc.WaitForExitAsync(cts.Token);
                if (proc.ExitCode != 0 || string.IsNullOrWhiteSpace(stdout))
                {
                    return (false, null, string.IsNullOrWhiteSpace(stderr) ? $"yt-dlp failed (exit {proc.ExitCode})." : stderr.Trim());
                }
                return (true, JsonDocument.Parse(stdout), null);
            }
            catch (OperationCanceledException)
            {
                try { if (!proc.HasExited) proc.Kill(entireProcessTree: true); } catch { }
                return (false, null, "yt-dlp metadata extraction timed out.");
            }
        }
        catch (Exception ex)
        {
            return (false, null, ex.Message);
        }
    }
}
