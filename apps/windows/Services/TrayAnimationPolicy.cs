namespace Scena.Windows.Services;

/// <summary>
/// Pure WinUI-free state record evaluating whether taskbar/tray reel animation should run.
/// Suspends animation on lock screen, sleep/suspend, fullscreen playback, reduced motion, or Battery Saver.
/// </summary>
public readonly record struct TrayAnimationSuspensionState(
    bool IsPlaying,
    bool UserEnabled,
    bool IsFullscreen,
    bool IsSessionLocked,
    bool IsSystemSuspended,
    bool ReducedMotion,
    bool IsBatterySaver)
{
    public bool ShouldAnimate =>
        IsPlaying
        && UserEnabled
        && !IsFullscreen
        && !IsSessionLocked
        && !IsSystemSuspended
        && !ReducedMotion
        && !IsBatterySaver;
}
