using System.Globalization;
using System.Xml.Linq;

namespace Scena.Windows.Services;

/// <summary>
/// Resolves Spina-generated <c>Resources.resw</c> keys cleanly on both MSIX and unpackaged launches.
/// Uses <c>ResourceLoader</c> when available in Windows App SDK, falling back to the staged
/// <c>Strings/&lt;lang&gt;/Resources.resw</c> XML and then the explicit caller fallback string.
/// </summary>
public static class LocalizedStrings
{
    private static readonly Lazy<Dictionary<string, string>> ReswFallback = new(LoadReswTable);

    public static bool IsChinese =>
        CultureInfo.CurrentUICulture.Name.StartsWith("zh", StringComparison.OrdinalIgnoreCase);

    public static string SettingsTitle => Get("nav_settings", IsChinese ? "设置" : "Settings");

    public static string Get(string key, string fallback)
    {
        if (OperatingSystem.IsWindows())
        {
            try
            {
                string? value = TryMrtLookup(key);
                if (!string.IsNullOrWhiteSpace(value))
                {
                    return value;
                }
            }
            catch
            {
                // Fall back to direct RESW XML table on unpackaged shells without initialized MRT.
            }
        }

        if (ReswFallback.Value.TryGetValue(key, out string? reswValue) && !string.IsNullOrWhiteSpace(reswValue))
        {
            return reswValue;
        }

        return fallback;
    }

    private static string? TryMrtLookup(string key)
    {
        var type = Type.GetType("Microsoft.Windows.ApplicationModel.Resources.ResourceLoader, Microsoft.Windows.ApplicationModel.Resources.Projection");
        if (type is null)
        {
            return null;
        }
        object? loader = Activator.CreateInstance(type);
        var method = type.GetMethod("GetString", [typeof(string)]);
        return method?.Invoke(loader, [key]) as string;
    }

    private static Dictionary<string, string> LoadReswTable()
    {
        var table = new Dictionary<string, string>(StringComparer.Ordinal);
        string culture = CultureInfo.CurrentUICulture.Name.StartsWith("zh", StringComparison.OrdinalIgnoreCase)
            ? "zh-Hans"
            : "en-US";

        string[] candidates =
        [
            Path.Combine(AppContext.BaseDirectory, "Strings", culture, "Resources.resw"),
            Path.Combine(AppContext.BaseDirectory, "Generated", "Strings", culture, "Resources.resw"),
            Path.Combine(AppContext.BaseDirectory, "Strings", "en-US", "Resources.resw"),
            Path.Combine(AppContext.BaseDirectory, "Generated", "Strings", "en-US", "Resources.resw"),
        ];

        string? path = candidates.FirstOrDefault(File.Exists);
        if (path is null)
        {
            return table;
        }

        try
        {
            var doc = XDocument.Load(path);
            foreach (var data in doc.Descendants("data"))
            {
                string? name = data.Attribute("name")?.Value;
                string? val = data.Element("value")?.Value;
                if (!string.IsNullOrWhiteSpace(name) && val is not null)
                {
                    table[name] = val;
                }
            }
        }
        catch
        {
            // Keep English caller fallbacks on malformed RESW.
        }

        return table;
    }
}
