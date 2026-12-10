using System.Diagnostics;
using Avalonia.Threading;
using Epure.Core;
using FluentIcons.Common;

namespace Epure.ViewModels;

/// Entrée de la barre latérale : un titre de section ou une rubrique.
public sealed class NavItem(MainViewModel main, Page? page, string? header = null) : Observable
{
    public Page? Page { get; } = page;
    public bool IsPage => Page is not null;
    public bool IsHeader => Page is null;
    public string Title => header ?? Page!.Value.Title();
    public Symbol Icon => Page is { } p ? MainViewModel.IconOf(p) : Symbol.Home;
    public string? Badge => Page is { } p && main.Modules.TryGetValue(p, out var module) ? module.Badge : null;
    public bool HasBadge => Badge is not null;
}

public sealed class MainViewModel : Observable
{
    public WinEnv Env { get; } = WinEnv.Current;
    public Settings Settings { get; }
    public Dictionary<Page, ModuleViewModel> Modules { get; }
    public PerformanceViewModel Performance { get; }
    public SecurityViewModel Security { get; }
    public DiskMapViewModel DiskMap { get; }
    public HomeViewModel Home { get; }
    public AutomationViewModel Automation { get; }
    public OptimizationViewModel Optimization { get; }
    public SetupViewModel Setup { get; }
    public PhotosViewModel Photos { get; }
    public MailViewModel Mail { get; }
    public List<NavItem> Navigation { get; }

    public MainViewModel(Settings settings)
    {
        Settings = settings;
        Modules = Enum.GetValues<Page>().Where(p => p.ScansDisk()).ToDictionary(p => p, p => new ModuleViewModel(p, this));
        Performance = new PerformanceViewModel(this);
        Security = new SecurityViewModel(this);
        DiskMap = new DiskMapViewModel(this);
        Home = new HomeViewModel(this);
        Automation = new AutomationViewModel(this);
        Optimization = new OptimizationViewModel(this);
        Setup = new SetupViewModel(this);
        Photos = new PhotosViewModel(this);
        Mail = new MailViewModel(this);
        NavItem Section(string title) => new(this, null, title);
        NavItem Item(Page page) => new(this, page);
        Navigation =
        [
            Section(L.T("Mon PC")), Item(Page.Optimization), Item(Page.Home), Item(Page.DiskMap), Item(Page.Performance), Item(Page.Security), Item(Page.Automatic),
            Section(L.T("Faire de la place")), Item(Page.Junk), Item(Page.System), Item(Page.LargeFiles), Item(Page.Duplicates), Item(Page.Photos), Item(Page.Downloads), Item(Page.Developer), Item(Page.Hidden), Item(Page.Mail),
            Section(L.T("Applications")), Item(Page.Apps), Item(Page.Orphans), Item(Page.Startup),
            Section(L.T("Corbeille")), Item(Page.Trash),
        ];
        selectedNav = Navigation.First(n => n.Page == Page.Home);
        disk = Env.DiskSpace();
    }

    public static Symbol IconOf(Page page) => page switch
    {
        Page.Optimization => Symbol.Stethoscope,
        Page.Home => Symbol.Home,
        Page.DiskMap => Symbol.Grid,
        Page.Performance => Symbol.Gauge,
        Page.Security => Symbol.ShieldCheckmark,
        Page.Automatic => Symbol.Clock,
        Page.Junk => Symbol.BroomSparkle,
        Page.System => Symbol.WindowWrench,
        Page.LargeFiles => Symbol.Archive,
        Page.Duplicates => Symbol.DocumentCopy,
        Page.Downloads => Symbol.ArrowDownload,
        Page.Developer => Symbol.Wrench,
        Page.Hidden => Symbol.EyeOff,
        Page.Photos => Symbol.ImageMultiple,
        Page.Mail => Symbol.Mail,
        Page.Apps => Symbol.Apps,
        Page.Orphans => Symbol.PuzzlePiece,
        Page.Startup => Symbol.Power,
        _ => Symbol.Delete,
    };

    // MARK: Navigation

    NavItem selectedNav;
    public NavItem SelectedNav
    {
        get => selectedNav;
        set
        {
            if (value is not { Page: { } page } || !Set(ref selectedNav, value)) return;
            Raise(nameof(CurrentPage));
            Raise(nameof(Content));
            Performance.WantsProcesses = page == Page.Performance;
            if (page.ScansDisk() && !Modules[page].HasResults && !IsBusy) _ = Scan(page);
            if (page == Page.Security) Security.LoadIfNeeded();
        }
    }

    public Page CurrentPage => selectedNav.Page ?? Page.Home;

    public void Go(Page page) => SelectedNav = Navigation.First(n => n.Page == page);

    /// Vue affichée à droite : chaque type a son gabarit dans la fenêtre.
    public object Content => CurrentPage switch
    {
        Page.Optimization => Optimization,
        Page.Home => Home,
        Page.DiskMap => DiskMap,
        Page.Performance => Performance,
        Page.Security => Security,
        Page.Automatic => Automation,
        Page.Photos => Photos,
        Page.Mail => Mail,
        var page => Modules[page],
    };

    void RefreshBadges()
    {
        foreach (var item in Navigation) item.RaiseAll();
    }

    // MARK: Analyse

    Page? scanningPage;
    public Page? ScanningPage { get => scanningPage; private set { if (Set(ref scanningPage, value)) RaiseBusy(); } }
    public bool IsScanning => scanningPage is not null;

    double? progressFraction;
    public double ProgressValue => (progressFraction ?? 0) * 100;
    public bool ProgressIndeterminate => progressFraction is null;
    string progressMessage = "";
    public string ProgressMessage { get => progressMessage; private set => Set(ref progressMessage, value); }
    public string ProgressTitle => progressFraction is { } f ? L.F("Analyse en cours… {0} %", (int)(f * 100)) : L.T("Analyse en cours…");

    public async Task Scan(Page target)
    {
        if (IsBusy) return;
        ScanningPage = target;
        progressFraction = null;
        ProgressMessage = L.T("Préparation…");
        RaiseProgress();
        var options = new ScanOptions
        {
            LargeFileMegabytes = Settings.LargeFileMegabytes,
            DuplicateMegabytes = Settings.DuplicateMegabytes,
            RunningProcesses = RunningProcesses(),
        };
        var progress = new ScanProgress((fraction, message) => Dispatcher.UIThread.Post(() =>
        {
            if (!IsScanning) return;
            progressFraction = fraction;
            ProgressMessage = message;
            RaiseProgress();
        }));
        var report = await Task.Run(() => Scanner.Run(target, Env, options, progress));
        foreach (var page in target == Page.Home ? Pages.HomeScan : [target])
            Modules[page].SetResults([.. report.Items.Where(i => i.Kind == page)], report.Notes);
        if (target == Page.Home) Home.Scanned = true;
        Disk = Env.DiskSpace();
        ScanningPage = null;
    }

    void RaiseProgress()
    {
        Raise(nameof(ProgressValue));
        Raise(nameof(ProgressIndeterminate));
        Raise(nameof(ProgressTitle));
    }

    static HashSet<string> RunningProcesses()
    {
        var names = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var process in Process.GetProcesses())
        {
            using (process) names.Add(process.ProcessName.ToLowerInvariant());
        }
        return names;
    }

    DiskSpace? disk;
    public DiskSpace? Disk { get => disk; private set { if (Set(ref disk, value)) Home.RaiseAll(); } }

    // MARK: Occupation (analyse, corbeille, désinstallation)

    bool working;
    public bool IsBusy => IsScanning || working || IsUninstalling;

    void RaiseBusy()
    {
        Raise(nameof(IsScanning));
        Raise(nameof(IsBusy));
        foreach (var module in Modules.Values) module.RaiseAll();
        Home.RaiseAll();
        RefreshBadges();
    }

    async Task Work(Func<Task> action)
    {
        working = true;
        RaiseBusy();
        try { await action(); }
        finally
        {
            working = false;
            RaiseBusy();
        }
    }

    // MARK: Confirmation et bandeau

    Confirmation? pending;
    public Confirmation? Pending { get => pending; set { if (Set(ref pending, value)) Raise(nameof(HasPending)); } }
    public bool HasPending => pending is not null;

    public async Task Confirm()
    {
        if (pending is not { } confirmation) return;
        Pending = null;
        await confirmation.Action();
    }

    public void CancelPending() => Pending = null;

    Notice? notice;
    public Notice? Notice { get => notice; set { if (Set(ref notice, value)) Raise(nameof(HasNotice)); } }
    public bool HasNotice => notice is not null;
    public void DismissNotice() => Notice = null;

    public void NoticeAction()
    {
        var action = notice?.Action;
        Notice = null;
        action?.Invoke();
    }

    internal Notice PreviewNotice => new(L.T("Aperçu : rien n’a été modifié sur cet ordinateur. Épure n’agit que sous Windows."));

    // MARK: Mise à la corbeille

    public void RequestTrash(Page page)
    {
        var module = Modules[page];
        var selected = module.Selected;
        if (selected.Count == 0) return;
        if (page == Page.Apps) { RequestUninstall(module); return; }
        if (page == Page.System) { RequestSystemClean(module); return; }
        var size = Format.Bytes(module.SelectedSize);
        var message = page == Page.Junk
            ? L.P(selected.Count, "{0} dossier de fichiers temporaires, {1}. Les apps le recréeront si besoin.", "{0} dossiers de fichiers temporaires, {1}. Les apps les recréeront si besoin.", size)
            : TrashMessage(selected.Count, module.SelectedSize);
        var title = page == Page.Junk ? L.T("Nettoyer les fichiers inutiles ?") : L.T("Mettre la sélection à la corbeille ?");
        Pending = new Confirmation(title, message, L.T("Mettre à la corbeille"), false, () => Work(() => MoveToTrash(module)));
    }

    async Task MoveToTrash(ModuleViewModel module)
    {
        if (!Env.CanModify) { Notice = PreviewNotice; return; }
        var selected = module.Selected;
        var paths = selected.SelectMany(i => i.Item.TrashPaths).ToList();
        var moved = await Task.Run(() => Shell.Recycle(paths));
        // Un élément est parti si tout ce qu’il désignait a quitté sa place (le contenu d’un cache peut être en partie verrouillé).
        var gone = selected.Where(i => i.Item.TrashPaths.All(p => moved.Contains(p) || !Shell.Exists(p))).ToList();
        var freed = gone.Sum(i => i.EffectiveSize);
        History.Append(gone.Select(i => new HistoryEntry(DateTime.Now, i.Item.Path, i.EffectiveSize)));
        Forget(moved);
        Notice = TrashNotice(freed, [.. selected.Except(gone).Select(i => i.Name)]);
    }

    static string TrashMessage(int count, long size) =>
        L.P(count, "{0} élément, {1}. Tu pourras le récupérer dans la corbeille tant qu’elle n’est pas vidée.", "{0} éléments, {1}. Tu pourras les récupérer dans la corbeille tant qu’elle n’est pas vidée.", Format.Bytes(size));

    Notice TrashNotice(long freed, List<string> failed)
    {
        if (failed.Count == 0) return new Notice(L.F("{0} mis à la corbeille. Vide-la pour récupérer l’espace.", Format.Bytes(freed)), false, L.T("Vider la corbeille"), RequestEmptyTrash);
        var parts = new List<string>();
        if (freed > 0) parts.Add(L.F("{0} mis à la corbeille.", Format.Bytes(freed)));
        parts.Add(L.P(failed.Count, "{0} élément n’a pas pu être déplacé (ouvert dans une app ou protégé par Windows) : {1}.", "{0} éléments n’ont pas pu être déplacés (ouverts dans une app ou protégés par Windows) : {1}.", Names(failed)));
        return new Notice(string.Join(" ", parts), true);
    }

    /// Fichiers hors rubrique (Photos semblables) : même confirmation, même historique ; `done` reçoit ce qui est parti.
    public void RequestRecycle(List<(string Path, long Size)> files, Action<IReadOnlySet<string>> done)
    {
        if (files.Count == 0) return;
        Pending = new Confirmation(L.T("Mettre la sélection à la corbeille ?"), TrashMessage(files.Count, files.Sum(f => f.Size)), L.T("Mettre à la corbeille"), false, () => Work(async () =>
        {
            if (!Env.CanModify) { Notice = PreviewNotice; return; }
            var moved = await Task.Run(() => Shell.Recycle(files.Select(f => f.Path)));
            var gone = files.Where(f => moved.Contains(f.Path)).ToList();
            History.Append(gone.Select(f => new HistoryEntry(DateTime.Now, f.Path, f.Size)));
            Forget(moved);
            done(moved);
            Notice = TrashNotice(gone.Sum(f => f.Size), [.. files.Except(gone).Select(f => Path.GetFileName(f.Path))]);
        }));
    }

    // MARK: Fichiers de Windows (sans corbeille)

    void RequestSystemClean(ModuleViewModel module)
    {
        if (!HasAdminRights()) return;
        var selected = module.Selected;
        var ids = selected.Select(i => i.Item.Id).ToHashSet();
        var message = L.P(selected.Count, "{0} élément, {1}. Ces fichiers ne passent pas par la corbeille : ils seront supprimés définitivement.",
            "{0} éléments, {1}. Ces fichiers ne passent pas par la corbeille : ils seront supprimés définitivement.", Format.Bytes(module.SelectedSize));
        if (ids.Contains(WindowsFiles.OldWindows)) message += " " + L.T("Revenir à l’ancienne version de Windows ne sera plus possible.");
        if (ids.Contains(WindowsFiles.Hibernation)) message += " " + L.T("La veille prolongée et le démarrage rapide seront désactivés.");
        Pending = new Confirmation(L.T("Nettoyer les fichiers système ?"), message, L.T("Supprimer définitivement"), true, async () =>
        {
            await Work(() => CleanSystem(selected));
            await Scan(Page.System);
        });
    }

    async Task CleanSystem(List<ItemViewModel> selected)
    {
        if (!Env.CanModify) { Notice = PreviewNotice; return; }
        var before = Env.DiskSpace()?.Free ?? 0;
        await Task.Run(() => { foreach (var item in selected) WindowsFiles.Clean(item.Item); });
        Disk = Env.DiskSpace();
        // Ce que le disque a vraiment gagné : les fichiers encore utilisés par Windows restent en place.
        var freed = Math.Max(0, (Disk?.Free ?? 0) - before);
        Notice = freed > 0 ? new Notice(L.F("{0} libérés. Ce que Windows utilisait encore est resté en place.", Format.Bytes(freed)))
            : new Notice(L.T("Rien n’a pu être libéré : Windows utilise encore ces fichiers. Réessaie après un redémarrage."), true);
    }

    static string Names(List<string> names) => string.Join(", ", names.Take(3)) + (names.Count > 3 ? "…" : "");

    /// Retire de toutes les rubriques ce qui vient de partir ; la corbeille sera relue.
    void Forget(IReadOnlySet<string> moved)
    {
        if (moved.Count == 0) return;
        foreach (var (page, module) in Modules)
        {
            if (page == Page.Trash) module.SetResults(null, []);
            else module.Remove(i => i.Item.TrashPaths.Any(moved.Contains));
        }
        Disk = Env.DiskSpace();
        RefreshBadges();
    }

    // MARK: Désinstallation

    CancellationTokenSource? uninstallCancel;
    string uninstallingName = "";
    public bool IsUninstalling => uninstallCancel is not null;
    public string UninstallingText => L.F("Désinstallation de {0}… Suis les étapes du désinstalleur.", uninstallingName);
    public void CancelUninstall() => uninstallCancel?.Cancel();

    void RequestUninstall(ModuleViewModel module)
    {
        var selected = module.Selected;
        var related = selected.Sum(i => i.Related.Count(r => r.IsIncluded));
        var message = L.P(selected.Count, "Le désinstalleur de l’app va s’ouvrir : suis ses étapes.",
            "Le désinstalleur de chaque app va s’ouvrir, l’un après l’autre : suis leurs étapes.");
        if (related > 0) message += " " + L.P(related, "Ensuite, le fichier lié que tu as laissé coché part à la corbeille.", "Ensuite, les {0} fichiers liés que tu as laissés cochés partent à la corbeille.");
        var title = L.P(selected.Count, "Désinstaller {1} ?", "Désinstaller ces {0} applications ?", selected[0].Name);
        Pending = new Confirmation(title, message, L.T("Désinstaller"), true, () => Uninstall(module, selected));
    }

    async Task Uninstall(ModuleViewModel module, List<ItemViewModel> selected)
    {
        if (!Env.CanModify) { Notice = PreviewNotice; return; }
        var removed = new List<ItemViewModel>();
        var remaining = new List<string>();
        long freed = 0;
        var leftovers = 0;
        var references = new List<ConfigHit>();
        var blocked = new List<string>();
        foreach (var item in selected)
        {
            if (item.Item.App is not { } app) continue;
            if (Apps.MustNotRun(app, Environment.IsPrivilegedProcess)) { blocked.Add(item.Name); continue; }
            uninstallCancel = new CancellationTokenSource();
            uninstallingName = item.Name;
            Raise(nameof(UninstallingText));
            RaiseBusy();
            var cancelled = false;
            try
            {
                var done = await Apps.Uninstall(app, Env, uninstallCancel.Token);
                cancelled = uninstallCancel.IsCancellationRequested;
                if (!done) { remaining.Add(item.Name); if (cancelled) break; continue; }
            }
            finally
            {
                uninstallCancel.Dispose();
                uninstallCancel = null;
                RaiseBusy();
            }
            removed.Add(item);
            references.AddRange(await Task.Run(() => ConfigReferences.Find(ConfigReferences.Terms(app), ConfigReferences.Files(Env), ConfigReferences.UserPath())));
            // L’app est partie : ses restes cochés vont à la corbeille (rien ne part si elle est encore là).
            var files = item.Related.Where(r => r.IsIncluded).Select(r => r.File).Where(f => Shell.Exists(f.Path)).ToList();
            var moved = await Task.Run(() => Shell.Recycle(files.Select(f => f.Path)));
            leftovers += moved.Count;
            History.Append(files.Where(f => moved.Contains(f.Path)).Select(f => new HistoryEntry(DateTime.Now, f.Path, f.Size)));
            freed += files.Where(f => moved.Contains(f.Path)).Sum(f => f.Size);
        }
        module.Remove(removed.Contains);
        Disk = Env.DiskSpace();
        Modules[Page.Trash].SetResults(null, []);
        RefreshBadges();

        var parts = new List<string>();
        if (removed.Count > 0) parts.Add(L.P(removed.Count, "{0} app désinstallée.", "{0} apps désinstallées."));
        if (leftovers > 0) parts.Add(L.F("{0} de restes mis à la corbeille.", Format.Bytes(freed)));
        if (references.Count > 0)
            parts.Add(L.F("Encore cité dans tes réglages : {0}. Épure n’y touche pas : vérifie ces lignes toi-même.", ConfigReferences.Summary([.. references.Distinct()], Env)));
        if (blocked.Count > 0)
            parts.Add(L.F("Pas désinstallé : {0}. Cette app s’est déclarée pour ton seul compte : Épure ne lance pas son désinstalleur avec les droits d’administrateur. Ferme Épure, rouvre-le normalement et réessaie.", Names(blocked)));
        if (remaining.Count > 0) parts.Add(L.F("Toujours installé : {0}. Le désinstalleur a été fermé, a échoué ou n’a pas fini (relance l’analyse quand il aura terminé).", Names(remaining)));
        Notice = new Notice(string.Join(" ", parts), remaining.Count > 0 || blocked.Count > 0);
    }

    // MARK: Corbeille

    public void RequestEmptyTrash()
    {
        var size = Modules[Page.Trash].HasResults ? L.F(" ({0})", Format.Bytes(Modules[Page.Trash].TotalSize)) : "";
        Pending = new Confirmation(L.T("Vider la corbeille ?"),
            L.F("Tout ce qui est dans la corbeille{0} sera supprimé définitivement, sur tous les disques. Cette action est irréversible.", size),
            L.T("Vider la corbeille"), true, () => Work(EmptyTrash));
    }

    async Task EmptyTrash()
    {
        if (!Env.CanModify) { Notice = PreviewNotice; return; }
        var before = Env.DiskSpace()?.Free ?? 0;
        var ok = await Task.Run(RecycleBin.Empty);
        Disk = Env.DiskSpace();
        Modules[Page.Trash].SetResults(ok ? [] : null, []);
        RefreshBadges();
        var freed = Math.Max(0, (Disk?.Free ?? 0) - before);
        Notice = ok ? new Notice(freed > 0 ? L.F("Corbeille vidée : {0} libérés.", Format.Bytes(freed)) : L.T("Corbeille vidée."))
            : new Notice(L.T("Windows n’a pas pu vider la corbeille. Un fichier est peut-être en cours d’utilisation."), true);
    }

    public void RestoreSelection()
    {
        if (!Env.CanModify) { Notice = PreviewNotice; return; }
        var module = Modules[Page.Trash];
        var restored = new List<ItemViewModel>();
        var failures = new List<string>();
        foreach (var item in module.Selected)
        {
            if (item.Item.Recycled is not { } recycled) continue;
            if (RecycleBin.Restore(recycled) is { } error) failures.Add($"{item.Name} ({error})");
            else restored.Add(item);
        }
        module.Remove(restored.Contains);
        // Ce qui revient peut réapparaître dans les autres rubriques : elles seront relues.
        foreach (var (page, other) in Modules) if (page != Page.Trash) other.SetResults(null, []);
        Home.Scanned = false;
        RefreshBadges();
        var done = restored.Count > 0 ? L.P(restored.Count, "{0} élément remis à sa place.", "{0} éléments remis à leur place.") : "";
        Notice = failures.Count == 0 ? new Notice(done) : new Notice((done + " " + L.F("Impossible de remettre : {0}.", string.Join(", ", failures))).Trim(), true);
    }

    public void OpenRecycleBin() => Shell.Open("shell:RecycleBinFolder");

    // MARK: Démarrage

    /// Interrupteur du démarrage. Renvoie faux si rien n’a changé (refus de Windows, ou confirmation demandée :
    /// l’interrupteur bascule alors à la confirmation).
    public bool SetStartup(ItemViewModel item, bool enabled)
    {
        var name = item.Name;
        switch (item.Item)
        {
            case { Startup: { } entry }:
                if (!Env.CanModify) { Notice = PreviewNotice; return true; }
                if (!Startup.SetEnabled(entry, enabled)) break;
                Notice = new Notice(enabled ? L.F("{0} se lancera de nouveau à l’ouverture de session.", name) : L.F("{0} ne se lancera plus à l’ouverture de session. Il reste installé.", name));
                return true;

            case { ScheduledTask: { } task }:
                bool ApplyTask()
                {
                    if (!Env.CanModify) { Notice = PreviewNotice; return true; }
                    if (!StartupTasks.SetEnabled(task.Path, enabled)) { Refused(name); return false; }
                    Notice = new Notice(enabled ? L.F("{0} se lancera de nouveau.", name) : L.F("{0} ne se lancera plus. La tâche reste dans le Planificateur de tâches.", name));
                    return true;
                }
                if (enabled || !task.IsUpdater) return ApplyTask();
                Pending = new Confirmation(L.F("Désactiver {0} ?", name),
                    L.T("Cette tâche installe les mises à jour de l’app, dont ses correctifs de sécurité. Sans elle, pense à mettre l’app à jour toi-même."),
                    L.T("Désactiver quand même"), false, () => { if (ApplyTask()) item.SetStartupEnabled(false); return Task.CompletedTask; });
                return false;

            case { Service: { } service }:
                bool ApplyService()
                {
                    if (!Env.CanModify) { Notice = PreviewNotice; return true; }
                    if (!(enabled ? Services.Restore(service.Name) : Services.SetManual(service.Name))) { Refused(name); return false; }
                    Notice = new Notice(enabled ? L.F("{0} démarrera de nouveau avec Windows.", name) : L.F("{0} ne démarrera plus avec Windows, à partir du prochain démarrage.", name));
                    return true;
                }
                if (enabled) return ApplyService();
                Pending = new Confirmation(L.F("Ne plus démarrer {0} avec Windows ?", name),
                    L.T("Le service passe en démarrage manuel : il n’est pas arrêté maintenant, et l’app qui en a besoin pourra toujours le lancer. Tu pourras revenir en arrière ici."),
                    L.T("Passer en manuel"), false, () => { if (ApplyService()) item.SetStartupEnabled(false); return Task.CompletedTask; });
                return false;
        }
        Refused(name);
        return false;
    }

    void Refused(string name)
    {
        if (HasAdminRights()) Notice = new Notice(L.F("Windows n’a pas laissé modifier {0}.", name), true);
    }

    // MARK: Droits d’administrateur

    /// Ferme Épure (relance en administrateur).
    public Action? Quit { get; set; }

    /// Vrai si l’action peut continuer ; sinon, propose de relancer Épure en administrateur.
    bool HasAdminRights()
    {
        if (Background.IsAdmin || !Env.CanModify) return true;
        Notice = new Notice(L.T("Cette action demande les droits d’administrateur. Épure ne les prend que lorsque tu le lui demandes."), true,
            L.T("Relancer en administrateur"), () => { if (Background.RelaunchAsAdmin(CurrentPage)) Quit?.Invoke(); });
        return false;
    }

    /// Les navigateurs n’ouvrent pas leurs pages internes depuis un autre programme : l’adresse est copiée,
    /// il reste à la coller.
    public async Task ManageExtension(BrowserExtension extension)
    {
        if (!Env.CanModify) { Notice = PreviewNotice; return; }
        var copied = false;
        try { if (Clipboard is { } clipboard) { await clipboard(extension.ManagePage); copied = true; } }
        catch (Exception) { } // presse-papiers occupé par une autre app : l’adresse est affichée à la place
        var opened = BrowserExtensions.Open(extension);
        Notice = new Notice(!copied ? L.F("Pour gérer l’extension, ouvre {0} et tape {1} dans sa barre d’adresse.", extension.Browser, extension.ManagePage)
            : opened ? L.F("Adresse copiée : colle-la (Ctrl+V) dans la barre d’adresse de {0} pour gérer l’extension.", extension.Browser)
            : L.F("Adresse copiée : ouvre {0}, puis colle-la (Ctrl+V) dans sa barre d’adresse pour gérer l’extension.", extension.Browser));
    }

    /// Fourni par la fenêtre : copie un texte dans le presse-papiers.
    public Func<string, Task>? Clipboard { get; set; }

    // MARK: Langue

    public List<string> LanguageOptions { get; } = [L.T("Automatique"), .. L.Available.Select(L.NameOf)];

    public int LanguageIndex
    {
        get => Array.IndexOf(L.Available, Settings.Language) + 1;
        set
        {
            var choice = value <= 0 ? "" : L.Available[value - 1];
            if (choice == Settings.Language) return;
            Settings.Language = choice;
            Settings.Save();
            Raise(nameof(LanguageIndex));
            Notice = new Notice(L.T("La nouvelle langue s’applique au prochain lancement d’Épure."));
        }
    }

    // MARK: Tri

    public List<string> SortOptions { get; } = [.. Enum.GetValues<SortOrder>().Select(o => o.Title())];
    public SortOrder Sort => Settings.Sort;

    public int SortIndex
    {
        get => (int)Settings.Sort;
        set
        {
            if (value < 0 || value == (int)Settings.Sort) return;
            Settings.Sort = (SortOrder)value;
            Settings.Save();
            Raise(nameof(SortIndex));
            foreach (var module in Modules.Values) module.RaiseAll();
        }
    }

    public void RaiseHome() => Home.RaiseAll();
}
