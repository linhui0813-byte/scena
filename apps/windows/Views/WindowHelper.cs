using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;

namespace Scena.Windows.Views;

internal static class WindowHelper
{
    public static MainWindow? MainWindow { get; set; }
}

public static class ImageSourceHelper
{
    public static ImageSource? FromUrlOrPath(string? value) => CreateBitmap(value, decodePixelWidth: 0);

    /// <summary>
    /// Hardware-accelerated blurred atmospheric backdrop via low-res bilinear upscaling (zero Win2D dependency).
    /// </summary>
    public static ImageSource? FromUrlOrPathBlurred(string? value) => CreateBitmap(value, decodePixelWidth: 28);

    private static ImageSource? CreateBitmap(string? value, int decodePixelWidth)
    {
        if (string.IsNullOrWhiteSpace(value))
        {
            return null;
        }
        try
        {
            Uri? uri = null;
            if (Uri.TryCreate(value, UriKind.Absolute, out var parsed) && parsed.Scheme is "https" or "http" or "file" or "ms-appx")
            {
                uri = parsed;
            }
            else if (Path.IsPathRooted(value) && File.Exists(value))
            {
                uri = new Uri(value);
            }
            if (uri is null)
            {
                return null;
            }
            var bmp = new BitmapImage(uri);
            if (decodePixelWidth > 0)
            {
                bmp.DecodePixelType = DecodePixelType.Logical;
                bmp.DecodePixelWidth = decodePixelWidth;
            }
            return bmp;
        }
        catch
        {
            // Leave placeholder glyph visible on invalid artwork URI.
        }
        return null;
    }
}
