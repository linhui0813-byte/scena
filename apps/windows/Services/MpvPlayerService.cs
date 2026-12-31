using System.Globalization;
using System.Runtime.InteropServices;
using System.Text.Json;
using System.Text.Json.Serialization;
using Scena.Windows.Models;

namespace Scena.Windows.Services;

public enum StreamStartupProfile
{
    LocalFile,
    RemoteShortForm,
    RemoteLongForm,
}

public sealed record StreamStartupPlan(
    StreamStartupProfile Profile,
    bool WaitToMinimizeStalling,
    double InitialCachePauseWaitSeconds,
    double PreferredForwardBufferSeconds,
    bool MpvCacheEnabled,
    string MpvHlsBitrate,
    double? WarmStartBitrateBps);

public static class VideoOutputRecoveryPolicy
{
    public const int MaxRecoveryAttemptsPerLoad = 2;

    public static bool ShouldRecover(
        bool isVideoMode,
        bool isLoaded,
        bool isPaused,
        bool hasRenderContext,
        long currentVid,
        bool voConfigured,
        int attemptsUsed)
    {
        if (!isVideoMode || !isLoaded || isPaused || !hasRenderContext)
        {
            return false;
        }
        if (attemptsUsed >= MaxRecoveryAttemptsPerLoad)
        {
            return false;
        }
        return currentVid <= 0 || !voConfigured;
    }
}

public static class StreamStartupPolicy
{
    public const double StartupWaitCapSeconds = 1.2;
    public const int SpinnerDelayMilliseconds = 400;
    public const double BandwidthDecayTtlSeconds = 86_400.0;
    public const double EwmaAlpha = 0.30;
    public const double WarmStartSafetyFactor = 0.70;
    public const double MinWarmStartBitrateBps = 2_500_000.0;
    public const double MaxWarmStartBitrateBps = 35_000_000.0;
    public const double MaxValidSampleBitrateBps = 2_000_000_000.0;
    public const double HighBitrateMaxThresholdBps = 12_000_000.0;
    public const double NextQueuePreconnectLeadSeconds = 30.0;
    public const double BandwidthPersistIntervalSeconds = 5.0;
    public const string GlobalBandwidthKey = "__global__";

    public static bool ShouldRecordCacheSpeedSample(bool pausedForCache, bool hasObservedBufferState, int bufferPercent, double bitsPerSecond)
    {
        if (!double.IsFinite(bitsPerSecond) || bitsPerSecond <= 0 || bitsPerSecond > MaxValidSampleBitrateBps)
        {
            return false;
        }
        return pausedForCache || (hasObservedBufferState && bufferPercent < 100);
    }

    public static bool ShouldReleaseStartupBufferWait(double elapsedSeconds, bool isRemote, bool hasRenderedFrame, bool pausedForCache, bool alreadyReleased)
    {
        if (!isRemote || alreadyReleased || !double.IsFinite(elapsedSeconds) || elapsedSeconds < StartupWaitCapSeconds)
        {
            return false;
        }
        return pausedForCache || !hasRenderedFrame;
    }

    public static IReadOnlyList<(string Name, string Value)> StartupDeadlineReleaseProperties { get; } =
    [
        ("cache-pause-wait", "0"),
        ("cache-pause-initial", "no"),
    ];

    public static string? ResolveNextQueuePreconnectUrl(
        IReadOnlyList<string> playlist,
        int playlistIndex,
        double positionSeconds,
        double durationSeconds,
        bool isPrivate)
    {
        if (isPrivate
            || durationSeconds <= 0
            || !double.IsFinite(positionSeconds)
            || !double.IsFinite(durationSeconds)
            || (durationSeconds - positionSeconds) > NextQueuePreconnectLeadSeconds
            || playlistIndex < 0
            || playlistIndex + 1 >= playlist.Count)
        {
            return null;
        }
        string next = playlist[playlistIndex + 1];
        return IsRemoteHttpUri(next) ? next.Trim() : null;
    }

    public static bool IsRemoteHttpUri(string? pathOrUri)
    {
        if (string.IsNullOrWhiteSpace(pathOrUri))
        {
            return false;
        }
        string trimmed = pathOrUri.Trim();
        return trimmed.StartsWith("http://", StringComparison.OrdinalIgnoreCase)
            || trimmed.StartsWith("https://", StringComparison.OrdinalIgnoreCase);
    }

    public static string? ExtractHost(string? pathOrUri)
    {
        if (!IsRemoteHttpUri(pathOrUri))
        {
            return null;
        }
        return Uri.TryCreate(pathOrUri!.Trim(), UriKind.Absolute, out Uri? uri)
            ? NormalizeHost(uri.Host)
            : null;
    }

    public static double? ComputeWarmStartBitrate(double? estimatedBitrateBps)
    {
        if (estimatedBitrateBps is not { } est || !double.IsFinite(est) || est <= 0)
        {
            return null;
        }
        double scaled = est * WarmStartSafetyFactor;
        return Math.Clamp(scaled, MinWarmStartBitrateBps, MaxWarmStartBitrateBps);
    }

    public static StreamStartupPlan Resolve(string? pathOrUri, bool isShortForm = false, double? estimatedBitrateBps = null)
    {
        if (!IsRemoteHttpUri(pathOrUri))
        {
            return new StreamStartupPlan(
                StreamStartupProfile.LocalFile,
                WaitToMinimizeStalling: false,
                InitialCachePauseWaitSeconds: 0,
                PreferredForwardBufferSeconds: 0,
                MpvCacheEnabled: false,
                MpvHlsBitrate: "max",
                WarmStartBitrateBps: null);
        }

        double? warmStart = ComputeWarmStartBitrate(estimatedBitrateBps);
        if (isShortForm)
        {
            string hls = warmStart is { } sw
                ? ((long)Math.Round(sw)).ToString(CultureInfo.InvariantCulture)
                : "max";
            return new StreamStartupPlan(
                StreamStartupProfile.RemoteShortForm,
                WaitToMinimizeStalling: false,
                InitialCachePauseWaitSeconds: 0,
                PreferredForwardBufferSeconds: 2.0,
                MpvCacheEnabled: true,
                MpvHlsBitrate: hls,
                WarmStartBitrateBps: warmStart);
        }

        string longHls = warmStart is { } lw
            ? (lw >= HighBitrateMaxThresholdBps ? "max" : ((long)Math.Round(lw)).ToString(CultureInfo.InvariantCulture))
            : "max";
        return new StreamStartupPlan(
            StreamStartupProfile.RemoteLongForm,
            WaitToMinimizeStalling: true,
            InitialCachePauseWaitSeconds: StartupWaitCapSeconds,
            PreferredForwardBufferSeconds: 6.0,
            MpvCacheEnabled: true,
            MpvHlsBitrate: longHls,
            WarmStartBitrateBps: warmStart);
    }

    public static IReadOnlyList<(string Name, string Value)> GetMpvProperties(StreamStartupPlan plan)
    {
        if (!plan.MpvCacheEnabled)
        {
            return
            [
                ("cache", "no"),
                ("cache-pause-initial", "no"),
            ];
        }
        string waitStr = Math.Max(0, plan.InitialCachePauseWaitSeconds).ToString("0.0", CultureInfo.InvariantCulture);
        return
        [
            ("cache", "yes"),
            ("cache-secs", "15"),
            ("demuxer-readahead-secs", "10"),
            ("demuxer-max-bytes", "64MiB"),
            ("cache-pause", "yes"),
            ("cache-pause-initial", "yes"),
            ("cache-pause-wait", waitStr),
            ("hls-bitrate", plan.MpvHlsBitrate),
        ];
    }

    internal static string? NormalizeHost(string? host)
    {
        if (string.IsNullOrWhiteSpace(host))
        {
            return null;
        }
        string norm = host.Trim().ToLowerInvariant();
        return norm.Length == 0 ? null : norm;
    }
}

public sealed class BandwidthMemoryStore
{
    public sealed class Sample
    {
        [JsonPropertyName("ewmaBps")]
        public double EwmaBps { get; init; }

        [JsonPropertyName("updatedAtEpochSec")]
        public double UpdatedAtEpochSec { get; init; }
    }

    private readonly object _lock = new();
    private readonly string? _filePath;
    private Dictionary<string, Sample> _samples = new(StringComparer.Ordinal);
    private bool _isDirty;
    private bool _hasPersistedOnce;
    private double _lastPersistEpochSec;
    private int _persistWriteCount;

    public int PersistWriteCount
    {
        get
        {
            lock (_lock)
            {
                return _persistWriteCount;
            }
        }
    }

    public static string? GetDefaultFilePath()
    {
        string localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        if (string.IsNullOrWhiteSpace(localAppData))
        {
            return null;
        }
        return Path.Combine(localAppData, "Scena", "bandwidth-memory.json");
    }

    public BandwidthMemoryStore(string? filePath = null)
    {
        _filePath = string.IsNullOrWhiteSpace(filePath) ? null : filePath.Trim();
        LoadFromDisk();
    }

    public void RecordSample(string? host, double bitsPerSecond, double? nowEpochSec = null, bool isPrivate = false)
    {
        if (isPrivate)
        {
            return;
        }
        double now = nowEpochSec ?? DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() / 1000.0;
        if (!double.IsFinite(now)
            || !double.IsFinite(bitsPerSecond)
            || bitsPerSecond <= 0
            || bitsPerSecond > StreamStartupPolicy.MaxValidSampleBitrateBps)
        {
            return;
        }

        lock (_lock)
        {
            UpdateLocked(StreamStartupPolicy.GlobalBandwidthKey, bitsPerSecond, now);
            string? normHost = StreamStartupPolicy.NormalizeHost(host);
            if (normHost is not null)
            {
                UpdateLocked(normHost, bitsPerSecond, now);
            }
            _isDirty = true;
            if (!_hasPersistedOnce
                || now < _lastPersistEpochSec
                || (now - _lastPersistEpochSec) >= StreamStartupPolicy.BandwidthPersistIntervalSeconds)
            {
                PersistLocked(now);
            }
        }
    }

    public void Flush(double? nowEpochSec = null)
    {
        double now = nowEpochSec ?? DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() / 1000.0;
        lock (_lock)
        {
            if (_isDirty)
            {
                PersistLocked(now);
            }
        }
    }

    public double? GetEstimatedBitrateBps(string? host, double? nowEpochSec = null)
    {
        double now = nowEpochSec ?? DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() / 1000.0;
        if (!double.IsFinite(now))
        {
            return null;
        }
        lock (_lock)
        {
            string? normHost = StreamStartupPolicy.NormalizeHost(host);
            if (normHost is not null
                && _samples.TryGetValue(normHost, out Sample? hostSample)
                && IsFresh(hostSample, now))
            {
                return hostSample.EwmaBps;
            }
            if (_samples.TryGetValue(StreamStartupPolicy.GlobalBandwidthKey, out Sample? globalSample)
                && IsFresh(globalSample, now))
            {
                return globalSample.EwmaBps;
            }
            return null;
        }
    }

    private void UpdateLocked(string key, double sampleBps, double now)
    {
        double next = sampleBps;
        if (_samples.TryGetValue(key, out Sample? existing) && IsFresh(existing, now))
        {
            next = (StreamStartupPolicy.EwmaAlpha * sampleBps) + ((1.0 - StreamStartupPolicy.EwmaAlpha) * existing.EwmaBps);
        }
        _samples[key] = new Sample
        {
            EwmaBps = next,
            UpdatedAtEpochSec = now,
        };
    }

    private void LoadFromDisk()
    {
        if (_filePath is null || !File.Exists(_filePath))
        {
            return;
        }
        try
        {
            string json = File.ReadAllText(_filePath);
            var decoded = JsonSerializer.Deserialize<Dictionary<string, Sample>>(json);
            if (decoded is not null)
            {
                _samples = decoded;
            }
        }
        catch
        {
            // Ignore unreadable cache file cleanly.
        }
    }

    private void PersistLocked(double now)
    {
        if (_filePath is null)
        {
            return;
        }
        string temp = $"{_filePath}.{Guid.NewGuid():N}.tmp";
        try
        {
            string? dir = Path.GetDirectoryName(_filePath);
            if (!string.IsNullOrEmpty(dir))
            {
                Directory.CreateDirectory(dir);
            }
            string json = JsonSerializer.Serialize(_samples);
            File.WriteAllText(temp, json);
            File.Move(temp, _filePath, overwrite: true);
            _isDirty = false;
            _hasPersistedOnce = true;
            _lastPersistEpochSec = now;
            _persistWriteCount++;
        }
        catch
        {
            try { if (File.Exists(temp)) File.Delete(temp); } catch { }
            // Ignore read-only/transient cache write errors cleanly.
        }
    }

    private static bool IsFresh(Sample sample, double now)
    {
        if (!double.IsFinite(sample.EwmaBps) || sample.EwmaBps <= 0 || !double.IsFinite(sample.UpdatedAtEpochSec))
        {
            return false;
        }
        double age = now - sample.UpdatedAtEpochSec;
        return age >= 0 && age < StreamStartupPolicy.BandwidthDecayTtlSeconds;
    }
}

public enum MpvRenderMode
{
    Video = 0,
    AudioOnly = 1,
}

public sealed class MpvFrameEventArgs : EventArgs
{
    public int Width { get; }
    public int Height { get; }
    public int Stride { get; }
    public byte[] BgraPixels { get; }

    public MpvFrameEventArgs(int width, int height, int stride, byte[] bgraPixels)
    {
        Width = width;
        Height = height;
        Stride = stride;
        BgraPixels = bgraPixels;
    }
}

public sealed class MpvStateSnapshot
{
    public bool IsLoaded { get; init; }
    public bool IsPlaying { get; init; }
    public bool IsPaused { get; init; }
    public double PositionSeconds { get; init; }
    public double DurationSeconds { get; init; }
    public double VolumePercent { get; init; } = 100.0;
    public double Speed { get; init; } = 1.0;
    public bool IsMuted { get; init; }
    public bool IsLooping { get; init; }
    public int VideoWidth { get; init; }
    public int VideoHeight { get; init; }
    public string HwdecCurrent { get; init; } = "auto";
    public string? VideoCodec { get; init; }
    public string? AudioCodec { get; init; }
    public string? MediaTitle { get; init; }
    public string? CurrentSource { get; init; }
    public bool IsBuffering { get; init; }
    public int BufferPercent { get; init; }
    public double CacheSpeedBps { get; init; }
}

/// <summary>
/// Real libmpv-2.dll media player engine supporting native Direct3D 11 GPU Video output
/// (<c>MPV_RENDER_API_TYPE_D3D11</c> + <c>gpu-next</c>/<c>gpu</c> into WinUI 3 <c>SwapChainPanel</c>,
/// with automatic <c>sw-dynamic</c> fallback) and lightweight AudioOnly output for Podcasts.
/// </summary>
public sealed unsafe class MpvPlayerService : IDisposable
{
    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        PropertyNameCaseInsensitive = true,
    };

    private const ulong ObsPause = 1;
    private const ulong ObsTimePos = 2;
    private const ulong ObsDuration = 3;
    private const ulong ObsHwdec = 4;
    private const ulong ObsWidth = 5;
    private const ulong ObsHeight = 6;
    private const ulong ObsTitle = 7;
    private const ulong ObsPausedForCache = 8;
    private const ulong ObsCacheBufferingState = 9;
    private const ulong ObsCacheSpeed = 10;

    private readonly object _handleLock = new();
    private readonly object _deadlineLock = new();
    private readonly object _stateLock = new();
    private readonly object _frameLock = new();
    private readonly MpvRenderMode _mode;
    private readonly AutoResetEvent _renderSignal = new(false);
    private readonly MpvNative.MpvRenderUpdateFn _renderUpdateCallback;

    private IntPtr _mpv;
    private IntPtr _renderCtx;
    private D3D11GpuRenderer? _gpuRenderer;
    private string? _activeMpvRenderer;
    private long _swFrameCount;
    private int _forceGpuRedraw;
    private bool _reportedDeviceLost;
    private Thread? _eventThread;
    private Thread? _renderThread;
    private volatile bool _stopping;
    private volatile bool _deferredTerminate;
    private int _activeWorkers;
    private int _nativeFreed;
    private int _signalDisposed;
    private bool _disposed;

    private byte* _alignedSurface;
    private nuint _alignedCapacity;
    private byte[] _frameWriteBuffer = [];
    private byte[] _frameReadyBuffer = [];
    private int _targetWidth = 1280;
    private int _targetHeight = 720;
    private int _latestFrameWidth;
    private int _latestFrameHeight;
    private int _latestFrameStride;
    private bool _hasPendingFrame;
    private bool _suppressEofAutoNext;
    private bool _isPrivateSession;
    private bool _hasObservedBufferState;
    private bool _startupWaitReleased;
    private int _hasRenderedFrameForLoad;
    private int _videoRestoreAttempts;
    private bool _isRestoringVideoOutput;
    private long _loadGeneration;
    private CancellationTokenSource? _startupDeadlineCts;
    private string _activeAudioDevice = "auto";

    public const double MinSpeed = 0.25;
    public const double MaxSpeed = 4.0;
    public const long MinAudioDelayMs = -5000;
    public const long MaxAudioDelayMs = 5000;
    public const double MinAudioDelaySeconds = -5.0;
    public const double MaxAudioDelaySeconds = 5.0;

    public static double ClampSpeed(double speed) =>
        double.IsFinite(speed) ? Math.Clamp(speed, MinSpeed, MaxSpeed) : 1.0;

    public static long ClampAudioDelayMs(long delayMs) =>
        Math.Clamp(delayMs, MinAudioDelayMs, MaxAudioDelayMs);

    public static double ClampAudioDelayMs(double delayMs) =>
        double.IsFinite(delayMs) ? Math.Clamp(delayMs, MinAudioDelayMs, MaxAudioDelayMs) : 0.0;

    public string ActiveAudioDevice => _activeAudioDevice;

    private MpvStateSnapshot _state = new();

    public BandwidthMemoryStore BandwidthMemory { get; } = new(BandwidthMemoryStore.GetDefaultFilePath());
    public bool IsPrivateSession
    {
        get => _isPrivateSession;
        set => _isPrivateSession = value;
    }

    public const int MinRenderWidth = 160;
    public const int MinRenderHeight = 90;
    public const int MaxRenderWidth = 3840;
    public const int MaxRenderHeight = 2160;

    public bool IsAvailable { get; private set; }
    public string? UnavailableReason { get; private set; }
    public ulong ApiVersion { get; private set; }
    public string? ResolvedLibraryPath => MpvNative.ResolvedLibraryPath;
    public MpvRenderMode Mode => _mode;
    public string ActiveRenderBackend { get; private set; } = "none";
    public string? RenderFallbackReason { get; private set; }
    public bool IsGpuRenderActive => _gpuRenderer is not null && !_disposed;
    public string? RenderAdapterName => _gpuRenderer?.AdapterName;
    public string? RenderFeatureLevel => _gpuRenderer is not null ? D3D11GpuRenderer.FormatFeatureLevel(_gpuRenderer.FeatureLevel) : null;
    public string? RenderMpvRenderer => _activeMpvRenderer;
    public long RenderedFrameCount => _gpuRenderer?.RenderedFrameCount ?? Interlocked.Read(ref _swFrameCount);
    public int SwapChainWidth => _gpuRenderer?.SwapChainWidth ?? 0;
    public int SwapChainHeight => _gpuRenderer?.SwapChainHeight ?? 0;
    public float SwapChainScale => _gpuRenderer?.SwapChainScale ?? 1.0f;
    public int RenderTargetWidth => Volatile.Read(ref _targetWidth);
    public int RenderTargetHeight => Volatile.Read(ref _targetHeight);

    public MpvStateSnapshot State
    {
        get
        {
            lock (_stateLock)
            {
                return _state;
            }
        }
    }

    public event EventHandler<MpvStateSnapshot>? StateChanged;
    public event EventHandler? FrameAvailable;
    public event EventHandler? RenderTelemetryChanged;
    public event EventHandler? TracksChanged;
    public event EventHandler<string>? FileLoaded;
    public event EventHandler<string>? EndOfFileReached;
    public event EventHandler<string>? PlaybackError;

    public MpvPlayerService(MpvRenderMode mode = MpvRenderMode.Video, int initialWidth = 1280, int initialHeight = 720)
    {
        _mode = mode;
        _targetWidth = ClampEven(initialWidth, MinRenderWidth, MaxRenderWidth);
        _targetHeight = ClampEven(initialHeight, MinRenderHeight, MaxRenderHeight);
        _renderUpdateCallback = OnRenderUpdate;

        if (!MpvNative.TryProbeAvailability(out ulong apiVersion, out string? probeError))
        {
            IsAvailable = false;
            UnavailableReason = probeError;
            return;
        }
        ApiVersion = apiVersion;

        try
        {
            InitializeCore();
            IsAvailable = true;
        }
        catch (Exception ex)
        {
            IsAvailable = false;
            UnavailableReason = $"Failed to initialize libmpv-2.dll: {ex.Message}";
            ShutdownNative();
        }
    }

    private static int ClampEven(int value, int min, int max)
    {
        int clamped = Math.Clamp(value, min, max);
        return clamped - (clamped % 2);
    }

    private void InitializeCore()
    {
        _mpv = MpvNative.mpv_create();
        if (_mpv == IntPtr.Zero)
        {
            throw new InvalidOperationException("mpv_create() returned null.");
        }

        // Core options set before mpv_initialize
        MpvNative.SetOptionString(_mpv, "terminal", "no");
        MpvNative.SetOptionString(_mpv, "msg-level", "all=warn");
        MpvNative.SetOptionString(_mpv, "idle", "yes");
        MpvNative.SetOptionString(_mpv, "keep-open", "no");
        MpvNative.SetOptionString(_mpv, "audio-client-name", "Scena");
        MpvNative.SetOptionString(_mpv, "input-default-bindings", "no");
        MpvNative.SetOptionString(_mpv, "input-vo-keyboard", "no");
        MpvNative.SetOptionString(_mpv, "osd-level", "0");
        MpvNative.SetOptionString(_mpv, "sub-auto", "no"); // Subtitles parsed via Rust spina_kernel.dll overlay
        MpvNative.SetOptionString(_mpv, "volume-max", "200");
        MpvNative.SetOptionString(_mpv, "video-timing-offset", "0");

        if (_mode == MpvRenderMode.AudioOnly)
        {
            MpvNative.SetOptionString(_mpv, "vid", "no");
            MpvNative.SetOptionString(_mpv, "vo", "null");
            MpvNative.SetOptionString(_mpv, "audio-display", "no");
        }
        else
        {
            // d3d11va decodes directly on the shared ID3D11Device (zero-copy) when D3D11 render API is active,
            // and automatically falls back to software decode when the adapter lacks hardware decoding.
            bool forceSw = D3D11GpuRenderer.IsForceSoftwareRenderRequested();
            MpvNative.SetOptionString(_mpv, "vo", "libmpv");
            MpvNative.SetOptionString(_mpv, "hwdec", forceSw ? "d3d11va-copy" : "d3d11va");
            MpvNative.SetOptionString(_mpv, "hwdec-codecs", "all");
            MpvNative.SetOptionString(_mpv, "video-sync", "audio");
            MpvNative.SetOptionString(_mpv, "sub-visibility", "no");
        }

        int initRc = MpvNative.mpv_initialize(_mpv);
        if (initRc < 0)
        {
            throw new InvalidOperationException($"mpv_initialize failed: {MpvNative.GetErrorString(initRc)}");
        }

        MpvNative.ObserveProperty(_mpv, ObsPause, "pause", MpvNative.MpvFormatFlag);
        MpvNative.ObserveProperty(_mpv, ObsTimePos, "time-pos", MpvNative.MpvFormatDouble);
        MpvNative.ObserveProperty(_mpv, ObsDuration, "duration", MpvNative.MpvFormatDouble);
        MpvNative.ObserveProperty(_mpv, ObsHwdec, "hwdec-current", MpvNative.MpvFormatString);
        MpvNative.ObserveProperty(_mpv, ObsWidth, "width", MpvNative.MpvFormatInt64);
        MpvNative.ObserveProperty(_mpv, ObsHeight, "height", MpvNative.MpvFormatInt64);
        MpvNative.ObserveProperty(_mpv, ObsTitle, "media-title", MpvNative.MpvFormatString);
        MpvNative.ObserveProperty(_mpv, ObsPausedForCache, "paused-for-cache", MpvNative.MpvFormatFlag);
        MpvNative.ObserveProperty(_mpv, ObsCacheBufferingState, "cache-buffering-state", MpvNative.MpvFormatInt64);
        MpvNative.ObserveProperty(_mpv, ObsCacheSpeed, "cache-speed", MpvNative.MpvFormatInt64);

        if (_mode == MpvRenderMode.AudioOnly)
        {
            ActiveRenderBackend = "audio-only";
            RenderFallbackReason = null;
        }
        else
        {
            if (!TryInitializeD3D11RenderContext())
            {
                // Keep playback functional on headless hosts or when SCENA_FORCE_SW_RENDER=1 is set.
                MpvNative.SetPropertyString(_mpv, "hwdec", "d3d11va-copy");
                ActiveRenderBackend = D3D11GpuRenderer.BackendSwDynamic;
                _activeMpvRenderer = "sw";
                InitializeSwRenderContext();
            }

            MpvNative.mpv_render_context_set_update_callback(_renderCtx, _renderUpdateCallback, IntPtr.Zero);
            RenderTelemetryChanged?.Invoke(this, EventArgs.Empty);

            _renderThread = new Thread(RenderLoop)
            {
                IsBackground = true,
                Name = _gpuRenderer is not null ? "Scena.MpvD3D11Render" : "Scena.MpvSwRender",
            };
            Interlocked.Increment(ref _activeWorkers);
            _renderThread.Start();
        }

        _eventThread = new Thread(EventLoop)
        {
            IsBackground = true,
            Name = "Scena.MpvEvents",
        };
        Interlocked.Increment(ref _activeWorkers);
        _eventThread.Start();
    }

    private bool TryInitializeD3D11RenderContext()
    {
        if (D3D11GpuRenderer.IsForceSoftwareRenderRequested())
        {
            RenderFallbackReason = D3D11GpuRenderer.ResolveBackendDecision(forceSoftware: true, d3d11Available: false).FallbackReason;
            return false;
        }

        var gpu = D3D11GpuRenderer.TryCreate(out string? d3dError);
        if (gpu is null)
        {
            RenderFallbackReason = d3dError ?? "Direct3D 11 device creation failed; using dynamic-size software render.";
            return false;
        }

        IntPtr apiTypePtr = Marshal.StringToCoTaskMemUTF8(MpvNative.MpvRenderApiTypeD3D11);
        MpvNative.MpvD3D11InitParams initParams = new() { Device = gpu.DeviceHandle };
        MpvNative.MpvRenderParam* createParams = stackalloc MpvNative.MpvRenderParam[4];
        createParams[0] = new MpvNative.MpvRenderParam
        {
            Type = MpvNative.MpvRenderParamApiType,
            Data = apiTypePtr,
        };
        createParams[1] = new MpvNative.MpvRenderParam
        {
            Type = MpvNative.MpvRenderParamD3D11InitParams,
            Data = (IntPtr)(&initParams),
        };
        createParams[3] = new MpvNative.MpvRenderParam
        {
            Type = MpvNative.MpvRenderParamInvalid,
            Data = IntPtr.Zero,
        };
        string? lastError = null;
        try
        {
            string[] candidates = [MpvNative.MpvRenderRendererGpuNext, MpvNative.MpvRenderRendererGpu];
            foreach (string rendererName in candidates)
            {
                IntPtr rendererPtr = Marshal.StringToCoTaskMemUTF8(rendererName);
                try
                {
                    createParams[2] = new MpvNative.MpvRenderParam
                    {
                        Type = MpvNative.MpvRenderParamRenderer,
                        Data = rendererPtr,
                    };

                    int rc = MpvNative.mpv_render_context_create(out IntPtr rctx, _mpv, (IntPtr)createParams);
                    if (rc >= 0 && rctx != IntPtr.Zero)
                    {
                        _renderCtx = rctx;
                        _gpuRenderer = gpu;
                        _activeMpvRenderer = rendererName;
                        var decision = D3D11GpuRenderer.ResolveBackendDecision(forceSoftware: false, d3d11Available: true, rendererName);
                        ActiveRenderBackend = decision.BackendId;
                        RenderFallbackReason = null;
                        return true;
                    }
                    lastError = $"mpv_render_context_create(d3d11, {rendererName}) failed: {MpvNative.GetErrorString(rc)}";
                }
                finally
                {
                    Marshal.FreeCoTaskMem(rendererPtr);
                }
            }
        }
        finally
        {
            Marshal.FreeCoTaskMem(apiTypePtr);
        }

        gpu.Dispose();
        RenderFallbackReason = lastError ?? "libmpv-2.dll does not support MPV_RENDER_API_TYPE_D3D11; using dynamic-size software render.";
        return false;
    }

    private void InitializeSwRenderContext()
    {
        IntPtr apiTypePtr = Marshal.StringToCoTaskMemUTF8(MpvNative.MpvRenderApiTypeSw);
        try
        {
            MpvNative.MpvRenderParam* createParams = stackalloc MpvNative.MpvRenderParam[2];
            createParams[0] = new MpvNative.MpvRenderParam
            {
                Type = MpvNative.MpvRenderParamApiType,
                Data = apiTypePtr,
            };
            createParams[1] = new MpvNative.MpvRenderParam
            {
                Type = MpvNative.MpvRenderParamInvalid,
                Data = IntPtr.Zero,
            };

            int rc = MpvNative.mpv_render_context_create(out _renderCtx, _mpv, (IntPtr)createParams);
            if (rc < 0 || _renderCtx == IntPtr.Zero)
            {
                throw new InvalidOperationException($"mpv_render_context_create(sw) failed: {MpvNative.GetErrorString(rc)}");
            }
        }
        finally
        {
            Marshal.FreeCoTaskMem(apiTypePtr);
        }
    }

    public bool AttachSwapChainPanel(IntPtr swapChainPanelNativePtr, double logicalWidth, double logicalHeight, double rasterizationScale)
    {
        var gpu = _gpuRenderer;
        if (gpu is null || _disposed)
        {
            return false;
        }
        bool ok = gpu.AttachSwapChainPanel(swapChainPanelNativePtr, logicalWidth, logicalHeight, rasterizationScale);
        if (ok)
        {
            // Force a repaint so paused videos immediately draw onto the freshly attached/recreated swapchain.
            Interlocked.Exchange(ref _forceGpuRedraw, 1);
            SafeSetRenderSignal();
            RenderTelemetryChanged?.Invoke(this, EventArgs.Empty);
        }
        return ok;
    }

    public void DetachSwapChainPanel(IntPtr swapChainPanelNativePtr)
    {
        _gpuRenderer?.DetachSwapChainPanel(swapChainPanelNativePtr);
    }

    public void SetSwapChainSize(double logicalWidth, double logicalHeight, double rasterizationScale)
    {
        var gpu = _gpuRenderer;
        if (gpu is not null)
        {
            int prevW = gpu.SwapChainWidth;
            int prevH = gpu.SwapChainHeight;
            float prevScale = gpu.SwapChainScale;
            if (gpu.Resize(logicalWidth, logicalHeight, rasterizationScale))
            {
                if (gpu.HasPendingResize || gpu.SwapChainWidth != prevW || gpu.SwapChainHeight != prevH || Math.Abs(gpu.SwapChainScale - prevScale) > 0.001f)
                {
                    Interlocked.Exchange(ref _forceGpuRedraw, 1);
                    SafeSetRenderSignal();
                }
            }
        }
        else
        {
            double safeScale = double.IsFinite(rasterizationScale) && rasterizationScale > 0 ? rasterizationScale : 1.0;
            SetRenderSize((int)Math.Round(logicalWidth * safeScale), (int)Math.Round(logicalHeight * safeScale));
        }
    }

    private void SafeSetRenderSignal()
    {
        if (Volatile.Read(ref _signalDisposed) != 0)
        {
            return;
        }
        try
        {
            _renderSignal.Set();
        }
        catch (ObjectDisposedException)
        {
            // Ignore race if teardown disposed the wait handle concurrently.
        }
    }

    private void OnRenderUpdate(IntPtr cbCtx)
    {
        if (!_stopping)
        {
            SafeSetRenderSignal();
        }
    }

    public void SetRenderSize(int width, int height)
    {
        if (_mode != MpvRenderMode.Video)
        {
            return;
        }
        int w = ClampEven(width, MinRenderWidth, MaxRenderWidth);
        int h = ClampEven(height, MinRenderHeight, MaxRenderHeight);
        if (w == Volatile.Read(ref _targetWidth) && h == Volatile.Read(ref _targetHeight))
        {
            return;
        }
        Volatile.Write(ref _targetWidth, w);
        Volatile.Write(ref _targetHeight, h);
        SafeSetRenderSignal();
    }

    /// <summary>
    /// Copies the latest decoded BGRA frame into a caller-owned buffer under lock so the render loop
    /// can never mutate pixels concurrently with UI upload (zero tearing across frames).
    /// </summary>
    public bool TryCopyLatestFrame(ref byte[] destination, out int width, out int height, out int stride)
    {
        lock (_frameLock)
        {
            if (!_hasPendingFrame || _latestFrameWidth <= 0 || _latestFrameHeight <= 0)
            {
                width = 0;
                height = 0;
                stride = 0;
                return false;
            }
            width = _latestFrameWidth;
            height = _latestFrameHeight;
            stride = _latestFrameStride;
            int required = stride * height;
            if (destination.Length != required)
            {
                destination = new byte[required];
            }
            Buffer.BlockCopy(_frameReadyBuffer, 0, destination, 0, required);
            _hasPendingFrame = false;
            return true;
        }
    }

    public bool Load(string pathOrUri, bool autoPlay = true)
    {
        if (!IsAvailable || string.IsNullOrWhiteSpace(pathOrUri))
        {
            return false;
        }

        string trimmedSource = pathOrUri.Trim();
        bool isRemote = StreamStartupPolicy.IsRemoteHttpUri(trimmedSource);

        // Publish CurrentSource/IsLoaded BEFORE issuing loadfile so synchronous mpv events
        // and render callbacks immediately associate with the new media source.
        UpdateState(s => new MpvStateSnapshot
        {
            IsLoaded = true,
            IsPlaying = autoPlay,
            IsPaused = !autoPlay,
            PositionSeconds = 0,
            DurationSeconds = 0,
            VolumePercent = s.VolumePercent,
            Speed = s.Speed,
            IsMuted = s.IsMuted,
            IsLooping = s.IsLooping,
            VideoWidth = s.VideoWidth,
            VideoHeight = s.VideoHeight,
            HwdecCurrent = s.HwdecCurrent,
            MediaTitle = Path.GetFileNameWithoutExtension(trimmedSource),
            CurrentSource = trimmedSource,
            IsBuffering = false,
            BufferPercent = 0,
            CacheSpeedBps = 0,
        });

        string? loadError = null;
        bool aborted = false;
        lock (_handleLock)
        {
            if (_mpv == IntPtr.Zero || _disposed)
            {
                aborted = true;
            }
            else
            {
                _suppressEofAutoNext = false;
                _hasObservedBufferState = false;
                _startupWaitReleased = false;
                Volatile.Write(ref _hasRenderedFrameForLoad, 0);
                _videoRestoreAttempts = 0;
                CancelStartupDeadline();
                long gen = Interlocked.Increment(ref _loadGeneration);
                double? estBps = isRemote
                    ? BandwidthMemory.GetEstimatedBitrateBps(StreamStartupPolicy.ExtractHost(trimmedSource))
                    : null;
                StreamStartupPlan plan = StreamStartupPolicy.Resolve(trimmedSource, isShortForm: false, estBps);
                foreach (var (propName, propVal) in StreamStartupPolicy.GetMpvProperties(plan))
                {
                    // Ignore unsupported options cleanly on older libmpv builds without failing load.
                    _ = MpvNative.SetPropertyString(_mpv, propName, propVal);
                }
                MpvNative.SetPropertyFlag(_mpv, "pause", !autoPlay);
                int rc = MpvNative.Command(_mpv, "loadfile", trimmedSource, "replace");
                if (rc < 0)
                {
                    loadError = $"loadfile failed: {MpvNative.GetErrorString(rc)}";
                }
                else if (isRemote)
                {
                    ScheduleStartupDeadline(gen);
                }
            }
        }

        if (aborted || loadError is not null)
        {
            UpdateState(s => CloneWith(s, isLoaded: false, isPlaying: false, isPaused: true, position: 0, duration: 0, source: string.Empty, title: string.Empty, isBuffering: false, bufferPercent: 0, cacheSpeedBps: 0));
            if (loadError is not null)
            {
                PlaybackError?.Invoke(this, loadError);
            }
            return false;
        }
        return true;
    }

    public void Play()
    {
        MpvStateSnapshot snap = State;
        if (!snap.IsLoaded && !string.IsNullOrWhiteSpace(snap.CurrentSource))
        {
            _ = Load(snap.CurrentSource!, autoPlay: true);
            return;
        }
        SetPaused(false);
    }

    public void Pause()
    {
        SetPaused(true);
    }

    public void TogglePause()
    {
        SetPaused(!State.IsPaused);
    }

    public void SetPaused(bool paused)
    {
        lock (_handleLock)
        {
            if (_mpv == IntPtr.Zero || _disposed)
            {
                return;
            }
            MpvNative.SetPropertyFlag(_mpv, "pause", paused);
        }
        UpdateState(s => CloneWith(s, isPaused: paused, isPlaying: s.IsLoaded && !paused));
        if (!paused)
        {
            RestoreVideoTrackIfNeeded(forceRedrawOnResume: true);
        }
    }

    private void RestoreVideoTrackIfNeeded(bool forceRedrawOnResume = false)
    {
        if (_mode != MpvRenderMode.Video || _disposed)
        {
            return;
        }
        if (forceRedrawOnResume && _renderCtx != IntPtr.Zero)
        {
            Interlocked.Exchange(ref _forceGpuRedraw, 1);
            SafeSetRenderSignal();
        }

        MpvStateSnapshot snap = State;
        lock (_handleLock)
        {
            if (_mpv == IntPtr.Zero || _disposed || _renderCtx == IntPtr.Zero || _isRestoringVideoOutput)
            {
                return;
            }
            long currentVid = MpvNative.TryGetPropertyInt64(_mpv, "vid", out long vid) ? vid : 0;
            bool voConfigured = MpvNative.TryGetPropertyFlag(_mpv, "vo-configured", out bool vo) && vo;
            if (!VideoOutputRecoveryPolicy.ShouldRecover(
                isVideoMode: _mode == MpvRenderMode.Video,
                isLoaded: snap.IsLoaded,
                isPaused: snap.IsPaused,
                hasRenderContext: _renderCtx != IntPtr.Zero,
                currentVid: currentVid,
                voConfigured: voConfigured,
                attemptsUsed: _videoRestoreAttempts))
            {
                return;
            }

            _videoRestoreAttempts++;
            _isRestoringVideoOutput = true;
            try
            {
                Interlocked.Exchange(ref _forceGpuRedraw, 1);
                _ = MpvNative.SetPropertyString(_mpv, "vid", "no");
                _ = MpvNative.SetPropertyString(_mpv, "vid", "auto");
                SafeSetRenderSignal();
            }
            finally
            {
                _isRestoringVideoOutput = false;
            }
        }
    }

    public void Stop()
    {
        lock (_handleLock)
        {
            if (_mpv == IntPtr.Zero || _disposed)
            {
                return;
            }
            Interlocked.Increment(ref _loadGeneration);
            CancelStartupDeadline();
            _hasObservedBufferState = false;
            _suppressEofAutoNext = true;
            MpvNative.Command(_mpv, "stop");
        }
        BandwidthMemory.Flush();
        UpdateState(s => CloneWith(s, isLoaded: false, isPlaying: false, isPaused: true, position: 0, isBuffering: false, bufferPercent: 0, cacheSpeedBps: 0));
    }

    private void CancelStartupDeadline()
    {
        CancellationTokenSource? cts;
        lock (_deadlineLock)
        {
            cts = _startupDeadlineCts;
            _startupDeadlineCts = null;
        }
        if (cts is not null)
        {
            try { cts.Cancel(); } catch { }
            cts.Dispose();
        }
    }

    private void ScheduleStartupDeadline(long generation)
    {
        var cts = new CancellationTokenSource();
        CancellationToken token = cts.Token;
        CancellationTokenSource? prev;
        lock (_deadlineLock)
        {
            prev = _startupDeadlineCts;
            _startupDeadlineCts = cts;
        }
        if (prev is not null)
        {
            try { prev.Cancel(); } catch { }
            prev.Dispose();
        }
        _ = Task.Delay(TimeSpan.FromSeconds(StreamStartupPolicy.StartupWaitCapSeconds), token)
            .ContinueWith(
                _ => ReleaseStartupBufferWait(generation),
                token,
                TaskContinuationOptions.OnlyOnRanToCompletion,
                TaskScheduler.Default);
    }

    private void ReleaseStartupBufferWait(long generation)
    {
        lock (_handleLock)
        {
            if (_mpv == IntPtr.Zero || _disposed || Volatile.Read(ref _loadGeneration) != generation || _startupWaitReleased)
            {
                return;
            }
            var snap = State;
            if (!StreamStartupPolicy.ShouldReleaseStartupBufferWait(
                StreamStartupPolicy.StartupWaitCapSeconds,
                StreamStartupPolicy.IsRemoteHttpUri(snap.CurrentSource),
                Volatile.Read(ref _hasRenderedFrameForLoad) != 0,
                snap.IsBuffering,
                _startupWaitReleased))
            {
                return;
            }
            _startupWaitReleased = true;
            CancelStartupDeadline();
            foreach (var (propName, propVal) in StreamStartupPolicy.StartupDeadlineReleaseProperties)
            {
                _ = MpvNative.SetPropertyString(_mpv, propName, propVal);
            }
        }
    }

    public bool Seek(double seconds)
    {
        if (!double.IsFinite(seconds) || !State.IsLoaded)
        {
            return false;
        }
        double target = Math.Max(0, seconds);
        int rc;
        lock (_handleLock)
        {
            if (_mpv == IntPtr.Zero || _disposed)
            {
                return false;
            }
            rc = MpvNative.Command(_mpv, "seek", target.ToString("0.###", System.Globalization.CultureInfo.InvariantCulture), "absolute");
        }
        if (rc < 0)
        {
            return false;
        }
        UpdateState(s => CloneWith(s, position: target));
        return true;
    }

    public void SeekRelative(double deltaSeconds)
    {
        if (!double.IsFinite(deltaSeconds))
        {
            return;
        }
        lock (_handleLock)
        {
            if (_mpv == IntPtr.Zero || _disposed)
            {
                return;
            }
            MpvNative.Command(_mpv, "seek", deltaSeconds.ToString("0.###", System.Globalization.CultureInfo.InvariantCulture), "relative");
        }
    }

    public void SetVolume(double percent)
    {
        double clamped = double.IsFinite(percent) ? Math.Clamp(percent, 0.0, 200.0) : 100.0;
        lock (_handleLock)
        {
            if (_mpv != IntPtr.Zero && !_disposed)
            {
                MpvNative.SetPropertyDouble(_mpv, "volume", clamped);
            }
        }
        UpdateState(s => CloneWith(s, volume: clamped));
    }

    public void SetMuted(bool muted)
    {
        lock (_handleLock)
        {
            if (_mpv != IntPtr.Zero && !_disposed)
            {
                MpvNative.SetPropertyFlag(_mpv, "mute", muted);
            }
        }
        UpdateState(s => CloneWith(s, isMuted: muted));
    }

    public void SetSpeed(double speed)
    {
        double clamped = ClampSpeed(speed);
        lock (_handleLock)
        {
            if (_mpv != IntPtr.Zero && !_disposed)
            {
                MpvNative.SetPropertyDouble(_mpv, "speed", clamped);
            }
        }
        UpdateState(s => CloneWith(s, speed: clamped));
    }

    public void SetLoop(bool loop)
    {
        lock (_handleLock)
        {
            if (_mpv != IntPtr.Zero && !_disposed)
            {
                MpvNative.SetPropertyString(_mpv, "loop-file", loop ? "inf" : "no");
            }
        }
        UpdateState(s => CloneWith(s, isLooping: loop));
    }

    public IReadOnlyList<MediaTrackInfo> GetTracks()
    {
        string? json;
        lock (_handleLock)
        {
            if (_mpv == IntPtr.Zero || _disposed)
            {
                return [];
            }
            json = MpvNative.GetPropertyString(_mpv, "track-list");
        }

        if (string.IsNullOrWhiteSpace(json))
        {
            return [];
        }

        try
        {
            return JsonSerializer.Deserialize<List<MediaTrackInfo>>(json, JsonOptions) ?? [];
        }
        catch
        {
            return [];
        }
    }

    public void SetAudioTrack(int trackId)
    {
        lock (_handleLock)
        {
            if (_mpv == IntPtr.Zero || _disposed)
            {
                return;
            }
            MpvNative.SetPropertyString(_mpv, "aid", trackId <= 0 ? "no" : trackId.ToString());
        }
    }

    public void SetSubtitleTrack(int trackId, bool renderNative = false)
    {
        lock (_handleLock)
        {
            if (_mpv == IntPtr.Zero || _disposed)
            {
                return;
            }
            MpvNative.SetPropertyString(_mpv, "sid", trackId <= 0 ? "no" : trackId.ToString());
            MpvNative.SetPropertyString(_mpv, "sub-visibility", renderNative && trackId > 0 ? "yes" : "no");
        }
    }

    public void SetAudioFilterChain(string? af)
    {
        lock (_handleLock)
        {
            if (_mpv == IntPtr.Zero || _disposed) return;
            MpvNative.SetPropertyString(_mpv, "af", string.IsNullOrWhiteSpace(af) ? string.Empty : af);
        }
    }

    public void SetAudioDelay(double seconds)
    {
        if (!double.IsFinite(seconds)) return;
        double clamped = Math.Clamp(seconds, MinAudioDelaySeconds, MaxAudioDelaySeconds);
        lock (_handleLock)
        {
            if (_mpv == IntPtr.Zero || _disposed) return;
            MpvNative.SetPropertyDouble(_mpv, "audio-delay", clamped);
        }
    }

    public void SetAbLoop(double? aSeconds, double? bSeconds)
    {
        lock (_handleLock)
        {
            if (_mpv == IntPtr.Zero || _disposed) return;
            MpvNative.SetPropertyString(
                _mpv,
                "ab-loop-a",
                aSeconds is >= 0 && double.IsFinite(aSeconds.Value)
                    ? aSeconds.Value.ToString("0.###", System.Globalization.CultureInfo.InvariantCulture)
                    : "no");
            MpvNative.SetPropertyString(
                _mpv,
                "ab-loop-b",
                bSeconds is >= 0 && double.IsFinite(bSeconds.Value)
                    ? bSeconds.Value.ToString("0.###", System.Globalization.CultureInfo.InvariantCulture)
                    : "no");
        }
    }

    public event EventHandler<AudioDeviceChangeEvent>? AudioDevicesChanged;

    public IReadOnlyList<(string Name, string Description)> CachedAudioDevices { get; private set; } = [];

    public IReadOnlyList<(string Name, string Description)> RefreshAudioDevices()
    {
        var devices = GetAudioDevices();
        CachedAudioDevices = devices;
        return devices;
    }

    public void NotifyAudioDevicesChanged(AudioDeviceChangeEvent ev)
    {
        _ = RefreshAudioDevices();
        AudioDevicesChanged?.Invoke(this, ev);
    }

    public IReadOnlyList<(string Name, string Description)> GetAudioDevices()
    {
        string? json;
        lock (_handleLock)
        {
            if (_mpv == IntPtr.Zero || _disposed) return [];
            json = MpvNative.GetPropertyString(_mpv, "audio-device-list");
        }
        if (string.IsNullOrWhiteSpace(json)) return [];
        try
        {
            using var doc = JsonDocument.Parse(json);
            var list = new List<(string, string)>();
            foreach (var el in doc.RootElement.EnumerateArray())
            {
                string name = el.TryGetProperty("name", out var n) ? n.GetString() ?? string.Empty : string.Empty;
                string desc = el.TryGetProperty("description", out var d) ? d.GetString() ?? name : name;
                if (!string.IsNullOrWhiteSpace(name))
                {
                    list.Add((name, desc));
                }
            }
            return list;
        }
        catch
        {
            return [];
        }
    }

    public void SetAudioDevice(string deviceName)
    {
        string normalized = string.IsNullOrWhiteSpace(deviceName) ? "auto" : deviceName.Trim();
        _activeAudioDevice = normalized;
        lock (_handleLock)
        {
            if (_mpv == IntPtr.Zero || _disposed) return;
            MpvNative.SetPropertyString(_mpv, "audio-device", normalized);
        }
    }

    public void SetVideoAspectOverride(string? aspect)
    {
        lock (_handleLock)
        {
            if (_mpv == IntPtr.Zero || _disposed) return;
            string value = string.IsNullOrWhiteSpace(aspect) || aspect == "auto" ? "-1" : aspect;
            MpvNative.SetPropertyString(_mpv, "video-aspect-override", value);
        }
    }

    public void SetVideoZoom(double zoom)
    {
        if (!double.IsFinite(zoom)) return;
        double clamped = Math.Clamp(zoom, -1.0, 2.0);
        lock (_handleLock)
        {
            if (_mpv == IntPtr.Zero || _disposed) return;
            MpvNative.SetPropertyDouble(_mpv, "video-zoom", clamped);
        }
    }

    public void SetVideoTransform(int rotateDegrees, bool flipH, bool flipV)
    {
        int rot = ((rotateDegrees % 360) + 360) % 360;
        lock (_handleLock)
        {
            if (_mpv == IntPtr.Zero || _disposed) return;
            MpvNative.SetPropertyString(_mpv, "video-rotate", rot.ToString(System.Globalization.CultureInfo.InvariantCulture));
            var vf = new List<string>();
            if (flipH) vf.Add("hflip");
            if (flipV) vf.Add("vflip");
            MpvNative.SetPropertyString(_mpv, "vf", string.Join(",", vf));
        }
    }

    public IReadOnlyList<(string Title, double TimeSeconds)> GetChapters()
    {
        string? json;
        lock (_handleLock)
        {
            if (_mpv == IntPtr.Zero || _disposed) return [];
            json = MpvNative.GetPropertyString(_mpv, "chapter-list");
        }
        if (string.IsNullOrWhiteSpace(json)) return [];
        try
        {
            using var doc = JsonDocument.Parse(json);
            var list = new List<(string, double)>();
            int idx = 1;
            foreach (var el in doc.RootElement.EnumerateArray())
            {
                double t = el.TryGetProperty("time", out var tv) && tv.TryGetDouble(out double d) ? Math.Max(0, d) : 0;
                string title = el.TryGetProperty("title", out var tt) && !string.IsNullOrWhiteSpace(tt.GetString())
                    ? tt.GetString()!
                    : $"Chapter {idx}";
                list.Add((title, t));
                idx++;
            }
            return list;
        }
        catch
        {
            return [];
        }
    }

    public bool CaptureScreenshot(string outputPath, out string? error, bool includeSubtitles = false)
    {
        error = null;
        if (string.IsNullOrWhiteSpace(outputPath))
        {
            error = "Invalid output screenshot path.";
            return false;
        }
        lock (_handleLock)
        {
            if (_mpv == IntPtr.Zero || _disposed)
            {
                error = "libmpv is not initialized.";
                return false;
            }
            string? dir = Path.GetDirectoryName(outputPath);
            if (!string.IsNullOrEmpty(dir))
            {
                Directory.CreateDirectory(dir);
            }
            string mode = includeSubtitles ? "subtitles" : "video";
            int rc = MpvNative.Command(_mpv, "screenshot-to-file", Path.GetFullPath(outputPath), mode);
            if (rc < 0)
            {
                error = $"screenshot-to-file failed: {MpvNative.GetErrorString(rc)}";
                return false;
            }
            return true;
        }
    }

    private void RenderLoop()
    {
        var gpu = _gpuRenderer;
        if (gpu is not null)
        {
            RunD3D11RenderLoop(gpu);
            return;
        }
        RunSoftwareRenderLoop();
    }

    private void RunD3D11RenderLoop(D3D11GpuRenderer gpu)
    {
        int skipFlag = 1;
        IntPtr skipParamsPtr = Marshal.AllocHGlobal(Marshal.SizeOf<MpvNative.MpvRenderParam>() * 2);
        IntPtr fboPtr = Marshal.AllocHGlobal(Marshal.SizeOf<MpvNative.MpvD3D11Fbo>());
        IntPtr renderParamsPtr = Marshal.AllocHGlobal(Marshal.SizeOf<MpvNative.MpvRenderParam>() * 2);
        IntPtr skipFlagPtr = Marshal.AllocHGlobal(sizeof(int));

        try
        {
            Marshal.WriteInt32(skipFlagPtr, skipFlag);
            MpvNative.MpvRenderParam* skipParams = (MpvNative.MpvRenderParam*)skipParamsPtr;
            skipParams[0] = new MpvNative.MpvRenderParam
            {
                Type = MpvNative.MpvRenderParamSkipRendering,
                Data = skipFlagPtr,
            };
            skipParams[1] = new MpvNative.MpvRenderParam
            {
                Type = MpvNative.MpvRenderParamInvalid,
                Data = IntPtr.Zero,
            };

            MpvNative.MpvRenderParam* renderParams = (MpvNative.MpvRenderParam*)renderParamsPtr;
            renderParams[0] = new MpvNative.MpvRenderParam
            {
                Type = MpvNative.MpvRenderParamD3D11Fbo,
                Data = fboPtr,
            };
            renderParams[1] = new MpvNative.MpvRenderParam
            {
                Type = MpvNative.MpvRenderParamInvalid,
                Data = IntPtr.Zero,
            };

            while (!_stopping)
            {
                _renderSignal.WaitOne(100);
                if (_stopping)
                {
                    break;
                }

                IntPtr renderCtx = _renderCtx;
                if (renderCtx == IntPtr.Zero)
                {
                    continue;
                }

                ulong flags = MpvNative.mpv_render_context_update(renderCtx);
                bool attached = gpu.IsSwapChainAttached;
                if (!attached)
                {
                    if (D3D11GpuRenderer.ShouldSkipUnattachedFrame(flags, attached))
                    {
                        _ = MpvNative.mpv_render_context_render(renderCtx, skipParamsPtr);
                    }
                    continue;
                }

                bool forceRedraw = Interlocked.Exchange(ref _forceGpuRedraw, 0) != 0;
                if (!D3D11GpuRenderer.ShouldRenderGpuFrame(flags, forceRedraw, attached))
                {
                    continue;
                }

                bool ok = gpu.RenderFrame(backBufferTex =>
                {
                    Marshal.WriteIntPtr(fboPtr, backBufferTex);
                    return MpvNative.mpv_render_context_render(renderCtx, renderParamsPtr);
                }, out _, out int presentHr);

                if (!ok && forceRedraw && !gpu.IsDeviceLost)
                {
                    // Re-arm redraw if a transient resize/attach race prevented presenting the forced repaint.
                    Interlocked.Exchange(ref _forceGpuRedraw, 1);
                }

                bool hasNewFrame = (flags & MpvNative.MpvRenderUpdateFrame) != 0;
                if (ok)
                {
                    bool firstFrameForLoad = false;
                    if (hasNewFrame && State.IsLoaded && Interlocked.Exchange(ref _hasRenderedFrameForLoad, 1) == 0)
                    {
                        firstFrameForLoad = true;
                        if (!State.IsBuffering)
                        {
                            CancelStartupDeadline();
                        }
                    }
                    long count = gpu.RenderedFrameCount;
                    if (firstFrameForLoad || count == 1 || count % 30 == 0)
                    {
                        RenderTelemetryChanged?.Invoke(this, EventArgs.Empty);
                    }
                }
                else if (gpu.IsDeviceLost && !_reportedDeviceLost)
                {
                    _reportedDeviceLost = true;
                    PlaybackError?.Invoke(this, $"Direct3D 11 device lost (HRESULT 0x{presentHr:X8}). Reopen playback to recover.");
                    break;
                }
            }
        }
        finally
        {
            Marshal.FreeHGlobal(skipFlagPtr);
            Marshal.FreeHGlobal(renderParamsPtr);
            Marshal.FreeHGlobal(fboPtr);
            Marshal.FreeHGlobal(skipParamsPtr);
            OnWorkerExited();
        }
    }

    private void RunSoftwareRenderLoop()
    {
        IntPtr fmtPtr = Marshal.StringToCoTaskMemUTF8("bgr0");
        int* sizeArr = stackalloc int[2];
        MpvNative.MpvRenderParam* renderParams = stackalloc MpvNative.MpvRenderParam[5];
        try
        {
            while (!_stopping)
            {
                _renderSignal.WaitOne(100);
                if (_stopping)
                {
                    break;
                }

                IntPtr renderCtx = _renderCtx;
                if (renderCtx == IntPtr.Zero)
                {
                    continue;
                }

                ulong flags = MpvNative.mpv_render_context_update(renderCtx);
                if ((flags & MpvNative.MpvRenderUpdateFrame) == 0)
                {
                    continue;
                }

                int w = Volatile.Read(ref _targetWidth);
                int h = Volatile.Read(ref _targetHeight);
                if (w <= 0 || h <= 0)
                {
                    continue;
                }

                // 64-byte aligned stride for fast SIMD scaling inside libmpv.
                int stride = (w * 4 + 63) & ~63;
                nuint neededBytes = (nuint)(stride * h);
                if (_alignedSurface == null || _alignedCapacity < neededBytes)
                {
                    if (_alignedSurface != null)
                    {
                        NativeMemory.AlignedFree(_alignedSurface);
                    }
                    _alignedSurface = (byte*)NativeMemory.AlignedAlloc(neededBytes, 64);
                    _alignedCapacity = neededBytes;
                }

                sizeArr[0] = w;
                sizeArr[1] = h;
                nuint strideVal = (nuint)stride;

                renderParams[0] = new MpvNative.MpvRenderParam { Type = MpvNative.MpvRenderParamSwSize, Data = (IntPtr)sizeArr };
                renderParams[1] = new MpvNative.MpvRenderParam { Type = MpvNative.MpvRenderParamSwFormat, Data = fmtPtr };
                renderParams[2] = new MpvNative.MpvRenderParam { Type = MpvNative.MpvRenderParamSwStride, Data = (IntPtr)(&strideVal) };
                renderParams[3] = new MpvNative.MpvRenderParam { Type = MpvNative.MpvRenderParamSwPointer, Data = (IntPtr)_alignedSurface };
                renderParams[4] = new MpvNative.MpvRenderParam { Type = MpvNative.MpvRenderParamInvalid, Data = IntPtr.Zero };

                int rc = MpvNative.mpv_render_context_render(renderCtx, (IntPtr)renderParams);
                if (rc < 0)
                {
                    continue;
                }

                int compactStride = w * 4;
                int totalCompact = compactStride * h;
                if (_frameWriteBuffer.Length != totalCompact)
                {
                    _frameWriteBuffer = new byte[totalCompact];
                }
                fixed (byte* dstBase = _frameWriteBuffer)
                {
                    for (int y = 0; y < h; y++)
                    {
                        byte* srcRow = _alignedSurface + (y * stride);
                        byte* dstRow = dstBase + (y * compactStride);
                        Buffer.MemoryCopy(srcRow, dstRow, compactStride, compactStride);
                        // Stamp opaque alpha=0xFF because bgr0 leaves byte 3 uninitialized.
                        for (int x = 3; x < compactStride; x += 4)
                        {
                            dstRow[x] = 0xFF;
                        }
                    }
                }
                lock (_frameLock)
                {
                    (_frameReadyBuffer, _frameWriteBuffer) = (_frameWriteBuffer, _frameReadyBuffer);
                    _latestFrameWidth = w;
                    _latestFrameHeight = h;
                    _latestFrameStride = compactStride;
                    _hasPendingFrame = true;
                }

                bool firstFrameForLoad = false;
                if (State.IsLoaded && Interlocked.Exchange(ref _hasRenderedFrameForLoad, 1) == 0)
                {
                    firstFrameForLoad = true;
                    if (!State.IsBuffering)
                    {
                        CancelStartupDeadline();
                    }
                }
                long swCount = Interlocked.Increment(ref _swFrameCount);
                if (firstFrameForLoad || swCount == 1 || swCount % 30 == 0)
                {
                    RenderTelemetryChanged?.Invoke(this, EventArgs.Empty);
                }
                FrameAvailable?.Invoke(this, EventArgs.Empty);
            }
        }
        finally
        {
            Marshal.FreeCoTaskMem(fmtPtr);
            if (_alignedSurface != null)
            {
                NativeMemory.AlignedFree(_alignedSurface);
                _alignedSurface = null;
                _alignedCapacity = 0;
            }
            OnWorkerExited();
        }
    }

    private void EventLoop()
    {
        try
        {
            while (!_stopping)
            {
                IntPtr mpv = _mpv;
                if (mpv == IntPtr.Zero)
                {
                    break;
                }

                IntPtr evPtr = MpvNative.mpv_wait_event(mpv, 0.25);
                if (evPtr == IntPtr.Zero)
                {
                    continue;
                }

                var ev = Marshal.PtrToStructure<MpvNative.MpvEvent>(evPtr);
                switch (ev.EventId)
                {
                    case MpvNative.MpvEventNone:
                        continue;
                    case MpvNative.MpvEventShutdown:
                        return;
                    case MpvNative.MpvEventFileLoaded:
                        RefreshTrackCodecs(mpv);
                        TracksChanged?.Invoke(this, EventArgs.Empty);
                        FileLoaded?.Invoke(this, State.CurrentSource ?? string.Empty);
                        break;
                    case MpvNative.MpvEventVideoReconfig:
                        RefreshTrackCodecs(mpv);
                        break;
                    case MpvNative.MpvEventEndFile:
                        if (ev.Data != IntPtr.Zero)
                        {
                            var end = Marshal.PtrToStructure<MpvNative.MpvEventEndFileData>(ev.Data);
                            if (end.Reason == MpvNative.MpvEndFileReasonError)
                            {
                                string errMsg = MpvNative.GetErrorString(end.Error);
                                CancelStartupDeadline();
                                _hasObservedBufferState = false;
                                BandwidthMemory.Flush();
                                UpdateState(s => CloneWith(s, isLoaded: false, isPlaying: false, isPaused: true, position: 0, isBuffering: false, bufferPercent: 0, cacheSpeedBps: 0));
                                PlaybackError?.Invoke(this, $"Playback error: {errMsg}");
                            }
                            else if (end.Reason == MpvNative.MpvEndFileReasonEof && !_suppressEofAutoNext)
                            {
                                string finishedSrc = State.CurrentSource ?? string.Empty;
                                CancelStartupDeadline();
                                _hasObservedBufferState = false;
                                BandwidthMemory.Flush();
                                UpdateState(s => CloneWith(s, isLoaded: false, isPlaying: false, isPaused: true, position: 0, isBuffering: false, bufferPercent: 0, cacheSpeedBps: 0));
                                EndOfFileReached?.Invoke(this, finishedSrc);
                            }
                        }
                        break;
                    case MpvNative.MpvEventPropertyChange:
                        HandlePropertyChange(ev);
                        break;
                }
            }
        }
        finally
        {
            OnWorkerExited();
        }
    }

    private void OnWorkerExited()
    {
        if (Interlocked.Decrement(ref _activeWorkers) == 0 && _deferredTerminate)
        {
            FreeNativeHandlesAndSignal();
        }
    }

    private void RefreshTrackCodecs(IntPtr mpv)
    {
        string? vcodec = MpvNative.GetPropertyString(mpv, "video-codec");
        string? acodec = MpvNative.GetPropertyString(mpv, "audio-codec-name");
        string? hwdec = MpvNative.GetPropertyString(mpv, "hwdec-current");
        UpdateState(s => CloneWith(
            s,
            videoCodec: vcodec ?? s.VideoCodec,
            audioCodec: acodec ?? s.AudioCodec,
            hwdec: string.IsNullOrWhiteSpace(hwdec) ? "sw" : hwdec));
    }

    private void HandlePropertyChange(MpvNative.MpvEvent ev)
    {
        if (ev.Data == IntPtr.Zero)
        {
            return;
        }
        var prop = Marshal.PtrToStructure<MpvNative.MpvEventProperty>(ev.Data);
        if (prop.Data == IntPtr.Zero || prop.Format == MpvNative.MpvFormatNone)
        {
            return;
        }

        switch (ev.ReplyUserdata)
        {
            case ObsPause when prop.Format == MpvNative.MpvFormatFlag:
                bool paused = Marshal.ReadInt32(prop.Data) != 0;
                bool wasPaused = State.IsPaused;
                UpdateState(s => CloneWith(s, isPaused: paused, isPlaying: s.IsLoaded && !paused));
                if (wasPaused && !paused)
                {
                    RestoreVideoTrackIfNeeded(forceRedrawOnResume: true);
                }
                break;
            case ObsTimePos when prop.Format == MpvNative.MpvFormatDouble:
                double pos = *(double*)prop.Data;
                if (double.IsFinite(pos))
                {
                    UpdateState(s => CloneWith(s, position: Math.Max(0, pos)));
                }
                break;
            case ObsDuration when prop.Format == MpvNative.MpvFormatDouble:
                double dur = *(double*)prop.Data;
                if (double.IsFinite(dur))
                {
                    UpdateState(s => CloneWith(s, duration: Math.Max(0, dur)));
                }
                break;
            case ObsWidth when prop.Format == MpvNative.MpvFormatInt64:
                int width = (int)Math.Max(0, *(long*)prop.Data);
                UpdateState(s => CloneWith(s, videoWidth: width));
                break;
            case ObsHeight when prop.Format == MpvNative.MpvFormatInt64:
                int height = (int)Math.Max(0, *(long*)prop.Data);
                UpdateState(s => CloneWith(s, videoHeight: height));
                break;
            case ObsHwdec when prop.Format == MpvNative.MpvFormatString:
                IntPtr strPtr = Marshal.ReadIntPtr(prop.Data);
                string hw = strPtr != IntPtr.Zero ? (Marshal.PtrToStringUTF8(strPtr) ?? "sw") : "sw";
                UpdateState(s => CloneWith(s, hwdec: string.IsNullOrWhiteSpace(hw) || hw == "no" ? "sw" : hw));
                break;
            case ObsTitle when prop.Format == MpvNative.MpvFormatString:
                IntPtr tPtr = Marshal.ReadIntPtr(prop.Data);
                string title = tPtr != IntPtr.Zero ? (Marshal.PtrToStringUTF8(tPtr) ?? string.Empty) : string.Empty;
                if (!string.IsNullOrWhiteSpace(title))
                {
                    UpdateState(s => CloneWith(s, title: title));
                }
                break;
            case ObsPausedForCache when prop.Format == MpvNative.MpvFormatFlag:
                if (StreamStartupPolicy.IsRemoteHttpUri(State.CurrentSource))
                {
                    bool buffering = Marshal.ReadInt32(prop.Data) != 0;
                    if (!buffering && Volatile.Read(ref _hasRenderedFrameForLoad) != 0)
                    {
                        CancelStartupDeadline();
                    }
                    UpdateState(s => CloneWith(s, isBuffering: buffering, bufferPercent: buffering ? s.BufferPercent : 0));
                }
                break;
            case ObsCacheBufferingState when prop.Format == MpvNative.MpvFormatInt64:
                if (StreamStartupPolicy.IsRemoteHttpUri(State.CurrentSource))
                {
                    _hasObservedBufferState = true;
                    int pct = (int)Math.Clamp(*(long*)prop.Data, 0, 100);
                    UpdateState(s => CloneWith(s, bufferPercent: pct));
                }
                break;
            case ObsCacheSpeed when prop.Format == MpvNative.MpvFormatInt64:
                if (StreamStartupPolicy.IsRemoteHttpUri(State.CurrentSource))
                {
                    double bytesPerSec = *(long*)prop.Data;
                    double bps = bytesPerSec * 8.0;
                    var snap = State;
                    if (StreamStartupPolicy.ShouldRecordCacheSpeedSample(snap.IsBuffering, _hasObservedBufferState, snap.BufferPercent, bps))
                    {
                        string? host = StreamStartupPolicy.ExtractHost(snap.CurrentSource);
                        BandwidthMemory.RecordSample(host, bps, isPrivate: _isPrivateSession);
                        UpdateState(s => CloneWith(s, cacheSpeedBps: bps));
                    }
                }
                break;
        }
    }

    private void UpdateState(Func<MpvStateSnapshot, MpvStateSnapshot> transform)
    {
        MpvStateSnapshot next;
        lock (_stateLock)
        {
            next = transform(_state);
            _state = next;
        }
        StateChanged?.Invoke(this, next);
    }

    private static MpvStateSnapshot CloneWith(
        MpvStateSnapshot s,
        bool? isLoaded = null,
        bool? isPlaying = null,
        bool? isPaused = null,
        double? position = null,
        double? duration = null,
        double? volume = null,
        double? speed = null,
        bool? isMuted = null,
        bool? isLooping = null,
        int? videoWidth = null,
        int? videoHeight = null,
        string? hwdec = null,
        string? videoCodec = null,
        string? audioCodec = null,
        string? title = null,
        string? source = null,
        bool? isBuffering = null,
        int? bufferPercent = null,
        double? cacheSpeedBps = null) => new()
        {
            IsLoaded = isLoaded ?? s.IsLoaded,
            IsPlaying = isPlaying ?? s.IsPlaying,
            IsPaused = isPaused ?? s.IsPaused,
            PositionSeconds = position ?? s.PositionSeconds,
            DurationSeconds = duration ?? s.DurationSeconds,
            VolumePercent = volume ?? s.VolumePercent,
            Speed = speed ?? s.Speed,
            IsMuted = isMuted ?? s.IsMuted,
            IsLooping = isLooping ?? s.IsLooping,
            VideoWidth = videoWidth ?? s.VideoWidth,
            VideoHeight = videoHeight ?? s.VideoHeight,
            HwdecCurrent = hwdec ?? s.HwdecCurrent,
            VideoCodec = videoCodec ?? s.VideoCodec,
            AudioCodec = audioCodec ?? s.AudioCodec,
            MediaTitle = title ?? s.MediaTitle,
            CurrentSource = source ?? s.CurrentSource,
            IsBuffering = isBuffering ?? s.IsBuffering,
            BufferPercent = bufferPercent ?? s.BufferPercent,
            CacheSpeedBps = cacheSpeedBps ?? s.CacheSpeedBps,
        };

    private void FreeNativeHandlesAndSignal()
    {
        if (Interlocked.Exchange(ref _nativeFreed, 1) != 0)
        {
            return;
        }
        lock (_handleLock)
        {
            if (_renderCtx != IntPtr.Zero)
            {
                MpvNative.mpv_render_context_free(_renderCtx);
                _renderCtx = IntPtr.Zero;
            }
            if (_mpv != IntPtr.Zero)
            {
                MpvNative.mpv_terminate_destroy(_mpv);
                _mpv = IntPtr.Zero;
            }
            // Per render_d3d11.h, release the D3D11 device strictly after mpv_render_context_free & mpv_terminate_destroy.
            _gpuRenderer?.Dispose();
            _gpuRenderer = null;
        }
        if (Interlocked.Exchange(ref _signalDisposed, 1) == 0)
        {
            _renderSignal.Dispose();
        }
    }

    private void ShutdownNative()
    {
        _stopping = true;
        Interlocked.Increment(ref _loadGeneration);
        CancelStartupDeadline();
        BandwidthMemory.Flush();
        SafeSetRenderSignal();

        // Stop playback immediately before waiting on worker threads.
        lock (_handleLock)
        {
            if (_mpv != IntPtr.Zero)
            {
                try
                {
                    _suppressEofAutoNext = true;
                    MpvNative.Command(_mpv, "stop");
                }
                catch { }
                try
                {
                    MpvNative.mpv_wakeup(_mpv);
                }
                catch { }
            }
        }

        bool renderExited = _renderThread is null || _renderThread.Join(TimeSpan.FromSeconds(2));
        bool eventExited = _eventThread is null || _eventThread.Join(TimeSpan.FromSeconds(2));
        if (renderExited)
        {
            _renderThread = null;
        }
        if (eventExited)
        {
            _eventThread = null;
        }

        if (renderExited && eventExited && Volatile.Read(ref _activeWorkers) == 0)
        {
            FreeNativeHandlesAndSignal();
            return;
        }

        // Defer native free onto the last exiting worker so handles are never leaked or freed while in use.
        _deferredTerminate = true;
        if (Volatile.Read(ref _activeWorkers) == 0)
        {
            FreeNativeHandlesAndSignal();
        }
        else
        {
            System.Diagnostics.Debug.WriteLine(
                $"MpvPlayerService teardown deferred native free until workers exit (renderExited={renderExited}, eventExited={eventExited}).");
        }
    }

    public void Dispose()
    {
        if (_disposed)
        {
            return;
        }
        _disposed = true;
        ShutdownNative();
    }
}
