using System.Text.Json;
using Scena.Windows.Models;

namespace Scena.Windows.Services;

/// <summary>
/// Pure WinUI-free LRU session pool tracker (default cap = 3 live WebView2 sessions).
/// Guarantees deterministic oldest-entry eviction and safe teardown callbacks.
/// </summary>
public sealed class WebChannelSessionPool<TSession> where TSession : class
{
    public const int DefaultMaxSessions = 3;

    private readonly int _maxSessions;
    private readonly LinkedList<string> _lruOrder = new();
    private readonly Dictionary<string, (LinkedListNode<string> Node, TSession Session)> _entries = new(StringComparer.OrdinalIgnoreCase);

    public int MaxSessions => _maxSessions;
    public int Count => _entries.Count;

    public WebChannelSessionPool(int maxSessions = DefaultMaxSessions)
    {
        _maxSessions = Math.Clamp(maxSessions, 1, 8);
    }

    public bool TryGet(string key, out TSession? session)
    {
        if (_entries.TryGetValue(key, out var entry))
        {
            _lruOrder.Remove(entry.Node);
            _lruOrder.AddFirst(entry.Node);
            session = entry.Session;
            return true;
        }
        session = null;
        return false;
    }

    /// <summary>
    /// Adds or replaces <paramref name="key"/> and returns any evicted sessions that exceeded <see cref="MaxSessions"/>.
    /// </summary>
    public IReadOnlyList<(string Key, TSession Session)> Put(string key, TSession session)
    {
        var evicted = new List<(string, TSession)>();
        if (_entries.TryGetValue(key, out var existing))
        {
            if (!ReferenceEquals(existing.Session, session))
            {
                evicted.Add((key, existing.Session));
            }
            _lruOrder.Remove(existing.Node);
            _lruOrder.AddFirst(existing.Node);
            _entries[key] = (existing.Node, session);
            return evicted;
        }

        while (_entries.Count >= _maxSessions && _lruOrder.Last is { } oldestNode)
        {
            string oldestKey = oldestNode.Value;
            _lruOrder.RemoveLast();
            if (_entries.TryGetValue(oldestKey, out var oldEntry))
            {
                _entries.Remove(oldestKey);
                evicted.Add((oldestKey, oldEntry.Session));
            }
        }

        var node = _lruOrder.AddFirst(key);
        _entries[key] = (node, session);
        return evicted;
    }

    public bool Remove(string key, out TSession? removed)
    {
        if (_entries.TryGetValue(key, out var entry))
        {
            _entries.Remove(key);
            _lruOrder.Remove(entry.Node);
            removed = entry.Session;
            return true;
        }
        removed = null;
        return false;
    }

    public IReadOnlyList<string> GetKeysMostRecentFirst() => _lruOrder.ToList();

    public IReadOnlyList<TSession> DrainAll()
    {
        var all = _entries.Values.Select(e => e.Session).ToList();
        _entries.Clear();
        _lruOrder.Clear();
        return all;
    }
}

public sealed record DarkThemeCookieSpec(
    string Name,
    string Value,
    string? MergeSeparator,
    IReadOnlyList<string> SkipIfContains);

public sealed record DarkThemeConfigSpec(
    string? ColorScheme,
    IReadOnlyList<DarkThemeCookieSpec> Cookies,
    IReadOnlyDictionary<string, string> LocalStorage);

/// <summary>
/// Parses <c>webChannel.darkTheme</c> directly from a channel's <c>plugin.json</c> manifest
/// (zero edits to Rust <c>core/</c>) and synthesizes safe document-start WebView2 injection JS.
/// </summary>
public static class WebChannelDarkThemeHelper
{
    public static DarkThemeConfigSpec? LoadFromManifest(ChannelInfo? channel)
    {
        if (channel?.ManifestPath is null || !File.Exists(channel.ManifestPath))
        {
            return null;
        }
        try
        {
            return ParseManifestJson(File.ReadAllText(channel.ManifestPath));
        }
        catch
        {
            return null;
        }
    }

    public static DarkThemeConfigSpec? ParseManifestJson(string json)
    {
        try
        {
            using var doc = JsonDocument.Parse(json);
            if (!doc.RootElement.TryGetProperty("webChannel", out var wc)
                || !wc.TryGetProperty("darkTheme", out var dt)
                || dt.ValueKind != JsonValueKind.Object)
            {
                return null;
            }
            string? scheme = dt.TryGetProperty("colorScheme", out var cs) ? cs.GetString() : null;
            var cookies = new List<DarkThemeCookieSpec>();
            if (dt.TryGetProperty("cookies", out var cArr) && cArr.ValueKind == JsonValueKind.Array)
            {
                foreach (var el in cArr.EnumerateArray())
                {
                    string? name = el.TryGetProperty("name", out var n) ? n.GetString() : null;
                    string? value = el.TryGetProperty("value", out var v) ? v.GetString() : null;
                    if (string.IsNullOrWhiteSpace(name) || value is null) continue;
                    string? sep = el.TryGetProperty("mergeSeparator", out var ms) ? ms.GetString() : null;
                    var skips = new List<string>();
                    if (el.TryGetProperty("skipIfContains", out var sk) && sk.ValueKind == JsonValueKind.Array)
                    {
                        foreach (var s in sk.EnumerateArray())
                            if (s.GetString() is { Length: > 0 } str) skips.Add(str);
                    }
                    cookies.Add(new DarkThemeCookieSpec(name!, value, sep, skips));
                }
            }
            var storage = new Dictionary<string, string>(StringComparer.Ordinal);
            if (dt.TryGetProperty("localStorage", out var ls) && ls.ValueKind == JsonValueKind.Object)
            {
                foreach (var prop in ls.EnumerateObject())
                {
                    if (prop.Value.ValueKind == JsonValueKind.String && prop.Value.GetString() is { } val)
                    {
                        storage[prop.Name] = val;
                    }
                }
            }
            return new DarkThemeConfigSpec(scheme, cookies, storage);
        }
        catch
        {
            return null;
        }
    }

    public static string? BuildInjectionScript(DarkThemeConfigSpec? spec, bool isDarkTheme)
    {
        if (spec is null || !isDarkTheme) return null;
        string cookiesJson = JsonSerializer.Serialize(spec.Cookies.Select(c => new
        {
            name = c.Name,
            value = c.Value,
            mergeSeparator = c.MergeSeparator,
            skipIfContains = c.SkipIfContains,
        }));
        string storageJson = JsonSerializer.Serialize(spec.LocalStorage);
        string scheme = JsonSerializer.Serialize(string.IsNullOrWhiteSpace(spec.ColorScheme) ? "dark" : spec.ColorScheme);

        return $$"""
            (() => {
              try {
                const scheme = {{scheme}};
                if (scheme === 'dark' && document.documentElement) {
                  document.documentElement.style.colorScheme = 'dark';
                  const m = document.querySelector('meta[name="color-scheme"]') || document.createElement('meta');
                  m.name = 'color-scheme'; m.content = 'dark';
                  if (!m.parentNode && document.head) document.head.appendChild(m);
                }
                const storage = {{storageJson}};
                for (const [k, v] of Object.entries(storage)) {
                  try { if (localStorage.getItem(k) === null) localStorage.setItem(k, v); } catch (_) {}
                }
                const cookies = {{cookiesJson}};
                for (const spec of cookies) {
                  try {
                    const pairs = document.cookie ? document.cookie.split('; ') : [];
                    const prefix = spec.name + '=';
                    const existing = pairs.find(p => p.startsWith(prefix));
                    if (!existing) {
                      document.cookie = spec.name + '=' + spec.value + '; path=/; SameSite=Lax; Secure';
                    } else {
                      const val = existing.slice(prefix.length);
                      const skip = (spec.skipIfContains || []).some(tok => val.includes(tok));
                      if (!skip && spec.mergeSeparator) {
                        document.cookie = spec.name + '=' + val + spec.mergeSeparator + spec.value + '; path=/; SameSite=Lax; Secure';
                      }
                    }
                  } catch (_) {}
                }
              } catch (_) {}
            })();
            """;
    }
}

/// <summary>
/// Per-session rating lookup state enforcing session-scoped cancellation, generation gating,
/// and immediate invalidation on navigation or ineligible page identity.
/// </summary>
public sealed class WebChannelSessionRatingState
{
    private CancellationTokenSource? _cts;
    private long _generation;

    public long CurrentGeneration => Interlocked.Read(ref _generation);

    public (long Generation, CancellationTokenSource Cts) BeginLookup()
    {
        CancelPending();
        var cts = new CancellationTokenSource();
        _cts = cts;
        long gen = Interlocked.Increment(ref _generation);
        return (gen, cts);
    }

    public void Invalidate()
    {
        CancelPending();
        Interlocked.Increment(ref _generation);
    }

    public bool CanCommit(long generation, CancellationTokenSource cts) =>
        !cts.IsCancellationRequested
        && ReferenceEquals(_cts, cts)
        && Interlocked.Read(ref _generation) == generation;

    private void CancelPending()
    {
        var old = _cts;
        _cts = null;
        if (old is not null)
        {
            try { old.Cancel(); } catch { }
            try { old.Dispose(); } catch { }
        }
    }
}

/// <summary>
/// Tracks registered document-start dark-theme script ID per WebView2 session so theme changes
/// remove stale scripts and never stack duplicate registrations.
/// </summary>
public sealed class WebChannelDarkThemeRegistration
{
    private string? _scriptId;
    private long _generation;

    public string? ScriptId => _scriptId;

    public (long Generation, string? PreviousScriptId) BeginReconcile()
    {
        long gen = Interlocked.Increment(ref _generation);
        string? prev = _scriptId;
        _scriptId = null;
        return (gen, prev);
    }

    public bool TryCommit(long generation, string? newScriptId)
    {
        if (Interlocked.Read(ref _generation) != generation)
        {
            return false;
        }
        _scriptId = newScriptId;
        return true;
    }

    public string? TakeForDispose()
    {
        Interlocked.Increment(ref _generation);
        string? prev = _scriptId;
        _scriptId = null;
        return prev;
    }
}

/// <summary>
/// Pure helper enforcing single-audible-session semantics across pooled WebView2 channels.
/// </summary>
public static class WebChannelAudioPolicy
{
    public static bool ShouldAllowPlaybackReport(string? activeKey, string? reportingKey) =>
        !string.IsNullOrWhiteSpace(activeKey)
        && !string.IsNullOrWhiteSpace(reportingKey)
        && string.Equals(activeKey, reportingKey, StringComparison.OrdinalIgnoreCase);

    public static bool ResolveEffectiveMute(bool userMuted, bool isActiveSession) =>
        !isActiveSession || userMuted;
}

/// <summary>
/// Resolves whether Sign Out must perform domain-scoped cookie removal (shared SSO/secret profile)
/// or full profile wipe (isolated profile), always preferring the live pooled session's attached mode
/// over subsequently changed user preferences.
/// </summary>
public static class WebChannelSignOutScope
{
    public static bool ResolveIsShared(
        WebChannelProfileMode? liveSessionProfileMode,
        bool prefIsSecret,
        bool prefIsIsolated)
    {
        var effectiveMode = liveSessionProfileMode
            ?? WebChannelPolicyService.ResolveProfileMode(prefIsSecret, prefIsIsolated);
        return effectiveMode != WebChannelProfileMode.Isolated;
    }
}
