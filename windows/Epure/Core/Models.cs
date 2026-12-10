using System.Text.Json;

namespace Epure.Core;

/// Nouvelles rubriques à la fin : les réglages enregistrent la valeur numérique.
public enum Page { Home, DiskMap, Performance, Security, Junk, System, LargeFiles, Duplicates, Downloads, Developer, Apps, Orphans, Startup, Trash, Automatic, Optimization, Hidden, Photos, Mail }

/// Niveau de risque affiché en haut de chaque rubrique.
public enum Safety { Safe, Check, Careful, Permanent }

public enum SortOrder { Size, Name, Date }

public static class Pages
{
    /// Rubriques remplies par l’analyse de l’accueil.
    public static readonly Page[] HomeScan = [Page.Junk, Page.System, Page.LargeFiles, Page.Downloads, Page.Developer, Page.Orphans, Page.Trash];

    /// Rubrique qui analyse le disque (les autres ont leur propre écran).
    public static bool ScansDisk(this Page page) => page is not (Page.Optimization or Page.Home or Page.DiskMap or Page.Performance or Page.Security or Page.Automatic or Page.Photos or Page.Mail);

    public static string Title(this Page page) => page switch
    {
        Page.Optimization => L.T("Optimisation"),
        Page.Home => L.T("Accueil"),
        Page.DiskMap => L.T("Carte du disque"),
        Page.Performance => L.T("Performances"),
        Page.Security => L.T("Sécurité"),
        Page.Junk => L.T("Fichiers inutiles"),
        Page.System => L.T("Fichiers système"),
        Page.LargeFiles => L.T("Gros fichiers"),
        Page.Duplicates => L.T("Doublons"),
        Page.Downloads => L.T("Téléchargements"),
        Page.Developer => L.T("Développement"),
        Page.Hidden => L.T("Fichiers cachés"),
        Page.Photos => L.T("Photos semblables"),
        Page.Mail => L.T("Boîte mail"),
        Page.Apps => L.T("Applications"),
        Page.Orphans => L.T("Restes d’apps"),
        Page.Startup => L.T("Démarrage"),
        Page.Automatic => L.T("Automatique"),
        _ => L.T("Corbeille"),
    };

    public static string Explanation(this Page page) => page switch
    {
        Page.Optimization => L.T("Bilan de santé de ton PC : performances, stockage, démarrage, système, sécurité et réseau. L’analyse ne modifie rien ; chaque recommandation t’envoie là où agir."),
        Page.Home => L.T("Vue d’ensemble de ton PC."),
        Page.DiskMap => L.T("Ce qui prend de la place dans ton dossier personnel, dossier par dossier. Clique sur un bloc pour l’ouvrir. Rien n’est supprimé ici : affiche l’élément dans l’Explorateur pour décider."),
        Page.Performance => L.T("Utilisation du processeur et de la mémoire vive, en direct. Tu vois quelles apps ralentissent ton PC et tu peux les quitter."),
        Page.Security => L.T("Vérifie les protections de Windows et les programmes qui se lancent tout seuls, et analyse tes fichiers avec Microsoft Defender."),
        Page.Junk => L.T("Fichiers temporaires que Windows et les apps recréent tout seuls, caches des navigateurs et vieux journaux d’activité. Les supprimer est sans risque : les caches des apps ouvertes ne sont pas cochés."),
        Page.System => L.T("Fichiers que Windows garde pour lui : mises à jour déjà installées, ancienne version de Windows, fichiers temporaires et rapports d’erreurs. Ils ne passent pas par la corbeille. L’ancienne version de Windows et la veille prolongée ne sont pas cochées : vérifie avant de les nettoyer."),
        Page.LargeFiles => L.T("Les fichiers les plus lourds de tes dossiers Téléchargements, Documents, Bureau et Vidéos. Vérifie chacun avant de le jeter."),
        Page.Duplicates => L.T("Fichiers présents en plusieurs exemplaires identiques. Seules les copies sont listées : le fichier le plus ancien est toujours gardé."),
        Page.Downloads => L.T("Installeurs d’apps déjà installées, archives déjà décompressées et fichiers téléchargés que tu n’as pas rouverts depuis plus de 3 mois."),
        Page.Developer => L.T("Caches des gestionnaires de paquets (npm, NuGet, Gradle, Cargo, pip, Docker…), recréés automatiquement. Les bibliothèques Maven et les dossiers des projets inactifs (node_modules, target, .venv…) ne sont pas cochés : vérifie avant de les jeter."),
        Page.Hidden => L.T("Fichiers cachés que Windows recrée ou laissés par erreur (miniatures Thumbs.db, fichiers d’un Mac, verrous d’Office), vieilles copies de sauvegarde et dossiers d’outils désinstallés. Seuls les premiers sont cochés ; tes réglages (.ssh, .gitconfig…) ne sont jamais proposés."),
        Page.Photos => L.T("Ce qui encombre ton dossier Images : photos presque identiques prises à la suite, vieilles captures d’écran et vidéos lourdes. Épure propose de garder la meilleure photo de chaque groupe ; tu vois tout avant de valider."),
        Page.Mail => L.T("Repère ce qui encombre ta boîte de réception (newsletters, vieux messages, pièces jointes lourdes…) dans tous les comptes d’Outlook classique. Rien ne bouge sans ton accord."),
        Page.Apps => L.T("Désinstalle une app avec son propre désinstalleur, puis met à la corbeille ce qu’elle a laissé dans tes dossiers (réglages, caches). Les composants de Windows ne sont pas proposés."),
        Page.Orphans => L.T("Dossiers de données laissés par des apps qui ne sont plus sur ton PC. Rien n’est coché : vérifie chaque dossier, surtout s’il porte le nom d’un éditeur."),
        Page.Startup => L.T("Ce qui se lance avec ton PC : apps, tâches planifiées, services et extensions de navigateur, hors ceux de Windows. Désactiver ce que tu n’utilises plus accélère le démarrage ; tout se réactive d’un clic."),
        Page.Automatic => L.T("Épure surveille ton disque et prépare des nettoyages à intervalle régulier. Il te prévient : rien n’est supprimé sans ton accord."),
        _ => L.T("Ce que tu as déjà jeté. Vider la corbeille libère l’espace pour de bon."),
    };

    public static Safety Safety(this Page page) => page switch
    {
        Page.Optimization or Page.Home or Page.DiskMap or Page.Performance or Page.Security or Page.Automatic or Page.Junk => Core.Safety.Safe,
        Page.Startup => Core.Safety.Careful,
        Page.Trash or Page.System => Core.Safety.Permanent,
        _ => Core.Safety.Check,
    };

    public static string Text(this Safety safety) => safety switch
    {
        Core.Safety.Safe => L.T("Sans risque"),
        Core.Safety.Check => L.T("À vérifier avant de supprimer"),
        Core.Safety.Careful => L.T("À manier avec prudence"),
        _ => L.T("Suppression définitive"),
    };

    public static string EmptyMessage(this Page page) => page switch
    {
        Page.Junk => L.T("Aucun fichier inutile trouvé."),
        Page.System => L.T("Windows n’a rien à nettoyer."),
        Page.LargeFiles => L.T("Aucun fichier ne dépasse la taille choisie."),
        Page.Duplicates => L.T("Aucun doublon trouvé."),
        Page.Downloads => L.T("Ton dossier Téléchargements est déjà bien rangé."),
        Page.Developer => L.T("Aucun fichier de développement à nettoyer."),
        Page.Hidden => L.T("Aucun fichier caché inutile trouvé."),
        Page.Apps => L.T("Aucune application trouvée."),
        Page.Orphans => L.T("Aucun reste d’app supprimée."),
        Page.Startup => L.T("Rien ne se lance avec ton PC en dehors de Windows."),
        Page.Trash => L.T("La corbeille est vide."),
        _ => "",
    };

    public static string Title(this SortOrder order) => order switch
    {
        SortOrder.Size => L.T("Taille"),
        SortOrder.Name => L.T("Nom"),
        _ => L.T("Ancienneté"),
    };
}

/// Fichier lié à un élément (données laissées par une app), décochable individuellement.
public sealed record RelatedFile(string Path, long Size);

public sealed class ScanItem
{
    public required string Id { get; init; }
    public required string Path { get; init; }
    public required string Name { get; init; }
    public required string Detail { get; init; }
    public long Size { get; init; }
    public required Page Kind { get; init; }
    /// Date utile au tri : installation d’une app, mise à la corbeille, sinon dernière modification ou utilisation.
    public DateTime? Date { get; init; }
    /// Coché d’office : suppression sans risque.
    public bool Recommended { get; init; }
    /// Fichiers liés mis à la corbeille avec l’élément principal, sauf ceux décochés.
    public List<RelatedFile> Related { get; init; } = [];
    /// Ce qui part vraiment à la corbeille quand ce n’est pas `Path` lui-même
    /// (le contenu du dossier temporaire, les caches d’un navigateur…).
    public List<string>? Contents { get; init; }
    public StartupEntry? Startup { get; init; }
    public StartupTask? ScheduledTask { get; init; }
    public ServiceEntry? Service { get; init; }
    public BrowserExtension? Extension { get; init; }
    public InstalledApp? App { get; init; }
    public RecycledItem? Recycled { get; init; }

    /// Ce que la mise à la corbeille déplace, hors fichiers liés.
    public IEnumerable<string> TrashPaths => Contents ?? [Path];
}

public sealed record DiskSpace(long Free, long Total)
{
    public long Used => Math.Max(0, Total - Free);
    public double UsedFraction => Total > 0 ? (double)Used / Total : 0;
}

public sealed record ScanOptions
{
    public int LargeFileMegabytes { get; init; } = 512;
    public int DuplicateMegabytes { get; init; } = 10;
    /// Noms des programmes ouverts (sans « .exe », en minuscules) : leurs caches ne sont pas cochés d’office.
    public HashSet<string> RunningProcesses { get; init; } = [];

    public long LargeFileThreshold => LargeFileMegabytes * 1_048_576L;
    public long DuplicateThreshold => DuplicateMegabytes * 1_048_576L;
}

public sealed record ScanReport(List<ScanItem> Items, List<string> Notes);

/// Relaie l’avancement d’une analyse en limitant la fréquence des mises à jour.
public sealed class ScanProgress(Action<double?, string> handler)
{
    DateTime lastReport = DateTime.MinValue;
    double start, span = 1;

    public static readonly ScanProgress None = new((_, _) => { });

    /// L’analyse complète enchaîne plusieurs étapes : chacune occupe une part de la barre.
    public void BeginPhase(int index, int count)
    {
        start = (double)index / Math.Max(count, 1);
        span = 1.0 / Math.Max(count, 1);
    }

    /// `fraction` nulle : avancement inconnu (parcours d’un dossier en cours).
    public void Report(double? fraction, Func<string> message, bool force = false)
    {
        var now = DateTime.UtcNow;
        if (!force && (now - lastReport).TotalSeconds < 0.1) return;
        lastReport = now;
        handler(fraction is { } f ? start + Math.Clamp(f, 0, 1) * span : null, message());
    }
}

/// Réglages d’Épure, gardés dans %APPDATA%\Epure\settings.json.
public sealed class Settings
{
    public string Language { get; set; } = "";
    public SortOrder Sort { get; set; } = SortOrder.Size;
    public int LargeFileMegabytes { get; set; } = 512;
    public int DuplicateMegabytes { get; set; } = 10;

    // Automatique
    public bool RunInBackground { get; set; }
    public bool DiskAlert { get; set; } = true;
    public int DiskAlertGigabytes { get; set; } = 10;
    public DateTime? LastDiskAlert { get; set; }
    public List<CleanupSchedule> Schedules { get; set; } = [];
    /// Questionnaire du premier lancement répondu (ou passé) : il ne revient plus.
    public bool AutomationSetupDone { get; set; }
    /// Le message « Épure reste près de l’horloge » n’est montré qu’une fois.
    public bool TrayHintShown { get; set; }
    public DateTime? LastUpdateCheck { get; set; }

    public static readonly int[] LargeFilePresets = [100, 250, 512, 1_024, 2_048, 5_120];
    public static readonly int[] DuplicatePresets = [1, 5, 10, 50, 100, 500];
    public static readonly int[] DiskAlertPresets = [5, 10, 20, 50];

    static string FilePath => System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Epure", "settings.json");

    public static Settings Load()
    {
        try { return JsonSerializer.Deserialize<Settings>(File.ReadAllText(FilePath)) ?? new(); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException) { return new(); }
    }

    public void Save()
    {
        try
        {
            Directory.CreateDirectory(System.IO.Path.GetDirectoryName(FilePath)!);
            File.WriteAllText(FilePath, JsonSerializer.Serialize(this));
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }
}
