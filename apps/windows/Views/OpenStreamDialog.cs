using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Scena.Windows.Services;

namespace Scena.Windows.Views;

/// <summary>
/// Native Fluent 2 Open Stream URL dialog (<c>Ctrl+U</c>) wired live to
/// <see cref="ExternalStdioPluginService"/> via <see cref="StreamUrlResolver"/>.
/// </summary>
public static class OpenStreamDialog
{
    public static async Task<ResolvedStreamResult?> ShowAsync(XamlRoot xamlRoot, string? initialUrl = null)
    {
        var urlBox = new TextBox
        {
            Header = LocalizedStrings.Get("openURL_streamUrlLabel", "Stream URL"),
            PlaceholderText = LocalizedStrings.Get("openURL_streamUrlPlaceholder", "https://example.com/video.m3u8"),
            Text = initialUrl ?? string.Empty,
        };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetAutomationId(urlBox, "OpenStreamUrlTextBox");

        var preferYtDlpToggle = new ToggleSwitch
        {
            Header = LocalizedStrings.Get("openURL_streamUseYtDlp", "Resolve page URLs with yt-dlp"),
            IsOn = true,
        };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetAutomationId(preferYtDlpToggle, "OpenStreamYtDlpToggle");

        var probeStatus = new TextBlock
        {
            Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"],
            Foreground = (Microsoft.UI.Xaml.Media.Brush)Application.Current.Resources["TextFillColorSecondaryBrush"],
            Text = LocalizedStrings.Get("openURL_streamProbingYtDlp", "Checking yt-dlp availability…"),
            TextWrapping = TextWrapping.Wrap,
        };

        var errorBar = new InfoBar
        {
            IsOpen = false,
            IsClosable = false,
            Severity = InfoBarSeverity.Error,
        };

        var root = new StackPanel
        {
            Spacing = 12,
            MinWidth = 440,
        };
        root.Children.Add(urlBox);
        root.Children.Add(preferYtDlpToggle);
        root.Children.Add(probeStatus);
        root.Children.Add(errorBar);

        var dialog = new ContentDialog
        {
            Title = LocalizedStrings.Get("openURL_streamTitle", "Open Stream URL"),
            Content = root,
            PrimaryButtonText = LocalizedStrings.Get("openURL_streamOpenButton", "Open Stream"),
            CloseButtonText = LocalizedStrings.Get("panel_cancel", "Cancel"),
            DefaultButton = ContentDialogButton.Primary,
            XamlRoot = xamlRoot,
        };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetAutomationId(dialog, "OpenStreamDialog");

        ResolvedStreamResult? resolved = null;

        dialog.Opened += async (_, _) =>
        {
            var probe = await ExternalStdioPluginService.ProbeYtDlpAsync();
            if (probe.Available)
            {
                probeStatus.Text = LocalizedStrings.Format(
                    "openURL_streamYtDlpReady",
                    "yt-dlp ready ({0}). Direct streams also work.",
                    probe.Version ?? "detected");
            }
            else
            {
                probeStatus.Text = LocalizedStrings.Get(
                    "openURL_streamYtDlpUnavailable",
                    "yt-dlp not detected on PATH — direct http/https streams remain supported.");
            }
            urlBox.Focus(FocusState.Programmatic);
        };

        dialog.PrimaryButtonClick += async (sender, args) =>
        {
            var deferral = args.GetDeferral();
            try
            {
                errorBar.IsOpen = false;
                string raw = urlBox.Text.Trim();
                if (!StreamUrlResolver.ValidateStreamUrl(raw, out _, out string? err))
                {
                    errorBar.Message = err ?? LocalizedStrings.Get("openURL_streamInvalidUrl", "Enter a valid http:// or https:// stream URL.");
                    errorBar.IsOpen = true;
                    args.Cancel = true;
                    return;
                }

                dialog.IsPrimaryButtonEnabled = false;
                probeStatus.Text = LocalizedStrings.Get("openURL_streamResolving", "Resolving stream…");
                var res = await StreamUrlResolver.ResolveAsync(
                    raw,
                    preferYtDlp: preferYtDlpToggle.IsOn,
                    parseXiaoyuzhouHtml: App.Services.Kernel.IsAvailable ? App.Services.Kernel.ParseXiaoyuzhouHtml : null);
                if (!res.Ok || string.IsNullOrWhiteSpace(res.StreamUrl))
                {
                    errorBar.Message = res.Error ?? LocalizedStrings.Get("openURL_streamInvalidUrl", "Enter a valid http:// or https:// stream URL.");
                    errorBar.IsOpen = true;
                    args.Cancel = true;
                    return;
                }
                resolved = res;
            }
            finally
            {
                dialog.IsPrimaryButtonEnabled = true;
                deferral.Complete();
            }
        };

        var result = await dialog.ShowAsync();
        return result == ContentDialogResult.Primary ? resolved : null;
    }
}
