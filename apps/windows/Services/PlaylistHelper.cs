using Scena.Windows.Models;

namespace Scena.Windows.Services;

/// <summary>
/// Pure helper guarding playlist updates against self-clearing when callers pass the active list back in.
/// </summary>
public static class PlaylistHelper
{
    public static int ApplySelection(
        List<string> playlist,
        string mediaPath,
        IReadOnlyList<string>? incoming)
    {
        if (incoming is not null && incoming.Count > 0 && !ReferenceEquals(incoming, playlist))
        {
            var copy = incoming.ToList();
            playlist.Clear();
            playlist.AddRange(copy);
            int idx = playlist.FindIndex(p => string.Equals(p, mediaPath, StringComparison.OrdinalIgnoreCase));
            if (idx < 0)
            {
                playlist.Insert(0, mediaPath);
                return 0;
            }
            return idx;
        }

        int existingIdx = playlist.FindIndex(p => string.Equals(p, mediaPath, StringComparison.OrdinalIgnoreCase));
        if (existingIdx >= 0)
        {
            return existingIdx;
        }

        playlist.Clear();
        playlist.Add(mediaPath);
        return 0;
    }

    /// <summary>
    /// Single EOF owner dispatch for Cinema playback: advances to the next episode when enabled
    /// and available, otherwise marks Cinema stopped in the coordinator.
    /// </summary>
    internal static bool HandleCinemaEof(
        bool autoNextEpisode,
        Func<bool>? canNext,
        Action? nextHandler,
        PlaybackCoordinator playback)
    {
        if (autoNextEpisode && nextHandler is not null && (canNext?.Invoke() ?? false))
        {
            nextHandler();
            return true;
        }
        playback.ReportStopped(PlaybackSourceKind.Cinema);
        return false;
    }
}
