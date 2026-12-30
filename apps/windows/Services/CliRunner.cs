using System.Text.Json;
using Scena.Windows.Models;

namespace Scena.Windows.Services;

/// <summary>
/// Headless CLI command runner providing <c>--json</c> parity for Scena Windows:
/// <c>--version</c>, <c>--doctor</c>, <c>plugin list|enable|disable</c>,
/// <c>channel list|enable|disable|import|remove</c>.
/// Pure WinUI-free so every command is directly exercisable in xUnit tests.
/// </summary>
public static class CliRunner
{
    private static readonly JsonSerializerOptions JsonOutOptions = new()
    {
        WriteIndented = true,
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
    };

    private static readonly (string Id, string Name)[] BuiltInPlugins =
    [
        ("com.scenaplayer.plugin.library", "Local Media"),
        ("com.scenaplayer.plugin.podcasts", "Podcasts"),
        ("com.scenaplayer.plugin.tubewall", "Video Wall"),
    ];

    public static bool IsHeadlessCliInvocation(IReadOnlyList<string> args)
    {
        if (args.Count == 0) return false;
        string first = args[0].Trim().ToLowerInvariant();
        return first is "--version" or "-v" or "--doctor" or "plugin" or "channel";
    }

    public static int Execute(
        IReadOnlyList<string> args,
        TextWriter stdout,
        TextWriter stderr,
        string? supportDirOverride = null)
    {
        bool asJson = args.Any(a => string.Equals(a, "--json", StringComparison.OrdinalIgnoreCase));
        var filtered = new List<string>();
        string? supportDir = supportDirOverride;
        for (int i = 0; i < args.Count; i++)
        {
            string a = args[i];
            if (string.Equals(a, "--json", StringComparison.OrdinalIgnoreCase)) continue;
            if (string.Equals(a, "--support-dir", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Count)
            {
                supportDir = args[++i];
                continue;
            }
            if (a.StartsWith("--support-dir=", StringComparison.OrdinalIgnoreCase))
            {
                supportDir = a["--support-dir=".Length..];
                continue;
            }
            filtered.Add(a);
        }

        if (filtered.Count == 0)
        {
            WriteError(stderr, stdout, asJson, "No CLI command supplied.");
            return 2;
        }

        string cmd = filtered[0].ToLowerInvariant();
        if (cmd is "--version" or "-v")
        {
            var payload = new
            {
                app = "Scena",
                platform = "windows",
                version = typeof(CliRunner).Assembly.GetName().Version?.ToString() ?? "0.1.0",
            };
            WriteOutput(stdout, asJson, payload, $"{payload.app} ({payload.platform}) {payload.version}");
            return 0;
        }

        var prefs = new AppPreferencesStore(supportDir);
        prefs.Load();
        using var kernel = new CoreKernelService();
        var channelsState = new ChannelsStateService(kernel, prefs);
        if (kernel.IsAvailable) channelsState.Load();
        var catalog = new ChannelCatalogService(kernel);
        catalog.LoadCatalog(customChannels: channelsState.State.CustomChannels);

        switch (cmd)
        {
            case "--doctor":
            {
                bool mpvOk = MpvNative.TryProbeAvailability(out ulong mpvApi, out string? mpvErr);
                bool forceSw = D3D11GpuRenderer.IsForceSoftwareRenderRequested();
                var d3dProbe = MpvNative.ProbeD3D11RenderAvailability();
                var backendDecision = D3D11GpuRenderer.ResolveBackendDecision(
                    forceSw,
                    d3dProbe.Available,
                    activeMpvRenderer: MpvNative.MpvRenderRendererGpuNext,
                    d3d11Error: d3dProbe.Error);
                string? ytdlp = ExternalStdioPluginService.LocateBinary("yt-dlp");
                var imdb = kernel.IsAvailable ? new RatingsService(kernel, prefs).GetIMDbStatus() : new IMDbStatusResult();
                var payload = new
                {
                    ok = kernel.IsAvailable,
                    kernelAvailable = kernel.IsAvailable,
                    kernelAbi = kernel.AbiVersion,
                    kernelPath = kernel.ResolvedLibraryPath,
                    kernelError = kernel.UnavailableReason,
                    mpvAvailable = mpvOk,
                    mpvApiVersion = mpvApi,
                    mpvPath = MpvNative.ResolvedLibraryPath,
                    mpvError = mpvErr,
                    d3d11RenderApiAvailable = d3dProbe.Available,
                    d3d11FeatureLevel = D3D11GpuRenderer.FormatFeatureLevel(d3dProbe.FeatureLevel),
                    d3d11Adapter = d3dProbe.AdapterName,
                    renderBackend = backendDecision.BackendId,
                    renderFallbackReason = backendDecision.FallbackReason,
                    ytDlpPath = ytdlp,
                    channelsStatePath = channelsState.StatePath,
                    channelsCount = catalog.Channels.Count,
                    imdbInstalled = imdb.Exists && imdb.RowCount > 0,
                    imdbRowCount = imdb.RowCount,
                    supportDir = prefs.SupportDirectory,
                };
                WriteOutput(stdout, asJson, payload,
                    $"kernel={payload.kernelAvailable} abi={payload.kernelAbi} mpv={payload.mpvAvailable} render={payload.renderBackend} channels={payload.channelsCount} imdb={payload.imdbRowCount}");
                return kernel.IsAvailable ? 0 : 1;
            }

            case "plugin":
                return HandlePluginCommand(filtered, prefs, stdout, stderr, asJson);

            case "channel":
                return HandleChannelCommand(filtered, kernel, channelsState, catalog, stdout, stderr, asJson);

            default:
                WriteError(stderr, stdout, asJson, $"Unknown CLI command: {cmd}");
                return 2;
        }
    }

    private static int HandlePluginCommand(List<string> args, AppPreferencesStore prefs, TextWriter stdout, TextWriter stderr, bool asJson)
    {
        string action = args.Count > 1 ? args[1].ToLowerInvariant() : "list";
        if (action == "list")
        {
            var list = BuiltInPlugins.Select(p => new
            {
                id = p.Id,
                name = p.Name,
                enabled = !prefs.Current.DisabledBuiltInPlugins.Contains(p.Id, StringComparer.OrdinalIgnoreCase),
            }).ToList();
            WriteOutput(stdout, asJson, new { plugins = list },
                string.Join(Environment.NewLine, list.Select(p => $"{p.id}\t{(p.enabled ? "enabled" : "disabled")}\t{p.name}")));
            return 0;
        }
        if (action is "enable" or "disable")
        {
            if (args.Count < 3)
            {
                WriteError(stderr, stdout, asJson, $"Usage: plugin {action} <pluginId>");
                return 2;
            }
            string id = args[2].Trim();
            bool enable = action == "enable";
            bool ok = prefs.Update(p =>
            {
                p.DisabledBuiltInPlugins.RemoveAll(x => string.Equals(x, id, StringComparison.OrdinalIgnoreCase));
                if (!enable) p.DisabledBuiltInPlugins.Add(id);
            });
            if (!ok)
            {
                WriteError(stderr, stdout, asJson, $"Failed to persist plugin state for '{id}'.");
                return 1;
            }
            WriteOutput(stdout, asJson, new { ok = true, id, enabled = enable }, $"{id}: {(enable ? "enabled" : "disabled")}");
            return 0;
        }
        WriteError(stderr, stdout, asJson, $"Unknown plugin action: {action}");
        return 2;
    }

    private static int HandleChannelCommand(
        List<string> args,
        CoreKernelService kernel,
        ChannelsStateService state,
        ChannelCatalogService catalog,
        TextWriter stdout,
        TextWriter stderr,
        bool asJson)
    {
        if (!kernel.IsAvailable)
        {
            WriteError(stderr, stdout, asJson, kernel.UnavailableReason ?? "Native Rust core unavailable.");
            return 1;
        }
        string action = args.Count > 1 ? args[1].ToLowerInvariant() : "list";
        switch (action)
        {
            case "list":
            {
                var items = state.OrderChannels(catalog.Channels).Select(c => new
                {
                    id = c.PluginId,
                    slug = c.Slug,
                    name = c.Name,
                    section = c.Section.ToString().ToLowerInvariant(),
                    enabled = state.IsChannelEnabled(c.PluginId),
                    secret = state.IsChannelSecret(c.PluginId),
                    pinned = state.IsChannelPinned(c.PluginId),
                    custom = c.IsCustom,
                }).ToList();
                WriteOutput(stdout, asJson, new { masterEnabled = state.MasterEnabled, channels = items },
                    string.Join(Environment.NewLine, items.Select(c => $"{c.id}\t{(c.enabled ? "enabled" : "disabled")}\t{c.name}")));
                return 0;
            }
            case "enable":
            case "disable":
            {
                if (args.Count < 3)
                {
                    WriteError(stderr, stdout, asJson, $"Usage: channel {action} <channelId>");
                    return 2;
                }
                string id = args[2].Trim();
                bool enable = action == "enable";
                if (!state.SetChannelEnabled(id, enable))
                {
                    WriteError(stderr, stdout, asJson, state.StatusMessage ?? $"Failed to update '{id}'.");
                    return 1;
                }
                WriteOutput(stdout, asJson, new { ok = true, id, enabled = enable }, $"{id}: {(enable ? "enabled" : "disabled")}");
                return 0;
            }
            case "import":
            {
                if (args.Count < 3 || !File.Exists(args[2]))
                {
                    WriteError(stderr, stdout, asJson, "Usage: channel import <manifest.json>");
                    return 2;
                }
                string raw = File.ReadAllText(args[2]);
                var desc = state.ImportCustomChannelJson(
                    raw,
                    catalog.Channels.Select(c => c.PluginId).ToList(),
                    catalog.Channels.Select(c => c.DataStoreUuid).ToList(),
                    out string? err);
                if (desc is null)
                {
                    WriteError(stderr, stdout, asJson, err ?? "Failed to import custom channel.");
                    return 1;
                }
                WriteOutput(stdout, asJson, new { ok = true, id = desc.Id, name = desc.Name }, $"Imported {desc.Name} ({desc.Id})");
                return 0;
            }
            case "remove":
            {
                if (args.Count < 3)
                {
                    WriteError(stderr, stdout, asJson, "Usage: channel remove <channelId>");
                    return 2;
                }
                string id = args[2].Trim();
                if (!state.RemoveCustomChannel(id))
                {
                    WriteError(stderr, stdout, asJson, state.StatusMessage ?? $"Failed to remove '{id}'.");
                    return 1;
                }
                WriteOutput(stdout, asJson, new { ok = true, id, removed = true }, $"Removed {id}");
                return 0;
            }
            default:
                WriteError(stderr, stdout, asJson, $"Unknown channel action: {action}");
                return 2;
        }
    }

    private static void WriteOutput(TextWriter stdout, bool asJson, object payload, string textLine) =>
        stdout.WriteLine(asJson ? JsonSerializer.Serialize(payload, JsonOutOptions) : textLine);

    private static void WriteError(TextWriter stderr, TextWriter stdout, bool asJson, string message)
    {
        if (asJson)
            stdout.WriteLine(JsonSerializer.Serialize(new { ok = false, error = message }, JsonOutOptions));
        else
            stderr.WriteLine(message);
    }
}
