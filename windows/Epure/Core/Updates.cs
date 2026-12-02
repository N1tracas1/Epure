using Velopack;
using Velopack.Sources;

namespace Epure.Core;

/// Mises à jour par les versions publiées sur GitHub (Velopack). Seulement pour un Épure installé par Setup.exe :
/// l’exe copié à la main ou l’aperçu sur Mac n’en ont pas.
public static class Updates
{
    public const string Repository = "https://github.com/N1tracas1/Epure";
    /// Fichiers de la dernière version publiée : ne dépend pas de la liste des versions de GitHub (lente à se mettre à jour)
    /// ni de son API (limitée à 60 requêtes par heure sans compte).
    public const string Feed = Repository + "/releases/latest/download/";

    static UpdateManager? manager;
    static UpdateManager? Manager
    {
        get
        {
            if (manager is null && OperatingSystem.IsWindows())
                try { manager = new UpdateManager(new SimpleWebSource(Feed)); }
                catch (Exception) { return null; } // ponytail: Velopack lève des types variés hors installation ; on traite tout comme « pas installé »
            return manager is { IsInstalled: true } ? manager : null;
        }
    }

    public static bool Supported => Manager is not null;

    /// Version qui tourne : celle de l’installation, sinon celle du projet.
    public static string CurrentVersion => Manager?.CurrentVersion?.ToString()
        ?? typeof(Updates).Assembly.GetName().Version?.ToString(3) ?? "";

    /// Télécharge la nouvelle version s’il y en a une ; elle s’installe au prochain lancement (ou tout de suite, par Restart).
    /// Renvoie son numéro, ou null s’il n’y a rien de neuf. Lève une exception si GitHub ne répond pas.
    public static async Task<string?> Download()
    {
        if (Manager is not { } m) return null;
        if (m.UpdatePendingRestart is { } pending) return pending.Version.ToString();
        if (await m.CheckForUpdatesAsync() is not { } update) return null;
        await m.DownloadUpdatesAsync(update);
        return update.TargetFullRelease.Version.ToString();
    }

    /// Ferme Épure, installe la version téléchargée et le relance.
    public static void Restart()
    {
        if (Manager is { UpdatePendingRestart: { } pending } m) m.ApplyUpdatesAndRestart(pending);
    }
}
