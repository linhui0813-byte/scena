using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Navigation;
using Scena.Windows.Services;

namespace Scena.Windows.Views;

public enum PlaceholderStageKind
{
    VideoWall,
    Podcasts,
}

public sealed partial class PlaceholderStagePage : Page
{
    public PlaceholderStageKind StageKind { get; private set; } = PlaceholderStageKind.VideoWall;

    public PlaceholderStagePage()
    {
        InitializeComponent();
    }

    protected override void OnNavigatedTo(NavigationEventArgs e)
    {
        base.OnNavigatedTo(e);
        var kind = e.Parameter is PlaceholderStageKind k ? k : PlaceholderStageKind.VideoWall;
        StageKind = kind;
        if (kind == PlaceholderStageKind.Podcasts)
        {
            StageIcon.Glyph = "\uE720";
            StageTitle.Text = LocalizedStrings.Get("nav_podcasts", "Podcasts");
            StageBadge.Text = "Scheduled · Windows Wave W2";
            StageDescription.Text =
                "The shared Rust core already parses RSS feeds and OPML subscription lists (podcast.parse_feed / podcast.parse_opml). " +
                "Wave W2 wires native MediaPlayer audio playback, episode queue persistence, and subscription sheets.";
            StageInfoBar.Title = "Honest Wave W1 Status";
            StageInfoBar.Message = "Playback controls are intentionally omitted until Wave W2 lands real MediaPlayer audio streaming.";
        }
        else
        {
            StageIcon.Glyph = "\uE714";
            StageTitle.Text = LocalizedStrings.Get("nav_tubeWall", "Video Wall");
            StageBadge.Text = "Scheduled · Windows Wave W3";
            StageDescription.Text =
                "Multi-tile simultaneous video playback with director focus and audio crossfade will arrive on Windows in Wave W3 " +
                "on top of the shared playback and WebView2 infrastructure.";
            StageInfoBar.Title = "Honest Wave W1 Status";
            StageInfoBar.Message = "No stub video tiles are shown here until real hardware-accelerated multi-pane playback lands in Wave W3.";
        }
    }
}
