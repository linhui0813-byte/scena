using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Scena.Windows.Services;

namespace Scena.Windows.Views;

/// <summary>
/// Categorized Keyboard Shortcuts modal (<c>Ctrl+/</c> or <c>?</c>) covering Cinema, Video Wall,
/// Web Channels, and Global Navigation shortcuts in Fluent 2 style.
/// </summary>
public static class KeyboardShortcutsDialog
{
    public sealed record ShortcutEntry(string Keys, string Description);
    public sealed record ShortcutCategory(string Title, IReadOnlyList<ShortcutEntry> Items);

    public static IReadOnlyList<ShortcutCategory> BuildCatalog(string focus = "all")
    {
        bool zh = LocalizedStrings.IsChinese;
        var cinema = new ShortcutCategory(
            zh ? "影院播放器" : "Cinema Player",
            [
                new("Space", zh ? "播放 / 暂停" : "Play / Pause"),
                new("← / →", zh ? "快退 / 快进 10 秒（Shift: 30 秒）" : "Seek -10s / +10s (Shift: 30s)"),
                new("↑ / ↓", zh ? "音量 +5% / -5%（最高 200% 增益）" : "Volume +5% / -5% (up to 200% boost)"),
                new("M", zh ? "静音 / 取消静音" : "Mute / Unmute"),
                new("[ / ]", zh ? "减速 / 加速 0.25×" : "Decrease / Increase speed 0.25×"),
                new("A / B / X", zh ? "设置 A 点 / 设置 B 点 / 清除 A–B 循环" : "Set A / Set B / Clear A–B loop"),
                new("Ctrl+I", zh ? "展开 / 收起检查器（10 段 EQ 与画面）" : "Toggle Inspector (10-Band EQ & Video)"),
                new("F / F11", zh ? "切换全屏" : "Toggle fullscreen"),
                new("P", zh ? "切换迷你悬浮窗" : "Toggle compact Mini-Player"),
                new("Ctrl+/ or ?", zh ? "显示快捷键" : "Show keyboard shortcuts"),
            ]);

        var wall = new ShortcutCategory(
            zh ? "视频墙" : "Video Wall",
            [
                new("Space", zh ? "播放 / 暂停当前主舞台" : "Play / Pause active hero tile"),
                new("N", zh ? "切换到下一个画面" : "Advance to next tile"),
                new("L", zh ? "循环切换布局（Stage+Rail / 1×2 / 2×2 / 2×3）" : "Cycle layout (Stage+Rail / 1×2 / 2×2 / 2×3)"),
                new("B", zh ? "为当前主舞台添加书签" : "Bookmark active tile at timestamp"),
                new("M", zh ? "全部静音 / 恢复音频" : "Mute all / restore active audio"),
                new("Esc", zh ? "关闭抽屉与弹窗" : "Dismiss overlays & dialogs"),
                new("?", zh ? "显示快捷键" : "Show keyboard shortcuts"),
            ]);

        var web = new ShortcutCategory(
            zh ? "网页频道与导航" : "Web Channels & Navigation",
            [
                new("Ctrl+F", zh ? "在页面内查找 / 搜索列表" : "Find in page / focus search"),
                new("Ctrl+1–9", zh ? "快速切换侧栏频道" : "Quick-switch sidebar items"),
                new("Alt+← / Alt+→", zh ? "后退 / 前进" : "Navigate Back / Forward"),
                new("F5", zh ? "刷新当前页面" : "Reload current page"),
                new("Ctrl+,", zh ? "打开设置" : "Open Settings"),
                new("Ctrl+Alt+Shift+H", zh ? "显示 / 隐藏私密频道" : "Reveal / Hide Secret channels"),
            ]);

        return focus.ToLowerInvariant() switch
        {
            "videowall" => [wall, cinema, web],
            _ => [cinema, wall, web],
        };
    }

    public static async Task ShowAsync(XamlRoot xamlRoot, string focus = "all")
    {
        bool zh = LocalizedStrings.IsChinese;
        var rootStack = new StackPanel { Spacing = 14, MinWidth = 500 };

        foreach (var category in BuildCatalog(focus))
        {
            var section = new StackPanel { Spacing = 6 };
            section.Children.Add(new TextBlock
            {
                Text = category.Title,
                Style = (Style)Application.Current.Resources["BodyStrongTextBlockStyle"],
                Foreground = (Brush)Application.Current.Resources["AccentTextFillColorPrimaryBrush"],
            });

            var card = new Border
            {
                CornerRadius = new CornerRadius(10),
                Background = (Brush)Application.Current.Resources["SubtleFillColorSecondaryBrush"],
                BorderBrush = (Brush)Application.Current.Resources["CardStrokeColorDefaultBrush"],
                BorderThickness = new Thickness(1),
                Padding = new Thickness(12, 8, 12, 8),
            };
            var rows = new StackPanel { Spacing = 6 };
            foreach (var entry in category.Items)
            {
                var row = new Grid { ColumnSpacing = 12 };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                var desc = new TextBlock
                {
                    Text = entry.Description,
                    Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"],
                    VerticalAlignment = VerticalAlignment.Center,
                };
                var keyCap = new Border
                {
                    CornerRadius = new CornerRadius(5),
                    Background = (Brush)Application.Current.Resources["CardBackgroundFillColorDefaultBrush"],
                    BorderBrush = (Brush)Application.Current.Resources["ControlStrokeColorDefaultBrush"],
                    BorderThickness = new Thickness(1),
                    Padding = new Thickness(8, 2, 8, 2),
                    Child = new TextBlock
                    {
                        Text = entry.Keys,
                        FontFamily = new FontFamily("Consolas"),
                        Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"],
                        VerticalAlignment = VerticalAlignment.Center,
                    },
                };
                Grid.SetColumn(desc, 0);
                Grid.SetColumn(keyCap, 1);
                row.Children.Add(desc);
                row.Children.Add(keyCap);
                rows.Children.Add(row);
            }
            card.Child = rows;
            section.Children.Add(card);
            rootStack.Children.Add(section);
        }

        var dialog = new ContentDialog
        {
            Title = zh ? "键盘快捷键" : "Keyboard Shortcuts",
            Content = new ScrollViewer
            {
                MaxHeight = 460,
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                Content = rootStack,
            },
            CloseButtonText = LocalizedStrings.Get("panel_close", zh ? "关闭" : "Close"),
            DefaultButton = ContentDialogButton.Close,
            XamlRoot = xamlRoot,
        };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetAutomationId(dialog, "KeyboardShortcutsDialog");
        await dialog.ShowAsync();
    }
}
