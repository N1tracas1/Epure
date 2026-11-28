using System.Globalization;
using System.Text.Json;
using Microsoft.Win32;

namespace Epure.Core;

/// Extension d’un navigateur. `ManagePage` : adresse de sa page de gestion, à coller dans le navigateur.
/// `Policy` : imposée par une stratégie (seul l’administrateur du PC peut la retirer).
public sealed record BrowserExtension(string Browser, string Profile, string Id, string Name, bool Enabled, bool Policy, bool Unpacked, string Folder, string ManagePage, string? Exe);

/// Lecture seule : Épure ne modifie jamais les fichiers d’un navigateur (il les protège et les réécrit),
/// il envoie l’utilisateur sur la page des extensions.
public static class BrowserExtensions
{
    /// Navigateurs Chromium : nom, schéma de leurs pages internes, dossier des profils, programme.
    static readonly (string Name, string Scheme, Func<WinEnv, string> Root, bool SingleProfile, string Exe)[] Chromium =
    [
        ("Google Chrome", "chrome", e => Path.Combine(e.Local, "Google", "Chrome", "User Data"), false, "chrome.exe"),
        ("Microsoft Edge", "edge", e => Path.Combine(e.Local, "Microsoft", "Edge", "User Data"), false, "msedge.exe"),
        ("Brave", "brave", e => Path.Combine(e.Local, "BraveSoftware", "Brave-Browser", "User Data"), false, "brave.exe"),
        ("Vivaldi", "vivaldi", e => Path.Combine(e.Local, "Vivaldi", "User Data"), false, "vivaldi.exe"),
        ("Opera", "opera", e => Path.Combine(e.Roaming, "Opera Software", "Opera Stable"), true, "opera.exe"),
    ];

    /// Emplacements Firefox des extensions installées par l’utilisateur ou un programme (pas celles de Firefox lui-même).
    static readonly string[] FirefoxUserLocations = ["app-profile", "app-system-user", "app-global", "app-system-local", "app-system-share", "winreg-app-user", "winreg-app-global"];

    static readonly JsonDocumentOptions Lenient = new() { AllowTrailingCommas = true, CommentHandling = JsonCommentHandling.Skip };

    public static List<BrowserExtension> Read(WinEnv env)
    {
        var list = new List<BrowserExtension>();
        foreach (var browser in Chromium)
        {
            var root = browser.Root(env);
            if (!Directory.Exists(root)) continue;
            var exe = ExePath(browser.Exe) ?? Existing(Path.Combine(Path.GetDirectoryName(root)!, "Application", browser.Exe));
            foreach (var (folder, profile) in ChromiumProfiles(root, browser.SingleProfile))
                list.AddRange(ChromiumProfile(browser.Name, browser.Scheme, exe, folder, profile));
        }
        list.AddRange(Firefox(env));
        return list;
    }

    static List<(string Folder, string Name)> ChromiumProfiles(string root, bool single)
    {
        if (single) return [(root, "")];
        var result = new List<(string, string)>();
        using var state = Load(Path.Combine(root, "Local State"));
        if (state is not null && state.RootElement.TryGetProperty("profile", out var profile) && profile.TryGetProperty("info_cache", out var cache) && cache.ValueKind == JsonValueKind.Object)
            foreach (var entry in cache.EnumerateObject()) result.Add((Path.Combine(root, entry.Name), Text(entry.Value, "name") ?? entry.Name));
        if (result.Count == 0 && Directory.Exists(Path.Combine(root, "Default"))) result.Add((Path.Combine(root, "Default"), ""));
        return result;
    }

    static List<BrowserExtension> ChromiumProfile(string browser, string scheme, string? exe, string folder, string profile)
    {
        // Sous Windows, la liste est dans « Secure Preferences » (protégée) ; sur un PC d’entreprise, dans « Preferences ».
        using var preferences = Load(Path.Combine(folder, "Preferences"));
        using var secure = Load(Path.Combine(folder, "Secure Preferences"));
        var settings = new Dictionary<string, JsonElement>(StringComparer.Ordinal);
        foreach (var document in new[] { preferences, secure })
            if (document is not null && document.RootElement.TryGetProperty("extensions", out var extensions) && extensions.TryGetProperty("settings", out var all) && all.ValueKind == JsonValueKind.Object)
                foreach (var entry in all.EnumerateObject())
                    if (Text(entry.Value, "path") is not null && entry.Value.TryGetProperty("location", out var l) && l.ValueKind == JsonValueKind.Number)
                        settings[entry.Name] = entry.Value;

        var list = new List<BrowserExtension>();
        foreach (var (id, entry) in settings)
        {
            var location = entry.GetProperty("location").GetInt32();
            if (location is 5 or 10 || Flag(entry, "was_installed_by_default")) continue; // intégrées au navigateur
            var path = Text(entry, "path")!;
            var extensionFolder = Path.IsPathRooted(path) ? path : Path.Combine(folder, "Extensions", Scanner.Native(path));
            using var onDisk = entry.TryGetProperty("manifest", out _) ? null : Load(Path.Combine(extensionFolder, "manifest.json")); // non empaquetée
            var manifest = onDisk?.RootElement ?? (entry.TryGetProperty("manifest", out var m) ? m : default);
            if (manifest.ValueKind != JsonValueKind.Object || manifest.TryGetProperty("theme", out _) || manifest.TryGetProperty("app", out _)) continue;
            var name = Localize(Text(manifest, "name") ?? Text(manifest, "short_name"), extensionFolder, Text(manifest, "default_locale")) ?? id;
            list.Add(new BrowserExtension(browser, profile, id, Shorten(name), ChromiumEnabled(entry), location is 7 or 9, location is 4 or 8,
                extensionFolder, $"{scheme}://extensions/?id={id}", exe));
        }
        return list;
    }

    /// Depuis 2025, `disable_reasons` est une liste (vide = activée) ; avant, un nombre (0 = activée) et `state` (1 = activée).
    public static bool ChromiumEnabled(JsonElement entry)
    {
        if (entry.TryGetProperty("disable_reasons", out var reasons))
            return reasons.ValueKind switch { JsonValueKind.Array => reasons.GetArrayLength() == 0, JsonValueKind.Number => reasons.GetInt64() == 0, _ => true };
        return !entry.TryGetProperty("state", out var state) || state.ValueKind != JsonValueKind.Number || state.GetInt32() == 1;
    }

    /// « __MSG_appName__ » → le nom traduit, dans la langue d’Épure si l’extension la connaît.
    public static string? Localize(string? raw, string folder, string? defaultLocale)
    {
        if (raw is null || !raw.StartsWith("__MSG_", StringComparison.Ordinal) || !raw.EndsWith("__", StringComparison.Ordinal)) return raw;
        var key = raw[6..^2];
        var ui = CultureInfo.CurrentUICulture;
        foreach (var locale in new[] { ui.Name.Replace('-', '_'), ui.TwoLetterISOLanguageName, defaultLocale, "en" }.Where(l => !string.IsNullOrEmpty(l)).Distinct())
        {
            using var messages = Load(Path.Combine(folder, "_locales", locale!, "messages.json"));
            if (messages?.RootElement.ValueKind != JsonValueKind.Object) continue;
            foreach (var entry in messages.RootElement.EnumerateObject())
                if (entry.Name.Equals(key, StringComparison.OrdinalIgnoreCase) && Text(entry.Value, "message") is { Length: > 0 } message) return message;
        }
        return null;
    }

    /// Un nom choisi par l’auteur de l’extension : on le raccourcit, on ne s’y fie jamais.
    static string Shorten(string name) => name.Length > 60 ? name[..59] + "…" : name;

    static List<BrowserExtension> Firefox(WinEnv env)
    {
        var list = new List<BrowserExtension>();
        var root = Path.Combine(env.Roaming, "Mozilla", "Firefox");
        string[] lines;
        try { lines = File.ReadAllLines(Path.Combine(root, "profiles.ini")); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return list; }
        var exe = ExePath("firefox.exe");
        string? name = null, path = null;
        var relative = true;
        void Flush()
        {
            if (path is not null) list.AddRange(FirefoxProfile(relative ? Path.Combine(root, Scanner.Native(path.Replace('/', '\\'))) : path, name ?? "", exe));
            name = path = null;
            relative = true;
        }
        foreach (var line in lines.Select(l => l.Trim()))
        {
            if (line.StartsWith('[')) Flush();
            else if (line.StartsWith("Name=", StringComparison.OrdinalIgnoreCase)) name = line[5..];
            else if (line.StartsWith("Path=", StringComparison.OrdinalIgnoreCase)) path = line[5..];
            else if (line.StartsWith("IsRelative=", StringComparison.OrdinalIgnoreCase)) relative = line[11..] != "0";
        }
        Flush();
        return list;
    }

    static List<BrowserExtension> FirefoxProfile(string folder, string profile, string? exe)
    {
        using var document = Load(Path.Combine(folder, "extensions.json"));
        if (document is null || !document.RootElement.TryGetProperty("addons", out var addons) || addons.ValueKind != JsonValueKind.Array) return [];
        var list = new List<BrowserExtension>();
        foreach (var addon in addons.EnumerateArray())
        {
            if (Text(addon, "type") != "extension" || !FirefoxUserLocations.Contains(Text(addon, "location")) || Flag(addon, "hidden")) continue;
            var id = Text(addon, "id") ?? "";
            var name = addon.TryGetProperty("defaultLocale", out var locale) ? Text(locale, "name") : null;
            var enabled = addon.TryGetProperty("active", out var active) && active.ValueKind is JsonValueKind.True or JsonValueKind.False
                ? active.GetBoolean() : !Flag(addon, "userDisabled") && !Flag(addon, "appDisabled");
            list.Add(new BrowserExtension("Mozilla Firefox", profile, id, Shorten(name ?? id), enabled, false, false, Text(addon, "path") ?? "", "about:addons", exe));
        }
        return list;
    }

    /// Les navigateurs refusent leurs pages internes en ligne de commande : l’adresse est copiée par l’appelant,
    /// puis le navigateur s’ouvre par l’Explorateur, sans les droits d’administrateur d’Épure.
    public static bool Open(BrowserExtension extension) =>
        OperatingSystem.IsWindows() && extension.Exe is { } exe && Shell.Start(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows), "explorer.exe"), $"\"{exe}\"") is not null;

    static string? ExePath(string exe)
    {
        if (!OperatingSystem.IsWindows()) return null;
        foreach (var hive in new[] { Registry.CurrentUser, Registry.LocalMachine })
        {
            using var key = hive.OpenSubKey($@"SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\{exe}");
            if (key?.GetValue(null) is string path && Existing(path.Trim('"')) is { } found) return found;
        }
        return null;
    }

    static string? Existing(string path) => File.Exists(path) ? path : null;

    /// Les navigateurs remplacent ces fichiers d’un coup sans les verrouiller : on partage tout et on réessaie une fois.
    static JsonDocument? Load(string path)
    {
        for (var attempt = 0; attempt < 2; attempt++)
        {
            try
            {
                using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
                return JsonDocument.Parse(stream, Lenient);
            }
            catch (Exception e) when (e is FileNotFoundException or DirectoryNotFoundException or UnauthorizedAccessException or JsonException) { return null; }
            catch (IOException) { Thread.Sleep(100); }
        }
        return null;
    }

    static string? Text(JsonElement element, string key) =>
        element.ValueKind == JsonValueKind.Object && element.TryGetProperty(key, out var value) && value.ValueKind == JsonValueKind.String ? value.GetString() : null;

    static bool Flag(JsonElement element, string key) =>
        element.ValueKind == JsonValueKind.Object && element.TryGetProperty(key, out var value) && value.ValueKind == JsonValueKind.True;
}
