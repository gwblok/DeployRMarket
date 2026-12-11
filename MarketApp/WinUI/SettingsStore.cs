using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace DeployRMarket;

public sealed class SettingsStore
{
    public string DataRoot { get; }
    public string SettingsPath => Path.Combine(DataRoot, "settings.json");
    public string CatalogPath => Path.Combine(DataRoot, "StepDefinitions.json");

    public SettingsStore(string dataRoot)
    {
        DataRoot = dataRoot;
        Directory.CreateDirectory(DataRoot);
    }

    public MarketSettings Load()
    {
        var settings = File.Exists(SettingsPath)
            ? JsonSerializer.Deserialize<MarketSettings>(File.ReadAllText(SettingsPath), MarketJson.Options)
                ?? throw new InvalidDataException("The settings file contains no settings.")
            : new MarketSettings { DownloadPath = Path.Combine(DataRoot, "Downloads") };
        if (settings.Server is null || settings.DownloadPath is null || settings.ModulePath is null ||
            settings.Theme is null || settings.ProtectedPasscode is null)
            throw new InvalidDataException("Settings text values cannot be null.");
        return settings;
    }

    public void Save(MarketSettings settings, string passcode)
    {
        if (string.IsNullOrWhiteSpace(settings.DownloadPath) || !Path.IsPathFullyQualified(settings.DownloadPath))
            throw new InvalidDataException("Download folder must be an absolute path.");
        if (string.IsNullOrWhiteSpace(settings.ModulePath))
            throw new InvalidDataException("Enter the DeployR.Utility module path.");
        settings.ProtectedPasscode = settings.SavePasscode && passcode.Length > 0 ? Protect(passcode) : "";
        var temporary = SettingsPath + ".tmp";
        File.WriteAllText(temporary, JsonSerializer.Serialize(settings, MarketJson.Options), new UTF8Encoding(false));
        File.Move(temporary, SettingsPath, overwrite: true);
    }

    public string RestorePasscode(MarketSettings settings)
    {
        if (!settings.SavePasscode || settings.ProtectedPasscode.Length == 0) return "";
        var encrypted = Convert.FromHexString(settings.ProtectedPasscode);
        var bytes = ProtectedData.Unprotect(encrypted, null, DataProtectionScope.CurrentUser);
        try { return Encoding.Unicode.GetString(bytes); }
        finally { CryptographicOperations.ZeroMemory(bytes); }
    }

    private static string Protect(string passcode)
    {
        // PowerShell's ConvertFrom-SecureString uses this same DPAPI/UTF-16 hex format.
        var bytes = Encoding.Unicode.GetBytes(passcode);
        try { return Convert.ToHexString(ProtectedData.Protect(bytes, null, DataProtectionScope.CurrentUser)).ToLowerInvariant(); }
        finally { CryptographicOperations.ZeroMemory(bytes); }
    }
}
