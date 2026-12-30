using System.Collections.Concurrent;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;

namespace Scena.Windows.Services;

/// <summary>
/// Minimal zero-dependency secret store using Windows DPAPI (<c>CryptProtectData</c> / <c>CryptUnprotectData</c>)
/// scoped to <c>CurrentUser</c>. Falls back to process memory on non-Windows unit-test runners.
/// Secrets are never logged, formatted into errors, or written as plaintext.
/// </summary>
public interface ISecretStore
{
    string? Get(string account);
    bool Set(string account, string value);
    bool Delete(string account);
    bool Has(string account);
}

public sealed class LocalSecretStore : ISecretStore
{
    public const string TmdbApiKeyAccount = "tmdb_api_key";
    public const string DoubanTokenAccount = "douban_bearer_token";

    private static readonly byte[] Entropy = Encoding.UTF8.GetBytes("Scena.Windows.Secrets.v1");
    private readonly string _secretsDir;
    private readonly ConcurrentDictionary<string, string> _memoryFallback = new(StringComparer.OrdinalIgnoreCase);

    public LocalSecretStore(string supportDirectory)
    {
        _secretsDir = Path.Combine(supportDirectory, "secrets");
    }

    public bool Has(string account)
    {
        string? value = Get(account);
        return !string.IsNullOrEmpty(value);
    }

    public string? Get(string account)
    {
        string key = SanitizeAccount(account);
        if (!OperatingSystem.IsWindows())
        {
            return _memoryFallback.TryGetValue(key, out string? memVal) ? memVal : null;
        }

        string path = Path.Combine(_secretsDir, key + ".bin");
        if (!File.Exists(path))
        {
            return null;
        }

        try
        {
            byte[] encrypted = File.ReadAllBytes(path);
            byte[]? plaintext = DpapiUnprotect(encrypted);
            if (plaintext is null || plaintext.Length == 0)
            {
                return null;
            }
            try
            {
                string decoded = Encoding.UTF8.GetString(plaintext).Trim();
                return string.IsNullOrEmpty(decoded) ? null : decoded;
            }
            finally
            {
                CryptographicOperations.ZeroMemory(plaintext);
            }
        }
        catch
        {
            return null;
        }
    }

    public bool Set(string account, string value)
    {
        string key = SanitizeAccount(account);
        string cleaned = value?.Trim() ?? string.Empty;
        if (string.IsNullOrEmpty(cleaned))
        {
            return Delete(account);
        }

        if (!OperatingSystem.IsWindows())
        {
            _memoryFallback[key] = cleaned;
            return true;
        }

        byte[] raw = Encoding.UTF8.GetBytes(cleaned);
        try
        {
            byte[]? protectedBytes = DpapiProtect(raw);
            if (protectedBytes is null)
            {
                return false;
            }
            Directory.CreateDirectory(_secretsDir);
            string target = Path.Combine(_secretsDir, key + ".bin");
            string tmp = $"{target}.{Guid.NewGuid():N}.tmp";
            File.WriteAllBytes(tmp, protectedBytes);
            File.Move(tmp, target, overwrite: true);
            return true;
        }
        catch
        {
            return false;
        }
        finally
        {
            CryptographicOperations.ZeroMemory(raw);
        }
    }

    public bool Delete(string account)
    {
        string key = SanitizeAccount(account);
        if (!OperatingSystem.IsWindows())
        {
            _memoryFallback.TryRemove(key, out _);
            return true;
        }

        string path = Path.Combine(_secretsDir, key + ".bin");
        try
        {
            if (File.Exists(path))
            {
                File.Delete(path);
            }
            return true;
        }
        catch
        {
            return false;
        }
    }

    private static string SanitizeAccount(string account)
    {
        byte[] hash = SHA256.HashData(Encoding.UTF8.GetBytes((account ?? "default").Trim().ToLowerInvariant()));
        return Convert.ToHexString(hash)[..24].ToLowerInvariant();
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct DataBlob
    {
        public uint cbData;
        public IntPtr pbData;
    }

    private const uint CryptProtectUiForbidden = 0x1;

    [DllImport("crypt32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool CryptProtectData(
        ref DataBlob pDataIn,
        string? szDataDescr,
        ref DataBlob pOptionalEntropy,
        IntPtr pvReserved,
        IntPtr pPromptStruct,
        uint dwFlags,
        out DataBlob pDataOut);

    [DllImport("crypt32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool CryptUnprotectData(
        ref DataBlob pDataIn,
        IntPtr ppszDataDescr,
        ref DataBlob pOptionalEntropy,
        IntPtr pvReserved,
        IntPtr pPromptStruct,
        uint dwFlags,
        out DataBlob pDataOut);

    [DllImport("kernel32.dll")]
    private static extern IntPtr LocalFree(IntPtr hMem);

    private static unsafe byte[]? DpapiProtect(byte[] plaintext)
    {
        fixed (byte* inPtr = plaintext)
        fixed (byte* entPtr = Entropy)
        {
            var inBlob = new DataBlob { cbData = (uint)plaintext.Length, pbData = (IntPtr)inPtr };
            var entBlob = new DataBlob { cbData = (uint)Entropy.Length, pbData = (IntPtr)entPtr };
            if (!CryptProtectData(ref inBlob, "Scena", ref entBlob, IntPtr.Zero, IntPtr.Zero, CryptProtectUiForbidden, out var outBlob))
            {
                return null;
            }
            try
            {
                byte[] output = new byte[outBlob.cbData];
                Marshal.Copy(outBlob.pbData, output, 0, output.Length);
                return output;
            }
            finally
            {
                if (outBlob.pbData != IntPtr.Zero) LocalFree(outBlob.pbData);
            }
        }
    }

    private static unsafe byte[]? DpapiUnprotect(byte[] ciphertext)
    {
        fixed (byte* inPtr = ciphertext)
        fixed (byte* entPtr = Entropy)
        {
            var inBlob = new DataBlob { cbData = (uint)ciphertext.Length, pbData = (IntPtr)inPtr };
            var entBlob = new DataBlob { cbData = (uint)Entropy.Length, pbData = (IntPtr)entPtr };
            if (!CryptUnprotectData(ref inBlob, IntPtr.Zero, ref entBlob, IntPtr.Zero, IntPtr.Zero, CryptProtectUiForbidden, out var outBlob))
            {
                return null;
            }
            try
            {
                byte[] output = new byte[outBlob.cbData];
                Marshal.Copy(outBlob.pbData, output, 0, output.Length);
                return output;
            }
            finally
            {
                if (outBlob.pbData != IntPtr.Zero) LocalFree(outBlob.pbData);
            }
        }
    }
}

public sealed class InMemorySecretStore : ISecretStore
{
    private readonly ConcurrentDictionary<string, string> _items = new(StringComparer.OrdinalIgnoreCase);
    public string? Get(string account) => _items.TryGetValue(account, out var v) ? v : null;
    public bool Set(string account, string value)
    {
        if (string.IsNullOrWhiteSpace(value)) { _items.TryRemove(account, out _); return true; }
        _items[account] = value.Trim();
        return true;
    }
    public bool Delete(string account) { _items.TryRemove(account, out _); return true; }
    public bool Has(string account) => _items.ContainsKey(account);
}
