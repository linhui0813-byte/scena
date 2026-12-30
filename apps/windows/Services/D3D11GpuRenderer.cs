using System.Runtime.InteropServices;

namespace Scena.Windows.Services;

public sealed record D3D11CapabilityProbeResult(
    bool Available,
    int FeatureLevel,
    string? AdapterName,
    bool IsHardwareAdapter,
    string? Error);

public sealed record RenderBackendDecision(
    string BackendId,
    string? MpvRenderer,
    bool UseGpu,
    string? FallbackReason);

/// <summary>
/// Pure native Direct3D 11 + DXGI composition swapchain renderer for WinUI 3 <c>SwapChainPanel</c>,
/// paired with libmpv's <c>MPV_RENDER_API_TYPE_D3D11</c> (<c>gpu-next</c> / <c>gpu</c> via libplacebo).
/// Zero ANGLE/OpenGL translation overhead, zero WinSxS DLL dependencies, and zero HWND airspace bugs.
/// </summary>
public sealed class D3D11GpuRenderer : IDisposable
{
    public const string BackendD3D11GpuNext = "d3d11-gpu-next";
    public const string BackendD3D11Gpu = "d3d11-gpu";
    public const string BackendSwDynamic = "sw-dynamic";

    public const int MinSurfaceDimension = 16;
    public const int MaxSurfaceDimension = 3840;

    private const int D3DDriverTypeHardware = 1;
    private const int D3DDriverTypeWarp = 5;
    private const uint D3D11CreateDeviceBgraSupport = 0x20;
    private const uint D3D11SdkVersion = 7;

    private const uint DxgiFormatB8G8R8A8Unorm = 87;
    private const uint DxgiUsageRenderTargetOutput = 0x20;
    private const uint DxgiScalingStretch = 0;
    private const uint DxgiSwapEffectFlipSequential = 3;
    private const uint DxgiAlphaModeIgnore = 3;

    private const int DxgiStatusOccluded = 0x087A0001;
    private const int DxgiErrorDeviceRemoved = unchecked((int)0x887A0005);
    private const int DxgiErrorDeviceReset = unchecked((int)0x887A0007);

    // Canonical Windows SDK / WinUI 3 COM IIDs (verified against dxgi1_2.idl, d3d10.idl, microsoft.ui.xaml.media.dxinterop.h).
    private static readonly Guid IidId3d10Multithread = new("9b7e4e00-342c-4106-a19f-4f2704f689f0");
    private static readonly Guid IidIdxgidevice = new("54ec77fa-1377-44e6-8c32-88fd5f44c84c");
    private static readonly Guid IidIdxgifactory2 = new("50c83a1c-e072-4c48-87b0-3630fa36a6d0");
    private static readonly Guid IidIdxgiswapchain2 = new("a8be2ac4-199f-4946-b331-79599fb98de7");
    private static readonly Guid IidId3d11Texture2D = new("6f15aaf2-d208-4e89-9ab4-489535d34f9c");
    private static readonly Guid IidISwapChainPanelNative = new("63aad0b8-7c24-40ff-85a8-640d944cc325");

    // COM vtable slots (0..2 are IUnknown).
    private const int SlotSetSwapChain = 3; // ISwapChainPanelNative
    private const int SlotSetMultithreadProtected = 5; // ID3D10Multithread
    private const int SlotGetParent = 6; // IDXGIObject
    private const int SlotGetAdapter = 7; // IDXGIDevice
    private const int SlotGetAdapterDesc = 8; // IDXGIAdapter
    private const int SlotPresent = 8; // IDXGISwapChain
    private const int SlotGetBuffer = 9; // IDXGISwapChain
    private const int SlotResizeBuffers = 13; // IDXGISwapChain
    private const int SlotCreateSwapChainForComposition = 24; // IDXGIFactory2
    private const int SlotSetMatrixTransform = 34; // IDXGISwapChain2

    private readonly object _lock = new();
    private readonly object _pendingResizeLock = new();
    private IntPtr _device;
    private IntPtr _immediateContext;
    private IntPtr _dxgiFactory;
    private IntPtr _swapChain;
    private int _swapChainWidth;
    private int _swapChainHeight;
    private float _swapChainScale = 1.0f;
    private int _pendingResizeWidth;
    private int _pendingResizeHeight;
    private float _pendingResizeScale = 1.0f;
    private bool _hasPendingResize;
    private bool _disposed;
    private bool _deviceLost;
    private long _renderedFrameCount;
    private long _occludedFrameCount;

    public bool HasPendingResize
    {
        get
        {
            lock (_pendingResizeLock)
            {
                return _hasPendingResize;
            }
        }
    }

    public IntPtr DeviceHandle
    {
        get
        {
            lock (_lock)
            {
                return _device;
            }
        }
    }

    public int FeatureLevel { get; }
    public string AdapterName { get; }
    public bool IsHardwareAdapter { get; }
    public long RenderedFrameCount => Interlocked.Read(ref _renderedFrameCount);
    public long OccludedFrameCount => Interlocked.Read(ref _occludedFrameCount);
    public bool IsDeviceLost => Volatile.Read(ref _deviceLost);

    public bool IsSwapChainAttached
    {
        get
        {
            lock (_lock)
            {
                return !_disposed && _swapChain != IntPtr.Zero;
            }
        }
    }

    public int SwapChainWidth => Volatile.Read(ref _swapChainWidth);
    public int SwapChainHeight => Volatile.Read(ref _swapChainHeight);
    public float SwapChainScale => Volatile.Read(ref _swapChainScale);

    private D3D11GpuRenderer(
        IntPtr device,
        IntPtr immediateContext,
        IntPtr dxgiFactory,
        int featureLevel,
        string adapterName,
        bool isHardwareAdapter)
    {
        _device = device;
        _immediateContext = immediateContext;
        _dxgiFactory = dxgiFactory;
        FeatureLevel = featureLevel;
        AdapterName = adapterName;
        IsHardwareAdapter = isHardwareAdapter;
    }

    public static bool IsForceSoftwareRenderRequested(string? envValue = null)
    {
        string? raw = envValue ?? Environment.GetEnvironmentVariable("SCENA_FORCE_SW_RENDER");
        if (string.IsNullOrWhiteSpace(raw))
        {
            return false;
        }
        return raw.Trim().ToLowerInvariant() is "1" or "true" or "yes" or "on";
    }

    public static RenderBackendDecision ResolveBackendDecision(
        bool forceSoftware,
        bool d3d11Available,
        string? activeMpvRenderer = null,
        string? d3d11Error = null)
    {
        if (forceSoftware)
        {
            return new RenderBackendDecision(
                BackendId: BackendSwDynamic,
                MpvRenderer: null,
                UseGpu: false,
                FallbackReason: "SCENA_FORCE_SW_RENDER is enabled; using dynamic-size software render.");
        }
        if (!d3d11Available)
        {
            return new RenderBackendDecision(
                BackendId: BackendSwDynamic,
                MpvRenderer: null,
                UseGpu: false,
                FallbackReason: string.IsNullOrWhiteSpace(d3d11Error)
                    ? "Direct3D 11 render API is unavailable; using dynamic-size software render."
                    : d3d11Error);
        }

        string renderer = string.Equals(activeMpvRenderer, MpvNative.MpvRenderRendererGpu, StringComparison.OrdinalIgnoreCase)
            ? MpvNative.MpvRenderRendererGpu
            : MpvNative.MpvRenderRendererGpuNext;
        string backendId = renderer == MpvNative.MpvRenderRendererGpu ? BackendD3D11Gpu : BackendD3D11GpuNext;
        return new RenderBackendDecision(
            BackendId: backendId,
            MpvRenderer: renderer,
            UseGpu: true,
            FallbackReason: null);
    }

    public static (int Width, int Height) ClampSwapChainSize(
        double logicalWidth,
        double logicalHeight,
        double rasterizationScale,
        int minWidth = MinSurfaceDimension,
        int minHeight = MinSurfaceDimension,
        int maxWidth = MaxSurfaceDimension,
        int maxHeight = MaxSurfaceDimension)
    {
        double safeScale = double.IsFinite(rasterizationScale) && rasterizationScale > 0 ? rasterizationScale : 1.0;
        int rawW = double.IsFinite(logicalWidth) && logicalWidth > 0 ? (int)Math.Round(logicalWidth * safeScale) : minWidth;
        int rawH = double.IsFinite(logicalHeight) && logicalHeight > 0 ? (int)Math.Round(logicalHeight * safeScale) : minHeight;
        int clampedW = Math.Clamp(rawW, minWidth, maxWidth);
        int clampedH = Math.Clamp(rawH, minHeight, maxHeight);
        clampedW -= clampedW % 2;
        clampedH -= clampedH % 2;
        return (Math.Max(minWidth, clampedW), Math.Max(minHeight, clampedH));
    }

    public static string FormatFeatureLevel(int featureLevel) => featureLevel switch
    {
        0xC200 => "12.2",
        0xC100 => "12.1",
        0xC000 => "12.0",
        0xB100 => "11.1",
        0xB000 => "11.0",
        0xA100 => "10.1",
        0xA000 => "10.0",
        0x9300 => "9.3",
        _ => featureLevel > 0 ? $"0x{featureLevel:X4}" : "unknown",
    };

    public static bool ShouldRenderGpuFrame(ulong updateFlags, bool forceRedraw, bool swapChainAttached) =>
        swapChainAttached && (forceRedraw || (updateFlags & MpvNative.MpvRenderUpdateFrame) != 0);

    public static bool ShouldSkipUnattachedFrame(ulong updateFlags, bool swapChainAttached) =>
        !swapChainAttached && (updateFlags & MpvNative.MpvRenderUpdateFrame) != 0;

    public static D3D11CapabilityProbeResult ProbeCapability()
    {
        if (!OperatingSystem.IsWindows())
        {
            return new D3D11CapabilityProbeResult(false, 0, null, false, "Direct3D 11 is only available on Windows.");
        }

        try
        {
            int hr = CreateDeviceWithFallback(out IntPtr dev, out IntPtr ctx, out int fl, out bool isHw);
            if (hr < 0 || dev == IntPtr.Zero)
            {
                if (ctx != IntPtr.Zero) Marshal.Release(ctx);
                if (dev != IntPtr.Zero) Marshal.Release(dev);
                return new D3D11CapabilityProbeResult(false, 0, null, false, $"D3D11CreateDevice failed (HRESULT 0x{hr:X8}).");
            }
            IntPtr factory = IntPtr.Zero;
            try
            {
                string adapter = ReadAdapterDescription(dev, queryFactory: false, out factory);
                return new D3D11CapabilityProbeResult(true, fl, adapter, isHw, null);
            }
            finally
            {
                if (factory != IntPtr.Zero) Marshal.Release(factory);
                if (ctx != IntPtr.Zero) Marshal.Release(ctx);
                Marshal.Release(dev);
            }
        }
        catch (Exception ex) when (ex is DllNotFoundException or EntryPointNotFoundException or BadImageFormatException)
        {
            return new D3D11CapabilityProbeResult(false, 0, null, false, $"d3d11.dll could not be loaded: {ex.Message}");
        }
    }

    public static D3D11GpuRenderer? TryCreate(out string? error)
    {
        error = null;
        if (!OperatingSystem.IsWindows())
        {
            error = "Direct3D 11 is only available on Windows.";
            return null;
        }

        IntPtr dev = IntPtr.Zero;
        IntPtr ctx = IntPtr.Zero;
        IntPtr factory = IntPtr.Zero;
        try
        {
            int hr = CreateDeviceWithFallback(out dev, out ctx, out int featureLevel, out bool isHardware);
            if (hr < 0 || dev == IntPtr.Zero || ctx == IntPtr.Zero)
            {
                error = $"D3D11CreateDevice failed (HRESULT 0x{hr:X8}).";
                return null;
            }

            EnableMultithreadProtection(ctx);

            string adapterName = ReadAdapterDescription(dev, queryFactory: true, out factory);
            if (factory == IntPtr.Zero)
            {
                error = "Failed to query IDXGIFactory2 from D3D11 device.";
                if (ctx != IntPtr.Zero) Marshal.Release(ctx);
                Marshal.Release(dev);
                return null;
            }

            return new D3D11GpuRenderer(dev, ctx, factory, featureLevel, adapterName, isHardware);
        }
        catch (Exception ex)
        {
            if (factory != IntPtr.Zero) Marshal.Release(factory);
            if (ctx != IntPtr.Zero) Marshal.Release(ctx);
            if (dev != IntPtr.Zero) Marshal.Release(dev);
            error = $"D3D11 GPU renderer initialization failed: {ex.Message}";
            return null;
        }
    }

    public bool AttachSwapChainPanel(IntPtr swapChainPanelNativePtr, double logicalWidth, double logicalHeight, double rasterizationScale)
    {
        if (swapChainPanelNativePtr == IntPtr.Zero)
        {
            return false;
        }

        double safeScale = double.IsFinite(rasterizationScale) && rasterizationScale > 0 ? rasterizationScale : 1.0;
        var (pxW, pxH) = ClampSwapChainSize(logicalWidth, logicalHeight, safeScale);

        IntPtr swapChainToBind;
        lock (_lock)
        {
            if (_disposed || _device == IntPtr.Zero || _dxgiFactory == IntPtr.Zero)
            {
                return false;
            }

            if (_swapChain == IntPtr.Zero)
            {
                var desc = new DxgiSwapChainDesc1
                {
                    Width = (uint)pxW,
                    Height = (uint)pxH,
                    Format = DxgiFormatB8G8R8A8Unorm,
                    Stereo = 0,
                    SampleDescCount = 1,
                    SampleDescQuality = 0,
                    BufferUsage = DxgiUsageRenderTargetOutput,
                    BufferCount = 2,
                    Scaling = DxgiScalingStretch,
                    SwapEffect = DxgiSwapEffectFlipSequential,
                    AlphaMode = DxgiAlphaModeIgnore,
                    Flags = 0,
                };

                IntPtr factoryVtbl = Marshal.ReadIntPtr(_dxgiFactory);
                var createFn = Marshal.GetDelegateForFunctionPointer<CreateSwapChainForCompositionFn>(
                    Marshal.ReadIntPtr(factoryVtbl, SlotCreateSwapChainForComposition * IntPtr.Size));
                int hr = createFn(_dxgiFactory, _device, ref desc, IntPtr.Zero, out IntPtr sc);
                if (hr < 0 || sc == IntPtr.Zero)
                {
                    return false;
                }
                _swapChain = sc;
                Volatile.Write(ref _swapChainWidth, pxW);
                Volatile.Write(ref _swapChainHeight, pxH);
                Volatile.Write(ref _swapChainScale, (float)safeScale);
                ApplyInverseScaleMatrixLocked((float)safeScale);
            }
            else
            {
                ResizeSwapChainLocked(pxW, pxH, (float)safeScale);
            }

            swapChainToBind = _swapChain;
            Marshal.AddRef(swapChainToBind);
        }

        bool bound;
        try
        {
            bound = SetPanelSwapChain(swapChainPanelNativePtr, swapChainToBind);
        }
        finally
        {
            Marshal.Release(swapChainToBind);
        }
        if (!bound)
        {
            lock (_lock)
            {
                if (_swapChain != IntPtr.Zero)
                {
                    Marshal.Release(_swapChain);
                    _swapChain = IntPtr.Zero;
                    Volatile.Write(ref _swapChainWidth, 0);
                    Volatile.Write(ref _swapChainHeight, 0);
                }
            }
        }
        return bound;
    }

    public bool Resize(double logicalWidth, double logicalHeight, double rasterizationScale)
    {
        if (!IsSwapChainAttached)
        {
            return false;
        }
        double safeScale = double.IsFinite(rasterizationScale) && rasterizationScale > 0 ? rasterizationScale : 1.0;
        var (pxW, pxH) = ClampSwapChainSize(logicalWidth, logicalHeight, safeScale);
        float targetScale = (float)safeScale;
        // Defer ResizeBuffers to the render thread so UI resize never stalls on blocking Present(1, 0).
        lock (_pendingResizeLock)
        {
            int curW = _hasPendingResize ? _pendingResizeWidth : Volatile.Read(ref _swapChainWidth);
            int curH = _hasPendingResize ? _pendingResizeHeight : Volatile.Read(ref _swapChainHeight);
            float curScale = _hasPendingResize ? _pendingResizeScale : Volatile.Read(ref _swapChainScale);
            if (pxW == curW && pxH == curH && Math.Abs(targetScale - curScale) <= 0.001f)
            {
                return true;
            }
            _pendingResizeWidth = pxW;
            _pendingResizeHeight = pxH;
            _pendingResizeScale = targetScale;
            _hasPendingResize = true;
        }
        return true;
    }

    private void ApplyPendingResizeLocked()
    {
        int pxW;
        int pxH;
        float scale;
        lock (_pendingResizeLock)
        {
            if (!_hasPendingResize)
            {
                return;
            }
            pxW = _pendingResizeWidth;
            pxH = _pendingResizeHeight;
            scale = _pendingResizeScale;
            _hasPendingResize = false;
        }
        if (_swapChain != IntPtr.Zero && !_disposed)
        {
            _ = ResizeSwapChainLocked(pxW, pxH, scale);
        }
    }

    public void DetachSwapChainPanel(IntPtr swapChainPanelNativePtr)
    {
        if (swapChainPanelNativePtr != IntPtr.Zero)
        {
            _ = SetPanelSwapChain(swapChainPanelNativePtr, IntPtr.Zero);
        }

        lock (_pendingResizeLock)
        {
            _hasPendingResize = false;
        }

        lock (_lock)
        {
            if (_swapChain != IntPtr.Zero)
            {
                Marshal.Release(_swapChain);
                _swapChain = IntPtr.Zero;
                Volatile.Write(ref _swapChainWidth, 0);
                Volatile.Write(ref _swapChainHeight, 0);
            }
        }
    }

    /// <summary>
    /// Acquires the current DXGI swapchain backbuffer (<c>ID3D11Texture2D*</c>), invokes libmpv D3D11 rendering
    /// directly into it (zero CPU copy), releases the backbuffer reference before returning, and presents via vsync.
    /// </summary>
    public bool RenderFrame(Func<IntPtr, int> renderIntoTexture, out int renderErrorCode, out int presentHResult)
    {
        renderErrorCode = 0;
        presentHResult = 0;

        lock (_lock)
        {
            if (_disposed || _deviceLost || _swapChain == IntPtr.Zero)
            {
                return false;
            }

            ApplyPendingResizeLocked();
            if (_deviceLost || _swapChain == IntPtr.Zero)
            {
                return false;
            }

            Guid texIid = IidId3d11Texture2D;
            IntPtr scVtbl = Marshal.ReadIntPtr(_swapChain);
            var getBufferFn = Marshal.GetDelegateForFunctionPointer<GetBufferFn>(
                Marshal.ReadIntPtr(scVtbl, SlotGetBuffer * IntPtr.Size));

            int hr = getBufferFn(_swapChain, 0, ref texIid, out IntPtr backBuffer);
            if (hr < 0 || backBuffer == IntPtr.Zero)
            {
                presentHResult = hr;
                if (hr is DxgiErrorDeviceRemoved or DxgiErrorDeviceReset)
                {
                    Volatile.Write(ref _deviceLost, true);
                }
                return false;
            }

            try
            {
                renderErrorCode = renderIntoTexture(backBuffer);
            }
            finally
            {
                Marshal.Release(backBuffer);
            }

            if (renderErrorCode < 0)
            {
                return false;
            }

            var presentFn = Marshal.GetDelegateForFunctionPointer<PresentFn>(
                Marshal.ReadIntPtr(scVtbl, SlotPresent * IntPtr.Size));
            presentHResult = presentFn(_swapChain, 1, 0);
            if (presentHResult == DxgiStatusOccluded)
            {
                Interlocked.Increment(ref _occludedFrameCount);
                return true;
            }
            if (presentHResult < 0)
            {
                if (presentHResult is DxgiErrorDeviceRemoved or DxgiErrorDeviceReset)
                {
                    Volatile.Write(ref _deviceLost, true);
                }
                return false;
            }

            Interlocked.Increment(ref _renderedFrameCount);
            return true;
        }
    }

    private bool ResizeSwapChainLocked(int pxW, int pxH, float scale)
    {
        bool sizeChanged = pxW != _swapChainWidth || pxH != _swapChainHeight;
        bool scaleChanged = Math.Abs(scale - _swapChainScale) > 0.001f;
        if (!sizeChanged && !scaleChanged)
        {
            return true;
        }

        if (sizeChanged)
        {
            IntPtr scVtbl = Marshal.ReadIntPtr(_swapChain);
            var resizeFn = Marshal.GetDelegateForFunctionPointer<ResizeBuffersFn>(
                Marshal.ReadIntPtr(scVtbl, SlotResizeBuffers * IntPtr.Size));
            int hr = resizeFn(_swapChain, 0, (uint)pxW, (uint)pxH, DxgiFormatB8G8R8A8Unorm, 0);
            if (hr < 0)
            {
                if (hr is DxgiErrorDeviceRemoved or DxgiErrorDeviceReset)
                {
                    Volatile.Write(ref _deviceLost, true);
                }
                return false;
            }
            Volatile.Write(ref _swapChainWidth, pxW);
            Volatile.Write(ref _swapChainHeight, pxH);
        }

        Volatile.Write(ref _swapChainScale, scale);
        ApplyInverseScaleMatrixLocked(scale);
        return true;
    }

    private void ApplyInverseScaleMatrixLocked(float scale)
    {
        if (_swapChain == IntPtr.Zero || !float.IsFinite(scale) || scale <= 0)
        {
            return;
        }
        Guid sc2Iid = IidIdxgiswapchain2;
        if (Marshal.QueryInterface(_swapChain, in sc2Iid, out IntPtr sc2) < 0 || sc2 == IntPtr.Zero)
        {
            return;
        }
        try
        {
            float inv = 1.0f / scale;
            var matrix = new DxgiMatrix3x2F { M11 = inv, M12 = 0, M21 = 0, M22 = inv, M31 = 0, M32 = 0 };
            IntPtr vtbl = Marshal.ReadIntPtr(sc2);
            var setMatrixFn = Marshal.GetDelegateForFunctionPointer<SetMatrixTransformFn>(
                Marshal.ReadIntPtr(vtbl, SlotSetMatrixTransform * IntPtr.Size));
            _ = setMatrixFn(sc2, ref matrix);
        }
        finally
        {
            Marshal.Release(sc2);
        }
    }

    private static bool SetPanelSwapChain(IntPtr panelNativePtr, IntPtr swapChainPtr)
    {
        Guid panelIid = IidISwapChainPanelNative;
        int hr = Marshal.QueryInterface(panelNativePtr, in panelIid, out IntPtr panelNative);
        if (hr < 0 || panelNative == IntPtr.Zero)
        {
            return false;
        }
        try
        {
            IntPtr vtbl = Marshal.ReadIntPtr(panelNative);
            var setScFn = Marshal.GetDelegateForFunctionPointer<SetSwapChainFn>(
                Marshal.ReadIntPtr(vtbl, SlotSetSwapChain * IntPtr.Size));
            return setScFn(panelNative, swapChainPtr) >= 0;
        }
        finally
        {
            Marshal.Release(panelNative);
        }
    }

    private static int CreateDeviceWithFallback(out IntPtr device, out IntPtr context, out int featureLevel, out bool isHardware)
    {
        isHardware = true;
        int hr = D3D11CreateDevice(
            IntPtr.Zero,
            D3DDriverTypeHardware,
            IntPtr.Zero,
            D3D11CreateDeviceBgraSupport,
            IntPtr.Zero,
            0,
            D3D11SdkVersion,
            out device,
            out featureLevel,
            out context);
        if (hr >= 0 && device != IntPtr.Zero && context != IntPtr.Zero)
        {
            return hr;
        }

        isHardware = false;
        return D3D11CreateDevice(
            IntPtr.Zero,
            D3DDriverTypeWarp,
            IntPtr.Zero,
            D3D11CreateDeviceBgraSupport,
            IntPtr.Zero,
            0,
            D3D11SdkVersion,
            out device,
            out featureLevel,
            out context);
    }

    private static void EnableMultithreadProtection(IntPtr deviceContext)
    {
        Guid mtIid = IidId3d10Multithread;
        if (Marshal.QueryInterface(deviceContext, in mtIid, out IntPtr mt) >= 0 && mt != IntPtr.Zero)
        {
            try
            {
                IntPtr vtbl = Marshal.ReadIntPtr(mt);
                var setMtFn = Marshal.GetDelegateForFunctionPointer<SetMultithreadProtectedFn>(
                    Marshal.ReadIntPtr(vtbl, SlotSetMultithreadProtected * IntPtr.Size));
                _ = setMtFn(mt, 1);
            }
            finally
            {
                Marshal.Release(mt);
            }
        }
    }

    private static string ReadAdapterDescription(IntPtr device, bool queryFactory, out IntPtr factory2)
    {
        factory2 = IntPtr.Zero;
        Guid dxgiDevIid = IidIdxgidevice;
        if (Marshal.QueryInterface(device, in dxgiDevIid, out IntPtr dxgiDev) < 0 || dxgiDev == IntPtr.Zero)
        {
            return "Direct3D 11 Adapter";
        }
        try
        {
            IntPtr dxgiDevVtbl = Marshal.ReadIntPtr(dxgiDev);
            var getAdapterFn = Marshal.GetDelegateForFunctionPointer<GetAdapterFn>(
                Marshal.ReadIntPtr(dxgiDevVtbl, SlotGetAdapter * IntPtr.Size));
            if (getAdapterFn(dxgiDev, out IntPtr adapter) < 0 || adapter == IntPtr.Zero)
            {
                return "Direct3D 11 Adapter";
            }
            try
            {
                IntPtr adapterVtbl = Marshal.ReadIntPtr(adapter);
                var getDescFn = Marshal.GetDelegateForFunctionPointer<GetAdapterDescFn>(
                    Marshal.ReadIntPtr(adapterVtbl, SlotGetAdapterDesc * IntPtr.Size));
                string descName = "Direct3D 11 Adapter";
                if (getDescFn(adapter, out DxgiAdapterDesc desc) >= 0 && !string.IsNullOrWhiteSpace(desc.Description))
                {
                    descName = desc.Description.Trim();
                }

                if (queryFactory)
                {
                    Guid factoryIid = IidIdxgifactory2;
                    var getParentFn = Marshal.GetDelegateForFunctionPointer<GetParentFn>(
                        Marshal.ReadIntPtr(adapterVtbl, SlotGetParent * IntPtr.Size));
                    _ = getParentFn(adapter, ref factoryIid, out factory2);
                }
                return descName;
            }
            finally
            {
                Marshal.Release(adapter);
            }
        }
        finally
        {
            Marshal.Release(dxgiDev);
        }
    }

    public void Dispose()
    {
        lock (_lock)
        {
            if (_disposed)
            {
                return;
            }
            _disposed = true;
            if (_swapChain != IntPtr.Zero)
            {
                Marshal.Release(_swapChain);
                _swapChain = IntPtr.Zero;
            }
            if (_dxgiFactory != IntPtr.Zero)
            {
                Marshal.Release(_dxgiFactory);
                _dxgiFactory = IntPtr.Zero;
            }
            if (_immediateContext != IntPtr.Zero)
            {
                Marshal.Release(_immediateContext);
                _immediateContext = IntPtr.Zero;
            }
            if (_device != IntPtr.Zero)
            {
                Marshal.Release(_device);
                _device = IntPtr.Zero;
            }
        }
    }

    [DllImport("d3d11.dll")]
    private static extern int D3D11CreateDevice(
        IntPtr pAdapter,
        int driverType,
        IntPtr software,
        uint flags,
        IntPtr pFeatureLevels,
        uint featureLevels,
        uint sdkVersion,
        out IntPtr ppDevice,
        out int pFeatureLevel,
        out IntPtr ppImmediateContext);

    [StructLayout(LayoutKind.Sequential)]
    private struct DxgiSwapChainDesc1
    {
        public uint Width;
        public uint Height;
        public uint Format;
        public int Stereo;
        public uint SampleDescCount;
        public uint SampleDescQuality;
        public uint BufferUsage;
        public uint BufferCount;
        public uint Scaling;
        public uint SwapEffect;
        public uint AlphaMode;
        public uint Flags;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct DxgiMatrix3x2F
    {
        public float M11;
        public float M12;
        public float M21;
        public float M22;
        public float M31;
        public float M32;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct DxgiAdapterDesc
    {
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)]
        public string Description;
        public uint VendorId;
        public uint DeviceId;
        public uint SubSysId;
        public uint Revision;
        public nuint DedicatedVideoMemory;
        public nuint DedicatedSystemMemory;
        public nuint SharedSystemMemory;
        public uint AdapterLuidLowPart;
        public int AdapterLuidHighPart;
    }

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    private delegate int SetMultithreadProtectedFn(IntPtr self, int bMtProtect);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    private delegate int GetAdapterFn(IntPtr self, out IntPtr adapter);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    private delegate int GetAdapterDescFn(IntPtr self, out DxgiAdapterDesc desc);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    private delegate int GetParentFn(IntPtr self, ref Guid riid, out IntPtr parent);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    private delegate int CreateSwapChainForCompositionFn(
        IntPtr self,
        IntPtr pDevice,
        ref DxgiSwapChainDesc1 pDesc,
        IntPtr pRestrictToOutput,
        out IntPtr ppSwapChain);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    private delegate int GetBufferFn(IntPtr self, uint buffer, ref Guid riid, out IntPtr ppSurface);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    private delegate int PresentFn(IntPtr self, uint syncInterval, uint flags);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    private delegate int ResizeBuffersFn(IntPtr self, uint bufferCount, uint width, uint height, uint newFormat, uint swapChainFlags);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    private delegate int SetMatrixTransformFn(IntPtr self, ref DxgiMatrix3x2F matrix);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    private delegate int SetSwapChainFn(IntPtr self, IntPtr swapChain);
}
