using System.Text.Json.Nodes;
using Scena.Windows.Models;

namespace Scena.Windows.Services;

/// <summary>
/// Manages shared <c>channels-state.json</c> via Rust <c>core/</c> <c>channels_state.*</c> ops.
/// Mirrors macOS <c>WebChannelCatalogStore</c> semantics (master toggle, enabled/disabled, secret,
/// pinned, ordering, extra allowed hosts, custom channels, corrupt &amp; future-schema fail-closed guards).
/// </summary>
public sealed class ChannelsStateService
{
    private readonly CoreKernelService _kernel;
    private readonly AppPreferencesStore _prefs;
    private readonly string _mutexName;
    private readonly TimeSpan _mutexTimeout;

    public string StatePath { get; }
    public ChannelsStateDocument State { get; private set; } = new();
    public bool IsCorrupt { get; private set; }
    public bool IsUnsupportedFutureSchema { get; private set; }
    public string? StatusMessage { get; private set; }

    public bool MasterEnabled => State.MasterEnabled;

    public ChannelsStateService(
        CoreKernelService kernel,
        AppPreferencesStore prefs,
        TimeSpan? mutexTimeout = null)
    {
        _kernel = kernel;
        _prefs = prefs;
        StatePath = Path.Combine(prefs.SupportDirectory, "channels-state.json");
        _mutexTimeout = mutexTimeout ?? TimeSpan.FromSeconds(5);
        _mutexName = AppPreferencesStore.BuildScopedMutexName("Scena.ChannelsState", StatePath);
    }

    private bool WithMutex(Func<bool> action)
    {
        using var mutex = new Mutex(false, _mutexName);
        bool acquired = false;
        try
        {
            try
            {
                acquired = mutex.WaitOne(_mutexTimeout);
            }
            catch (AbandonedMutexException)
            {
                acquired = true;
            }
            if (!acquired)
            {
                StatusMessage = "Channels state is locked by another Scena window.";
                return false;
            }
            return action();
        }
        finally
        {
            if (acquired)
            {
                mutex.ReleaseMutex();
            }
        }
    }

    public bool Load(IReadOnlyList<string>? knownChannelIds = null)
    {
        if (!_kernel.IsAvailable)
        {
            StatusMessage = _kernel.UnavailableReason ?? "Native Rust core unavailable; channels-state.json not loaded.";
            return false;
        }

        return WithMutex(() => LoadLocked(knownChannelIds));
    }

    private bool LoadLocked(IReadOnlyList<string>? knownChannelIds = null)
    {
        string legacyPath = Path.Combine(_prefs.SupportDirectory, "plugins-state.json");
        var res = _kernel.LoadChannelsState(StatePath, legacyPath, knownChannelIds, autoMigrate: true);
        State = res.State;
        IsCorrupt = res.Corrupt;
        IsUnsupportedFutureSchema = res.UnsupportedFutureSchema;

        if (res.UnsupportedFutureSchema)
        {
            StatusMessage = res.Error ?? "channels-state.json schema is newer than this app supports; refusing writes.";
            return false;
        }
        if (res.Corrupt)
        {
            StatusMessage = res.BackupSucceeded == true && !string.IsNullOrWhiteSpace(res.BackupPath)
                ? $"Corrupt channels-state.json backed up to {res.BackupPath}. Writes paused."
                : $"channels-state.json could not be parsed: {res.Error}. Writes paused.";
            return false;
        }

        // First-run seamless import from legacy preferences.json fields if channels-state.json doesn't exist yet.
        if (!res.Exists && !res.MigratedNow)
        {
            var delta = new ChannelsStateDelta
            {
                DisableIds = _prefs.Current.DisabledPluginIds.ToList(),
                AddSecretIds = _prefs.Current.SecretPluginIds.ToList(),
                AddExtraAllowedHosts = _prefs.Current.ExtraAllowedHosts
                    .ToDictionary(kv => kv.Key, kv => kv.Value.ToList(), StringComparer.OrdinalIgnoreCase),
                MigratedFromPluginsState = true,
            };
            if (delta.DisableIds.Count > 0 || delta.AddSecretIds.Count > 0 || delta.AddExtraAllowedHosts.Count > 0)
            {
                try
                {
                    var merged = _kernel.MergeChannelsStateDelta(State, delta);
                    State = merged.State;
                    _kernel.SaveChannelsStateAtomic(StatePath, State);
                }
                catch
                {
                    // Keep in-memory state if migration write fails.
                }
            }
        }
        else if (res.MigratedNow)
        {
            try
            {
                _kernel.SaveChannelsStateAtomic(StatePath, State);
            }
            catch
            {
                // Non-fatal if migration write fails.
            }
        }

        StatusMessage = null;
        return true;
    }

    public bool ApplyDelta(ChannelsStateDelta delta)
    {
        if (!_kernel.IsAvailable)
        {
            StatusMessage = _kernel.UnavailableReason ?? "Native Rust core unavailable.";
            return false;
        }

        return WithMutex(() =>
        {
            if (IsCorrupt || IsUnsupportedFutureSchema)
            {
                return false;
            }
            LoadLocked();
            if (IsCorrupt || IsUnsupportedFutureSchema)
            {
                return false;
            }
            try
            {
                var merged = _kernel.MergeChannelsStateDelta(State, delta);
                if (!merged.Changed && File.Exists(StatePath))
                {
                    State = merged.State;
                    return true;
                }
                bool saved = _kernel.SaveChannelsStateAtomic(StatePath, merged.State);
                if (saved)
                {
                    State = merged.State;
                    StatusMessage = null;
                }
                return saved;
            }
            catch (Exception ex)
            {
                StatusMessage = ex.Message;
                return false;
            }
        });
    }

    public bool SetMasterEnabled(bool enabled) =>
        ApplyDelta(new ChannelsStateDelta { MasterEnabled = enabled });

    public bool IsChannelEnabled(string pluginId)
    {
        if (!_kernel.IsAvailable)
        {
            return _prefs.IsChannelEnabled(pluginId);
        }
        try
        {
            return _kernel.GetChannelEffectiveEnabled(State, pluginId, isSecretRevealed: true).Enabled;
        }
        catch
        {
            return !State.DisabledIds.Contains(pluginId, StringComparer.OrdinalIgnoreCase);
        }
    }

    public bool IsChannelVisible(string pluginId, bool isSecretRevealed)
    {
        if (!_kernel.IsAvailable)
        {
            return _prefs.IsChannelEnabled(pluginId) && (isSecretRevealed || !IsChannelSecret(pluginId));
        }
        try
        {
            return _kernel.GetChannelEffectiveEnabled(State, pluginId, isSecretRevealed).Visible;
        }
        catch
        {
            return IsChannelEnabled(pluginId) && (isSecretRevealed || !IsChannelSecret(pluginId));
        }
    }

    public bool SetChannelEnabled(string pluginId, bool enabled)
    {
        var delta = new ChannelsStateDelta();
        if (enabled) delta.EnableIds.Add(pluginId);
        else delta.DisableIds.Add(pluginId);
        bool ok = ApplyDelta(delta);
        if (ok) _prefs.SetChannelEnabled(pluginId, enabled);
        return ok;
    }

    public bool IsChannelSecret(string pluginId) =>
        State.SecretIds.Contains(pluginId, StringComparer.OrdinalIgnoreCase)
        || _prefs.IsChannelSecret(pluginId);

    public bool SetChannelSecret(string pluginId, bool secret)
    {
        var delta = new ChannelsStateDelta();
        if (secret) delta.AddSecretIds.Add(pluginId);
        else delta.RemoveSecretIds.Add(pluginId);
        bool ok = ApplyDelta(delta);
        if (ok) _prefs.SetChannelSecret(pluginId, secret);
        return ok;
    }

    public bool IsChannelPinned(string pluginId) =>
        State.PinnedIds.Contains(pluginId, StringComparer.OrdinalIgnoreCase);

    public bool SetChannelPinned(string pluginId, bool pinned)
    {
        var delta = new ChannelsStateDelta();
        if (pinned) delta.PinIds.Add(pluginId);
        else delta.UnpinIds.Add(pluginId);
        return ApplyDelta(delta);
    }

    public bool MoveChannel(string pluginId, int direction, IReadOnlyList<string> allOrderedIds)
    {
        var order = State.ChannelOrder.Count > 0
            ? State.ChannelOrder.ToList()
            : allOrderedIds.ToList();
        foreach (string id in allOrderedIds)
        {
            if (!order.Contains(id, StringComparer.OrdinalIgnoreCase))
            {
                order.Add(id);
            }
        }
        int idx = order.FindIndex(x => string.Equals(x, pluginId, StringComparison.OrdinalIgnoreCase));
        if (idx < 0)
        {
            return false;
        }
        int target = Math.Clamp(idx + direction, 0, order.Count - 1);
        if (target == idx)
        {
            return true;
        }
        string item = order[idx];
        order.RemoveAt(idx);
        order.Insert(target, item);
        return ApplyDelta(new ChannelsStateDelta { ChannelOrder = order });
    }

    public IReadOnlyList<string> GetExtraAllowedHosts(string pluginId)
    {
        if (State.ExtraAllowedHosts.TryGetValue(pluginId, out var stateList) && stateList.Count > 0)
        {
            return stateList;
        }
        return _prefs.GetExtraAllowedHosts(pluginId);
    }

    public bool AddExtraAllowedHost(string pluginId, string host)
    {
        string trimmed = host.Trim().ToLowerInvariant();
        if (string.IsNullOrEmpty(trimmed))
        {
            return false;
        }
        var delta = new ChannelsStateDelta();
        delta.AddExtraAllowedHosts[pluginId] = [trimmed];
        bool ok = ApplyDelta(delta);
        if (ok) _prefs.AddExtraAllowedHost(pluginId, trimmed);
        return ok;
    }

    public bool RemoveExtraAllowedHost(string pluginId, string host)
    {
        string trimmed = host.Trim().ToLowerInvariant();
        if (string.IsNullOrEmpty(trimmed))
        {
            return false;
        }
        var delta = new ChannelsStateDelta();
        delta.RemoveExtraAllowedHosts[pluginId] = [trimmed];
        bool ok = ApplyDelta(delta);
        if (ok) _prefs.RemoveExtraAllowedHost(pluginId, trimmed);
        return ok;
    }

    public WebChannelDescriptor? ImportCustomChannelJson(
        string manifestJson,
        IReadOnlyList<string> existingIds,
        IReadOnlyList<string> existingStoreIds,
        out string? error)
    {
        error = null;
        if (!_kernel.IsAvailable)
        {
            error = _kernel.UnavailableReason ?? "Native Rust core unavailable.";
            return null;
        }
        try
        {
            var node = JsonNode.Parse(manifestJson);
            if (node is null)
            {
                error = "Channel manifest JSON is empty or null.";
                return null;
            }
            var validated = _kernel.ValidateCustomChannelDescriptor(
                node,
                existingIds,
                existingStoreIds,
                ["com.scenaplayer.plugin.library", "com.scenaplayer.plugin.podcasts", "com.scenaplayer.plugin.tubewall"]);
            var delta = new ChannelsStateDelta();
            delta.UpsertCustomChannels.Add(validated);
            if (!ApplyDelta(delta))
            {
                error = StatusMessage ?? "Failed to save custom channel to channels-state.json.";
                return null;
            }
            return validated;
        }
        catch (Exception ex)
        {
            error = ex.Message;
            return null;
        }
    }

    public bool RemoveCustomChannel(string pluginId)
    {
        string trimmed = pluginId?.Trim() ?? string.Empty;
        if (string.IsNullOrEmpty(trimmed)
            || !State.CustomChannels.Any(c => string.Equals(c.Id, trimmed, StringComparison.OrdinalIgnoreCase)))
        {
            StatusMessage = $"Refusing to remove '{trimmed}': only custom channels can be removed.";
            return false;
        }
        return ApplyDelta(new ChannelsStateDelta
        {
            RemoveCustomChannelIds = [trimmed],
            RemoveChannelIds = [trimmed],
        });
    }

    public IReadOnlyList<ChannelInfo> OrderChannels(IEnumerable<ChannelInfo> channels)
    {
        var list = channels.ToList();
        if (State.ChannelOrder.Count == 0)
        {
            return list
                .OrderByDescending(c => c.IsBuiltIn)
                .ThenBy(c => c.Name, StringComparer.OrdinalIgnoreCase)
                .ToList();
        }
        var rankMap = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
        for (int i = 0; i < State.ChannelOrder.Count; i++)
        {
            rankMap[State.ChannelOrder[i]] = i;
        }
        return list
            .OrderBy(c => rankMap.TryGetValue(c.PluginId, out int r) ? r : int.MaxValue)
            .ThenByDescending(c => c.IsBuiltIn)
            .ThenBy(c => c.Name, StringComparer.OrdinalIgnoreCase)
            .ToList();
    }
}
