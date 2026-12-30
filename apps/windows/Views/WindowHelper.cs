using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;

namespace Scena.Windows.Views;

internal static class WindowHelper
{
    public static MainWindow? MainWindow { get; set; }
}

public static class ImageSourceHelper
{
    public static ImageSource? FromUrlOrPath(string? value)
    {
        if (string.IsNullOrWhiteSpace(value))
        {
            return null;
        }
        try
        {
            if (Uri.TryCreate(value, UriKind.Absolute, out var uri) && uri.Scheme is "https" or "http" or "file" or "ms-appx")
            {
                return new BitmapImage(uri);
            }
            if (Path.IsPathRooted(value) && File.Exists(value))
            {
                return new BitmapImage(new Uri(value));
            }
        }
        catch
        {
            // Leave placeholder glyph visible on invalid artwork URI.
        }
        return null;
    }
}
