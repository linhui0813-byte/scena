using Microsoft.Win32;

namespace Scena.Windows.Services;

/// <summary>
/// Opt-in unpackaged <c>scena://</c> protocol registration strictly under HKCU.
/// Never invoked automatically; only runs when <c>--register-protocol</c> or
/// <c>--unregister-protocol</c> is passed explicitly.
/// </summary>
public static class ProtocolRegistration
{
    private const string SubKey = @"Software\Classes\scena";

    public static bool HandleCliFlagIfPresent(IReadOnlyList<string> args)
    {
        if (!OperatingSystem.IsWindows())
        {
            return false;
        }

        bool register = args.Any(a => string.Equals(a, "--register-protocol", StringComparison.OrdinalIgnoreCase));
        bool unregister = args.Any(a => string.Equals(a, "--unregister-protocol", StringComparison.OrdinalIgnoreCase));
        if (!register && !unregister)
        {
            return false;
        }

        if (unregister)
        {
            Registry.CurrentUser.DeleteSubKeyTree(SubKey, throwOnMissingSubKey: false);
            return true;
        }

        string? exePath = Environment.ProcessPath;
        if (string.IsNullOrWhiteSpace(exePath))
        {
            return false;
        }

        using var root = Registry.CurrentUser.CreateSubKey(SubKey, writable: true);
        root.SetValue(string.Empty, "URL:Scena Protocol");
        root.SetValue("URL Protocol", string.Empty);
        using (var iconKey = root.CreateSubKey("DefaultIcon", writable: true))
        {
            iconKey.SetValue(string.Empty, $"\"{exePath}\",0");
        }
        using (var cmdKey = root.CreateSubKey(@"shell\open\command", writable: true))
        {
            cmdKey.SetValue(string.Empty, $"\"{exePath}\" -- \"%1\"");
        }
        return true;
    }
}
