using System.Runtime.InteropServices;
using System.Text.Json;
using Scena.Windows.Models;

namespace Scena.Windows.Services;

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
}

/// <summary>
/// Real libmpv-2.dll media player engine supporting hardware-decoded Video output
/// (vo=libmpv SW render -> BGRA frame stream for pure WinUI 3 composition with zero HWND airspace bugs)
/// and lightweight AudioOnly output for Podcasts.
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

    private readonly object _handleLock = new();
    private readonly object _stateLock = new();
    private readonly object _frameLock = new();
    private readonly MpvRenderMode _mode;
    private readonly AutoResetEvent _renderSignal = new(false);
    private readonly MpvNative.MpvRenderUpdateFn _renderUpdateCallback;

    private IntPtr _mpv;
    private IntPtr _renderCtx;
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

    private MpvStateSnapshot _state = new();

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
        MpvNative.SetOptionString(_mpv, "volume-max", "150");
        MpvNative.SetOptionString(_mpv, "video-timing-offset", "0");

        if (_mode == MpvRenderMode.AudioOnly)
        {
            MpvNative.SetOptionString(_mpv, "vid", "no");
            MpvNative.SetOptionString(_mpv, "vo", "null");
            MpvNative.SetOptionString(_mpv, "audio-display", "no");
        }
        else
        {
            // d3d11va-copy uses hardware decode on Windows 11 with automatic software fallback if unsupported.
            MpvNative.SetOptionString(_mpv, "vo", "libmpv");
            MpvNative.SetOptionString(_mpv, "hwdec", "d3d11va-copy");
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

        if (_mode == MpvRenderMode.AudioOnly)
        {
            ActiveRenderBackend = "audio-only";
            RenderFallbackReason = null;
        }
        else
        {
            // Probe ANGLE honestly; never falsely claim GPU SwapChainPanel rendering when libEGL/libGLESv2
            // or native D3D11 mpv render context symbols are unavailable on the host.
            if (MpvNative.TryProbeAngleAvailability(out string? angleReason))
            {
                // ANGLE DLLs exist, but SwapChainPanel EGL surface creation requires host window HWND binding
                // and native render_d3d11 is absent in the staged ARM64 libmpv build; record transparently and use sw-dynamic.
                RenderFallbackReason = "ANGLE libraries detected, but SwapChainPanel EGL context binding is not active on this session; using dynamic-size software render with d3d11va-copy hardware decode.";
            }
            else
            {
                RenderFallbackReason = angleReason;
            }
            ActiveRenderBackend = "sw-dynamic";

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

            MpvNative.mpv_render_context_set_update_callback(_renderCtx, _renderUpdateCallback, IntPtr.Zero);

            _renderThread = new Thread(RenderLoop)
            {
                IsBackground = true,
                Name = "Scena.MpvRender",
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

        lock (_handleLock)
        {
            if (_mpv == IntPtr.Zero || _disposed)
            {
                return false;
            }

            _suppressEofAutoNext = false;
            MpvNative.SetPropertyFlag(_mpv, "pause", !autoPlay);
            int rc = MpvNative.Command(_mpv, "loadfile", pathOrUri.Trim(), "replace");
            if (rc < 0)
            {
                PlaybackError?.Invoke(this, $"loadfile failed: {MpvNative.GetErrorString(rc)}");
                return false;
            }
        }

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
            MediaTitle = Path.GetFileNameWithoutExtension(pathOrUri),
            CurrentSource = pathOrUri.Trim(),
        });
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
    }

    public void Stop()
    {
        lock (_handleLock)
        {
            if (_mpv == IntPtr.Zero || _disposed)
            {
                return;
            }
            _suppressEofAutoNext = true;
            MpvNative.Command(_mpv, "stop");
        }
        UpdateState(s => CloneWith(s, isLoaded: false, isPlaying: false, isPaused: true, position: 0));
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
        double clamped = double.IsFinite(percent) ? Math.Clamp(percent, 0.0, 150.0) : 100.0;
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
        double clamped = double.IsFinite(speed) ? Math.Clamp(speed, 0.5, 3.0) : 1.0;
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
        double clamped = Math.Clamp(seconds, -2.0, 2.0);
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
        lock (_handleLock)
        {
            if (_mpv == IntPtr.Zero || _disposed) return;
            MpvNative.SetPropertyString(_mpv, "audio-device", string.IsNullOrWhiteSpace(deviceName) ? "auto" : deviceName);
        }
    }

    public bool CaptureScreenshot(string outputPath, out string? error)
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
            int rc = MpvNative.Command(_mpv, "screenshot-to-file", Path.GetFullPath(outputPath), "video");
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
                                UpdateState(s => CloneWith(s, isLoaded: false, isPlaying: false, isPaused: true, position: 0));
                                PlaybackError?.Invoke(this, $"Playback error: {errMsg}");
                            }
                            else if (end.Reason == MpvNative.MpvEndFileReasonEof && !_suppressEofAutoNext)
                            {
                                string finishedSrc = State.CurrentSource ?? string.Empty;
                                UpdateState(s => CloneWith(s, isLoaded: false, isPlaying: false, isPaused: true, position: 0));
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
                UpdateState(s => CloneWith(s, isPaused: paused, isPlaying: s.IsLoaded && !paused));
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
        string? source = null) => new()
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
        }
        if (Interlocked.Exchange(ref _signalDisposed, 1) == 0)
        {
            _renderSignal.Dispose();
        }
    }

    private void ShutdownNative()
    {
        _stopping = true;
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
