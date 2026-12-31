using System.Runtime.InteropServices;

namespace Scena.Windows.Services;

public enum AudioDeviceChangeKind
{
    Added,
    Removed,
    DefaultChanged,
    StateChanged,
}

public sealed record AudioDeviceChangeEvent(
    AudioDeviceChangeKind Kind,
    string DeviceId,
    DateTimeOffset TimestampUtc,
    uint NewState = 0);

/// <summary>
/// CoreAudio <c>IMMNotificationClient</c> hot-plug monitor watching audio endpoint additions,
/// removals, state transitions, and default render device changes.
/// Debounces rapid Bluetooth/USB transitions so downstream consumers refresh once.
/// Degrades cleanly with <see cref="IsMonitoring"/> == false outside Windows or when COM is unavailable.
/// </summary>
public sealed class AudioDeviceMonitorService : IDisposable
{
    private const uint ClsCtxAll = 0x17;
    private const int EDataFlowRender = 0;
    private const int ERoleConsole = 0;
    private const int ERoleMultimedia = 1;

    private static readonly Guid ClsidMMDeviceEnumerator = new("BCDE0395-E52F-467C-8E3D-C4579291692E");
    private static readonly Guid IidIMMDeviceEnumerator = new("A95664D2-9614-4F35-A746-DE8DB63617E6");

    private const uint DeviceStateActive = 0x1;
    private const uint DeviceStateDisabled = 0x2;
    private const uint DeviceStateNotPresent = 0x4;
    private const uint DeviceStateUnplugged = 0x8;

    private readonly object _lock = new();
    private readonly int _debounceMs;
    private IMMDeviceEnumerator? _enumerator;
    private NotificationClient? _client;
    private Timer? _debounceTimer;
    private AudioDeviceChangeEvent? _pendingEvent;
    private bool _disposed;

    public bool IsMonitoring { get; private set; }
    public event EventHandler<AudioDeviceChangeEvent>? DeviceChanged;

    public AudioDeviceMonitorService(int debounceMs = 250)
    {
        _debounceMs = Math.Max(0, debounceMs);
    }

    public bool Start()
    {
        if (_disposed || IsMonitoring)
        {
            return IsMonitoring;
        }
        if (!OperatingSystem.IsWindows())
        {
            return false;
        }

        try
        {
            int hr = CoCreateInstance(
                ClsidMMDeviceEnumerator,
                IntPtr.Zero,
                ClsCtxAll,
                IidIMMDeviceEnumerator,
                out object? obj);
            if (hr != 0 || obj is not IMMDeviceEnumerator enumerator)
            {
                return false;
            }
            var client = new NotificationClient(this);
            int regHr = enumerator.RegisterEndpointNotificationCallback(client);
            if (regHr != 0)
            {
                Marshal.ReleaseComObject(enumerator);
                return false;
            }
            _enumerator = enumerator;
            _client = client;
            IsMonitoring = true;
            return true;
        }
        catch (Exception ex)
        {
            System.Diagnostics.Debug.WriteLine($"AudioDeviceMonitorService failed to start: {ex.Message}");
            CleanupCom();
            return false;
        }
    }

    /// <summary>
    /// Returns true when an audio output device disappeared/disconnected while playback is active
    /// (matching macOS <c>AudioRouteMonitor</c> auto-pause behavior without pausing on plug-in).
    /// </summary>
    public static bool ShouldAutoPauseOnDeviceChange(
        AudioDeviceChangeEvent ev,
        bool isPlaying,
        string? activeDeviceId = null)
    {
        if (!isPlaying)
        {
            return false;
        }
        bool isDisconnect = ev.Kind == AudioDeviceChangeKind.Removed
            || (ev.Kind == AudioDeviceChangeKind.StateChanged
                && ev.NewState is DeviceStateDisabled or DeviceStateNotPresent or DeviceStateUnplugged)
            || (ev.Kind == AudioDeviceChangeKind.DefaultChanged
                && string.IsNullOrWhiteSpace(ev.DeviceId));
        if (!isDisconnect)
        {
            return false;
        }
        if (string.IsNullOrWhiteSpace(activeDeviceId)
            || string.Equals(activeDeviceId, "auto", StringComparison.OrdinalIgnoreCase)
            || string.IsNullOrWhiteSpace(ev.DeviceId))
        {
            return true;
        }
        return activeDeviceId.Contains(ev.DeviceId, StringComparison.OrdinalIgnoreCase)
            || string.Equals(activeDeviceId, ev.DeviceId, StringComparison.OrdinalIgnoreCase);
    }

    private static bool IsDisconnectEvent(AudioDeviceChangeEvent ev) =>
        ev.Kind == AudioDeviceChangeKind.Removed
        || (ev.Kind == AudioDeviceChangeKind.StateChanged
            && ev.NewState is DeviceStateDisabled or DeviceStateNotPresent or DeviceStateUnplugged)
        || (ev.Kind == AudioDeviceChangeKind.DefaultChanged && string.IsNullOrWhiteSpace(ev.DeviceId));

    /// <summary>
    /// Enqueues an audio endpoint change event (used by the CoreAudio COM callback and xUnit tests).
    /// </summary>
    public void ReportChange(AudioDeviceChangeKind kind, string? deviceId, uint newState = 0)
    {
        if (_disposed)
        {
            return;
        }
        var ev = new AudioDeviceChangeEvent(kind, deviceId ?? string.Empty, DateTimeOffset.UtcNow, newState);
        if (_debounceMs == 0)
        {
            DeviceChanged?.Invoke(this, ev);
            return;
        }
        lock (_lock)
        {
            if (_disposed) return;
            // Preserve disconnect events if Windows immediately follows with a DefaultChanged to speakers.
            if (_pendingEvent is null || !IsDisconnectEvent(_pendingEvent) || IsDisconnectEvent(ev))
            {
                _pendingEvent = ev;
            }
            if (_debounceTimer is null)
            {
                _debounceTimer = new Timer(FlushPending, null, _debounceMs, Timeout.Infinite);
            }
            else
            {
                _debounceTimer.Change(_debounceMs, Timeout.Infinite);
            }
        }
    }

    private void FlushPending(object? state)
    {
        AudioDeviceChangeEvent? ev;
        lock (_lock)
        {
            ev = _pendingEvent;
            _pendingEvent = null;
        }
        if (ev is not null && !_disposed)
        {
            DeviceChanged?.Invoke(this, ev);
        }
    }

    public static string FormatOsdMessage(AudioDeviceChangeEvent ev) => ev.Kind switch
    {
        AudioDeviceChangeKind.Added => LocalizedStrings.Get("audio_deviceAddedToast", "Audio device connected"),
        AudioDeviceChangeKind.Removed => LocalizedStrings.Get("audio_deviceRemovedToast", "Audio device disconnected"),
        AudioDeviceChangeKind.DefaultChanged => LocalizedStrings.Get("audio_deviceDefaultChangedToast", "Audio output changed"),
        _ => LocalizedStrings.Get("audio_deviceUpdatedToast", "Audio devices updated"),
    };

    private void CleanupCom()
    {
        if (!OperatingSystem.IsWindows())
        {
            return;
        }
        var enumerator = _enumerator;
        var client = _client;
        _enumerator = null;
        _client = null;
        IsMonitoring = false;
        if (enumerator is not null)
        {
            if (client is not null)
            {
                try { enumerator.UnregisterEndpointNotificationCallback(client); } catch { }
            }
            try { Marshal.ReleaseComObject(enumerator); } catch { }
        }
    }

    public void Dispose()
    {
        lock (_lock)
        {
            if (_disposed) return;
            _disposed = true;
            _pendingEvent = null;
            _debounceTimer?.Dispose();
            _debounceTimer = null;
        }
        if (OperatingSystem.IsWindows())
        {
            CleanupCom();
        }
    }

    [DllImport("ole32.dll")]
    private static extern int CoCreateInstance(
        [MarshalAs(UnmanagedType.LPStruct)] Guid rclsid,
        IntPtr pUnkOuter,
        uint dwClsContext,
        [MarshalAs(UnmanagedType.LPStruct)] Guid riid,
        [MarshalAs(UnmanagedType.IUnknown)] out object? ppv);

    [StructLayout(LayoutKind.Sequential)]
    private struct PropertyKey
    {
        public Guid fmtid;
        public uint pid;
    }

    [ComImport]
    [Guid("7991EEC9-7E89-4D85-8390-6C703CEC60C0")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMMNotificationClient
    {
        [PreserveSig]
        int OnDeviceStateChanged([MarshalAs(UnmanagedType.LPWStr)] string pwstrDeviceId, uint dwNewState);

        [PreserveSig]
        int OnDeviceAdded([MarshalAs(UnmanagedType.LPWStr)] string pwstrDeviceId);

        [PreserveSig]
        int OnDeviceRemoved([MarshalAs(UnmanagedType.LPWStr)] string pwstrDeviceId);

        [PreserveSig]
        int OnDefaultDeviceChanged(int flow, int role, [MarshalAs(UnmanagedType.LPWStr)] string? pwstrDefaultDeviceId);

        [PreserveSig]
        int OnPropertyValueChanged([MarshalAs(UnmanagedType.LPWStr)] string pwstrDeviceId, PropertyKey key);
    }

    [ComImport]
    [Guid("A95664D2-9614-4F35-A746-DE8DB63617E6")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMMDeviceEnumerator
    {
        [PreserveSig]
        int EnumAudioEndpoints(int dataFlow, uint dwStateMask, out IntPtr ppDevices);

        [PreserveSig]
        int GetDefaultAudioEndpoint(int dataFlow, int role, out IntPtr ppEndpoint);

        [PreserveSig]
        int GetDevice([MarshalAs(UnmanagedType.LPWStr)] string pwstrId, out IntPtr ppDevice);

        [PreserveSig]
        int RegisterEndpointNotificationCallback(IMMNotificationClient pClient);

        [PreserveSig]
        int UnregisterEndpointNotificationCallback(IMMNotificationClient pClient);
    }

    [ComVisible(true)]
    [ClassInterface(ClassInterfaceType.None)]
    private sealed class NotificationClient(AudioDeviceMonitorService owner) : IMMNotificationClient
    {
        public int OnDeviceStateChanged(string pwstrDeviceId, uint dwNewState)
        {
            owner.ReportChange(AudioDeviceChangeKind.StateChanged, pwstrDeviceId, dwNewState);
            return 0;
        }

        public int OnDeviceAdded(string pwstrDeviceId)
        {
            owner.ReportChange(AudioDeviceChangeKind.Added, pwstrDeviceId);
            return 0;
        }

        public int OnDeviceRemoved(string pwstrDeviceId)
        {
            owner.ReportChange(AudioDeviceChangeKind.Removed, pwstrDeviceId);
            return 0;
        }

        public int OnDefaultDeviceChanged(int flow, int role, string? pwstrDefaultDeviceId)
        {
            if (flow == EDataFlowRender && role is ERoleConsole or ERoleMultimedia)
            {
                owner.ReportChange(AudioDeviceChangeKind.DefaultChanged, pwstrDefaultDeviceId);
            }
            return 0;
        }

        public int OnPropertyValueChanged(string pwstrDeviceId, PropertyKey key) => 0;
    }
}
