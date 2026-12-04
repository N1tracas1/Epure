using Microsoft.Win32;

namespace Epure.Core;

/// Après une désinstallation : fichiers de configuration (PowerShell, outils, MCP) et PATH de l’utilisateur qui citent encore l’app.
/// Lecture seule : Épure donne le fichier et la ligne, jamais le contenu, et n’y touche pas. `Line` 0 : la variable PATH.
public sealed record ConfigHit(string File, int Line);

public static class ConfigReferences
{
    public static IEnumerable<string> Files(WinEnv env) =>
    [
        Path.Combine(env.Documents, "PowerShell", "Microsoft.PowerShell_profile.ps1"),
        Path.Combine(env.Documents, "PowerShell", "profile.ps1"),
        Path.Combine(env.Documents, "WindowsPowerShell", "Microsoft.PowerShell_profile.ps1"),
        Path.Combine(env.Home, ".bashrc"),
        Path.Combine(env.Home, ".claude.json"),
        Path.Combine(env.Home, ".cursor", "mcp.json"),
        Path.Combine(env.Home, ".codeium", "windsurf", "mcp_config.json"),
        Path.Combine(env.Roaming, "Claude", "claude_desktop_config.json"),
    ];

    /// Ce qui désigne l’app : son dossier, et son nom s’il est assez long pour ne pas se trouver partout.
    public static List<string> Terms(InstalledApp app)
    {
        var name = Apps.CleanName(app.Name);
        return [.. new[] { app.InstallLocation, name.Length >= 4 ? name : null }.OfType<string>()];
    }

    /// Lignes qui contiennent l’un des termes. Un fichier de plus de 5 Mo est ignoré, et un fichier qui porte le nom de l’app
    /// (~\.claude.json pour Claude) est le sien : il n’est pas compté comme une référence.
    public static List<ConfigHit> Find(IReadOnlyCollection<string> terms, IEnumerable<string> files, string? userPath)
    {
        var hits = new List<ConfigHit>();
        foreach (var file in files)
        {
            var own = terms.Where(t => !file.Contains(t, StringComparison.OrdinalIgnoreCase)).ToList();
            try
            {
                if (own.Count == 0 || !File.Exists(file) || new FileInfo(file).Length > 5_000_000) continue;
                var lines = File.ReadAllLines(file);
                for (var i = 0; i < lines.Length; i++)
                    if (own.Any(t => lines[i].Contains(t, StringComparison.OrdinalIgnoreCase))) hits.Add(new ConfigHit(file, i + 1));
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        }
        if (userPath?.Split(';').Any(entry => terms.Any(t => entry.Contains(t, StringComparison.OrdinalIgnoreCase))) == true)
            hits.Add(new ConfigHit(L.T("variable PATH de l’utilisateur"), 0));
        return hits;
    }

    /// PATH propre à l’utilisateur (HKCU\Environment), pas celui de tout le système.
    public static string? UserPath() =>
        OperatingSystem.IsWindows() ? Registry.CurrentUser.OpenSubKey("Environment")?.GetValue("Path") as string : null;

    /// « ~\.bashrc (lignes 3, 12) · … » : trois lignes au plus par fichier.
    public static string Summary(List<ConfigHit> hits, WinEnv env) => string.Join(" · ", hits.GroupBy(h => h.File).Select(group =>
    {
        var lines = group.Select(h => h.Line).Where(l => l > 0).Order().ToList();
        var place = env.Tilde(group.Key);
        var shown = string.Join(", ", lines.Take(3)) + (lines.Count > 3 ? "…" : "");
        return lines.Count switch { 0 => place, 1 => L.F("{0} (ligne {1})", place, shown), _ => L.F("{0} (lignes {1})", place, shown) };
    }));
}
