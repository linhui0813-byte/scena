using System.Globalization;
using System.Reflection;
using System.Xml.Linq;
using Scena.Windows.Models;

namespace Scena.Windows.Services;

/// <summary>
/// Resolves Spina-generated <c>Resources.resw</c> keys cleanly on both MSIX and unpackaged launches.
/// Caches <c>ResourceLoader</c> once per process (zero per-lookup reflection) and falls back to the
/// staged <c>Strings/&lt;lang&gt;/Resources.resw</c> XML and then the explicit caller fallback string.
/// </summary>
public static class LocalizedStrings
{
    private sealed record MrtHandle(object Loader, MethodInfo GetStringMethod);

    private static readonly CultureInfo _originalUiCulture = CultureInfo.CurrentUICulture;
    private static readonly Lazy<MrtHandle?> CachedMrt = new(CreateMrtHandle);
    private static readonly Lazy<Dictionary<string, string>> ReswFallback = new(LoadReswTable);
    private static string _languageOverride = "system";

    public static string LanguageOverride => _languageOverride;
    public static event Action? LanguageChanged;

    public static void SetLanguageOverride(string? value)
    {
        string normalized = AppPreferences.NormalizeUiLanguage(value);
        _languageOverride = normalized;
        var culture = normalized switch
        {
            "zh-Hans" => CultureInfo.GetCultureInfo("zh-Hans"),
            "en" => CultureInfo.GetCultureInfo("en-US"),
            _ => _originalUiCulture,
        };
        CultureInfo.DefaultThreadCurrentUICulture = culture;
        CultureInfo.CurrentUICulture = culture;
        LanguageChanged?.Invoke();
    }

    public static bool IsChinese => _languageOverride switch
    {
        "zh-Hans" => true,
        "en" => false,
        _ => CultureInfo.CurrentUICulture.Name.StartsWith("zh", StringComparison.OrdinalIgnoreCase),
    };

    public static string SettingsTitle => Get("nav_settings", "Settings");

    public static string Get(string key, string fallback)
    {
        if (_languageOverride != "system")
        {
            var overrideTable = _languageOverride == "zh-Hans" ? ReswZh.Value : ReswEn.Value;
            if (overrideTable.TryGetValue(key, out string? overrideValue) && !string.IsNullOrWhiteSpace(overrideValue))
            {
                return overrideValue;
            }
            return fallback;
        }

        if (OperatingSystem.IsWindows())
        {
            var mrt = CachedMrt.Value;
            if (mrt is not null)
            {
                try
                {
                    if (mrt.GetStringMethod.Invoke(mrt.Loader, [key]) is string value
                        && !string.IsNullOrWhiteSpace(value))
                    {
                        return value;
                    }
                }
                catch
                {
                    // Fall back to direct RESW XML table when MRT returns errors.
                }
            }
        }

        if (ReswFallback.Value.TryGetValue(key, out string? reswValue) && !string.IsNullOrWhiteSpace(reswValue))
        {
            return reswValue;
        }

        return fallback;
    }

    /// <summary>
    /// Formats a localized <c>.NET</c> template string (<c>{0}</c>, <c>{1}</c>, ...) safely.
    /// </summary>
    public static string Format(string key, string fallback, params object[] args)
    {
        string template = Get(key, fallback);
        if (args.Length == 0)
        {
            return template;
        }
        try
        {
            return string.Format(CultureInfo.CurrentCulture, template, args);
        }
        catch (FormatException)
        {
            try
            {
                return string.Format(CultureInfo.CurrentCulture, fallback, args);
            }
            catch (FormatException)
            {
                return fallback;
            }
        }
    }

    private static MrtHandle? CreateMrtHandle()
    {
        if (!OperatingSystem.IsWindows())
        {
            return null;
        }
        try
        {
            var type = Type.GetType(
                "Microsoft.Windows.ApplicationModel.Resources.ResourceLoader, Microsoft.Windows.ApplicationModel.Resources.Projection");
            if (type is null)
            {
                return null;
            }
            var method = type.GetMethod("GetString", [typeof(string)]);
            if (method is null)
            {
                return null;
            }
            object? loader = Activator.CreateInstance(type);
            return loader is null ? null : new MrtHandle(loader, method);
        }
        catch
        {
            return null;
        }
    }

    private static Dictionary<string, string> LoadReswTable()
    {
        string culture = "en-US";
        if (IsChinese)
        {
            culture = "zh-Hans";
        }
        return LoadReswTableForCulture(culture, allowRepoWalk: false);
    }

    private static readonly Lazy<Dictionary<string, string>> ReswZh = new(() => LoadReswTableForCulture("zh-Hans", allowRepoWalk: true));
    private static readonly Lazy<Dictionary<string, string>> ReswEn = new(() => LoadReswTableForCulture("en-US", allowRepoWalk: true));

    public static string GetForLanguage(bool useChinese, string key, string fallback)
    {
        var table = useChinese ? ReswZh.Value : ReswEn.Value;
        if (table.TryGetValue(key, out string? val) && !string.IsNullOrWhiteSpace(val))
        {
            return val;
        }
        return fallback;
    }

    public static string FormatForLanguage(bool useChinese, string key, string fallback, params object[] args)
    {
        string template = GetForLanguage(useChinese, key, fallback);
        if (args.Length == 0) return template;
        try { return string.Format(CultureInfo.CurrentCulture, template, args); }
        catch (FormatException) { return fallback; }
    }

    private static Dictionary<string, string> LoadReswTableForCulture(string culture, bool allowRepoWalk)
    {
        var table = new Dictionary<string, string>(StringComparer.Ordinal);

        var candidates = new List<string>
        {
            Path.Combine(AppContext.BaseDirectory, "Strings", culture, "Resources.resw"),
            Path.Combine(AppContext.BaseDirectory, "Generated", "Strings", culture, "Resources.resw"),
            Path.Combine(AppContext.BaseDirectory, "Strings", "en-US", "Resources.resw"),
            Path.Combine(AppContext.BaseDirectory, "Generated", "Strings", "en-US", "Resources.resw"),
        };

        if (allowRepoWalk)
        {
            DirectoryInfo? dir = new(AppContext.BaseDirectory);
            for (int i = 0; i < 8 && dir is not null; i++)
            {
                candidates.Add(Path.Combine(dir.FullName, "Generated", "Strings", culture, "Resources.resw"));
                candidates.Add(Path.Combine(dir.FullName, "apps", "windows", "Generated", "Strings", culture, "Resources.resw"));
                dir = dir.Parent;
            }
        }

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
