using Avalonia.Threading;
using Epure.Core;

namespace Epure.ViewModels;

// MARK: Accueil

public sealed class HomeViewModel(MainViewModel main) : Observable
{
    public MainViewModel Main { get; } = main;

    bool scanned;
    public bool Scanned { get => scanned; set { if (Set(ref scanned, value)) RaiseAll(); } }

    public string DiskText => Main.Disk is { } disk ? L.F("{0} disponibles sur {1}", Format.Bytes(disk.Free), Format.Bytes(disk.Total)) : "";
    public double UsedFraction => Main.Disk?.UsedFraction ?? 0;
    public string UsedPercent => L.F("{0} %", (int)Math.Round(UsedFraction * 100));
    public bool DiskAlmostFull => UsedFraction > 0.9;

    public bool ShowScanButton => Main.ScanningPage != Page.Home;
    public bool ShowProgress => Main.ScanningPage == Page.Home;
    public bool CanScan => !Main.IsBusy;
    public string ScanText => scanned ? L.T("Analyser à nouveau") : L.T("Analyser mon PC");
    public Task Scan() => Main.Scan(Page.Home);

    public bool ShowSuggestion => scanned && !Main.IsScanning;
    long JunkSize => Main.Modules[Page.Junk].SelectedSize;
    public bool HasJunk => JunkSize > 0;
    public string SuggestionTitle => HasJunk ? L.F("{0} peuvent être libérés sans risque", Format.Bytes(JunkSize)) : L.T("Rien d’inutile à nettoyer");
    public string SuggestionText => HasJunk ? L.T("Des fichiers temporaires que tes apps recréeront si besoin.") : L.T("Jette un œil aux gros fichiers ou à la corbeille pour gagner de la place.");
    public void ShowJunk() => Main.Go(Page.Junk);
    public void CleanJunk() => Main.RequestTrash(Page.Junk);

    public List<ModuleViewModel> Cards => [.. new[] { Page.Junk, Page.System, Page.LargeFiles, Page.Downloads, Page.Developer, Page.Duplicates, Page.Apps, Page.Orphans, Page.Startup, Page.Trash }.Select(p => Main.Modules[p])];
    public void Open(ModuleViewModel module) => Main.Go(module.Page);
    public void OpenPerformance() => Main.Go(Page.Performance);
}

// MARK: Performances

public sealed class UsageRow(AppUsage usage, MainViewModel main)
{
    public string Name => usage.Name;
    public string CpuText => L.F("{0:0.0} %", usage.Cpu * 100);
    public string MemoryText => Format.Bytes(usage.Memory);
    public string ProcessesText => usage.Processes == 1 ? L.T("un processus") : L.F("{0} processus", usage.Processes);
    public bool CanQuit => usage.QuitId is not null;
    public void Quit() => main.RequestQuit(usage);
}

public sealed class PerformanceViewModel : Observable
{
    public const int HistoryLength = 60;
    readonly MainViewModel main;
    readonly SystemMonitor monitor = new();
    bool sampling;
    UsageSnapshot? snapshot;

    public PerformanceViewModel(MainViewModel main)
    {
        this.main = main;
        var timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(2) };
        timer.Tick += (_, _) => _ = Refresh();
        timer.Start();
        _ = Refresh();
    }

    bool wantsProcesses;
    /// La liste des programmes n’est lue que lorsque l’écran Performances est affiché.
    public bool WantsProcesses
    {
        get => wantsProcesses;
        set { if (Set(ref wantsProcesses, value) && value) _ = Refresh(); }
    }

    async Task Refresh()
    {
        if (sampling) return;
        sampling = true;
        var withProcesses = wantsProcesses;
        snapshot = await Task.Run(() => monitor.Sample(withProcesses));
        sampling = false;
        CpuHistory = [.. CpuHistory.TakeLast(HistoryLength - 1), snapshot.Cpu * 100];
        MemoryHistory = [.. MemoryHistory.TakeLast(HistoryLength - 1), snapshot.MemoryFraction * 100];
        if (snapshot.Apps is { } apps) usages = apps;
        RaiseAll();
    }

    List<AppUsage> usages = [];
    public List<double> CpuHistory { get; private set; } = [];
    public List<double> MemoryHistory { get; private set; } = [];

    public string CpuPercent => L.F("{0} %", (int)Math.Round((snapshot?.Cpu ?? 0) * 100));
    public string MemoryAmount => snapshot is { } s ? L.F("{0} / {1}", Format.Bytes(s.MemoryUsed), Format.Bytes(s.MemoryTotal)) : "";
    public string CpuChip => L.F("Processeur {0}", CpuPercent);
    public string MemoryChip => L.F("Mémoire {0}", MemoryAmount);

    /// Charge mémoire de Windows : au-delà de 80 %, le PC commence à ralentir.
    public int Pressure => snapshot?.MemoryLoad switch { >= 90 => 2, >= 80 => 1, _ => 0 };
    public string PressureText => Pressure switch
    {
        2 => L.T("Mémoire saturée : ferme des apps ou des onglets pour que ton PC respire."),
        1 => L.T("Mémoire sous tension : Windows commence à utiliser le disque en renfort."),
        _ => L.T("Mémoire suffisante pour ce que tu fais."),
    };

    bool byMemory;
    public bool SortByMemory { get => byMemory; set { if (Set(ref byMemory, value)) Raise(nameof(Rows)); } }

    bool showSystem;
    public bool ShowSystem { get => showSystem; set { if (Set(ref showSystem, value)) Raise(nameof(Rows)); } }

    public bool Loading => usages.Count == 0;

    public List<UsageRow> Rows =>
    [
        .. usages.Where(u => showSystem || !u.IsSystem)
            .OrderByDescending(u => byMemory ? u.Memory : u.Cpu)
            .Take(30).Select(u => new UsageRow(u, main)),
    ];
}

// MARK: Sécurité

public sealed class ProtectionRow(Protection protection)
{
    public string Title => protection.Title;
    public string Detail => "· " + protection.Detail;
    public string Explanation => protection.Explanation;
    /// 1 = actif, 0 = désactivé, -1 = inconnu.
    public int State => protection.IsOn switch { true => 1, false => 0, null => -1 };
    public bool IsOn => protection.IsOn == true;
    public bool IsOff => protection.IsOn == false;
    public bool IsUnknown => protection.IsOn is null;
    public bool CanOpen => IsOff && protection.Settings is not null;
    public void Open() => Shell.Open(protection.Settings!);
}

public sealed class FindingRow(AuditFinding finding)
{
    public string Name => finding.Name;
    public string Reason => finding.Reason;
    public string Location => finding.Location;
    public bool Danger => finding.Danger;
    public bool CanReveal => finding.RevealPath.Length > 0 && Shell.Exists(finding.RevealPath);
    public void Reveal() => Shell.Reveal(finding.RevealPath);
}

public sealed class SecurityViewModel(MainViewModel main) : Observable
{
    // Protections
    List<ProtectionRow>? protections;
    public List<ProtectionRow> Protections => protections ?? [];
    public bool LoadingProtections => protections is null;
    public bool AllOn => protections is { } p && p.All(r => !r.IsOff);
    public bool SomeOff => protections is { } p && p.Any(r => r.IsOff);
    public string ProtectionsSummary => protections is not { } p ? "" : AllOn ? L.T("Tout est activé") : L.F("{0} à activer", p.Count(r => r.IsOff));

    bool loaded;
    public void LoadIfNeeded()
    {
        if (loaded) return;
        loaded = true;
        _ = LoadProtections();
        _ = RunAudit();
    }

    async Task LoadProtections()
    {
        var list = await Task.Run(() => Security.Protections(main.Env));
        protections = [.. list.Select(p => new ProtectionRow(p))];
        RaiseAll();
    }

    // Programmes au démarrage
    AuditReport? audit;
    bool auditing;
    double auditProgress;
    string auditMessage = "";
    public bool IsAuditing => auditing;
    public bool HasAudit => audit is not null && !auditing;
    public double AuditProgress => auditProgress * 100;
    public string AuditMessage => auditMessage;
    public List<FindingRow> Findings => audit?.Findings.Select(f => new FindingRow(f)).ToList() ?? [];
    public bool HasFindings => HasAudit && audit!.Findings.Count > 0;
    int Dangers => audit?.Findings.Count(f => f.Danger) ?? 0;
    public bool AuditClean => HasAudit && audit!.Findings.Count == 0;
    public bool AuditDanger => HasAudit && Dangers > 0;

    public string AuditSummary => audit is not { } a ? ""
        : a.Findings.Count == 0 ? L.P(a.Checked, "{0} programme vérifié : rien de suspect.", "{0} programmes vérifiés : rien de suspect.")
        : string.Join(" · ", new[]
        {
            L.P(a.Checked, "{0} programme vérifié", "{0} programmes vérifiés"),
            Dangers > 0 ? L.P(Dangers, "{0} suspect", "{0} suspects") : null,
            a.Findings.Count > Dangers ? L.F("{0} à surveiller", a.Findings.Count - Dangers) : null,
        }.OfType<string>());

    public bool HasUnverifiable => HasAudit && audit!.Unverifiable > 0;
    public string UnverifiableText => audit is { Unverifiable: > 0 } a
        ? L.P(a.Unverifiable, "{0} programme n’a pas pu être vérifié (introuvable ou illisible).", "{0} programmes n’ont pas pu être vérifiés (introuvables ou illisibles).") : "";

    public async Task RunAudit()
    {
        if (auditing) return;
        auditing = true;
        auditProgress = 0;
        RaiseAll();
        var progress = new ScanProgress((fraction, message) => Dispatcher.UIThread.Post(() =>
        {
            auditProgress = fraction ?? auditProgress;
            auditMessage = message;
            Raise(nameof(AuditProgress));
            Raise(nameof(AuditMessage));
        }));
        audit = await Task.Run(() => Security.Audit(main.Env, progress));
        auditing = false;
        RaiseAll();
    }

    public void OpenStartup() => main.Go(Page.Startup);

    // Microsoft Defender
    CancellationTokenSource? scan;
    DefenderResult? result;
    string scanTarget = "";
    public bool IsDefenderScanning => scan is not null;
    public bool CanStartDefender => scan is null;
    public string DefenderStatus => L.F("Analyse en cours : {0}… Cela peut prendre plusieurs minutes.", scanTarget);
    public bool HasDefenderResult => result is not null && scan is null;
    public string DefenderResultText => result?.Message ?? "";
    public bool DefenderClean => result?.Outcome == DefenderOutcome.Clean;
    public bool DefenderThreats => result?.Outcome == DefenderOutcome.Threats;
    public bool DefenderFailed => result?.Outcome is DefenderOutcome.Failed or DefenderOutcome.Cancelled;

    public Task ScanQuick() => Scan(null, L.T("analyse rapide"));
    public Task ScanDownloads() => Scan(main.Env.Downloads, L.T("Téléchargements"));
    public Task ScanDocuments() => Scan(main.Env.Documents, L.T("Documents"));
    public Task ScanFolder(string folder) => Scan(folder, Path.GetFileName(folder.TrimEnd(Path.DirectorySeparatorChar)));

    async Task Scan(string? folder, string label)
    {
        if (scan is not null) return;
        scan = new CancellationTokenSource();
        scanTarget = label;
        RaiseAll();
        try { result = await Security.DefenderScan(folder, scan.Token); }
        finally
        {
            scan.Dispose();
            scan = null;
            RaiseAll();
        }
    }

    public void CancelDefender() => scan?.Cancel();
    public void OpenThreats() => Shell.Open("windowsdefender://threat");
}

// MARK: Carte du disque

public sealed record MapBlock(string Label, long Size, DiskNode? Node, int Index)
{
    public string SizeText => Format.Bytes(Size);
}

public sealed class DiskRow(DiskNode node, DiskNode parent, DiskMapViewModel owner)
{
    public string Name => node.Name;
    public double Fraction => parent.Size > 0 ? (double)node.Size / parent.Size * 100 : 0;
    public string SizeText => node.Unmeasured && node.Size == 0 ? L.T("Non mesuré (accès refusé)") : Format.Bytes(node.Size);
    public bool CanOpen => node.IsFolder;
    public void Open() => owner.Open(node);
    public void Reveal() => Shell.Reveal(node.Path);
}

public sealed class Crumb(DiskNode node, bool current, DiskMapViewModel owner)
{
    public string Name => node.Name;
    public bool CanGo => !current;
    public bool ShowSeparator => node.Parent is not null;
    public void Go() => owner.Open(node);
}

public sealed class DiskMapViewModel(MainViewModel main) : Observable
{
    /// Au-delà, les plus petits éléments sont regroupés dans un seul bloc.
    const int MaxBlocks = 40;

    DiskNode? root, current;
    bool scanning;
    string progressText = "";

    public bool IsScanning => scanning;
    public bool HasMap => current is not null && !scanning;
    public bool ShowPlaceholder => current is null && !scanning;
    public string ProgressText => progressText;
    public bool CanRescan => root is not null && !scanning;

    public string SummaryText => root is { } r && main.Disk is { } disk
        ? L.F("Ton dossier personnel occupe {0}. Windows, les apps et le reste du disque : {1}.", Format.Bytes(r.Size), Format.Bytes(Math.Max(0, disk.Used - r.Size)))
        : "";

    public async Task Scan()
    {
        if (scanning) return;
        scanning = true;
        progressText = L.T("Préparation…");
        RaiseAll();
        var home = main.Env.Home;
        var tree = await Task.Run(() => DiskMap.Build(home, (count, folder) => Dispatcher.UIThread.Post(() =>
        {
            progressText = L.F("{0} fichiers parcourus · {1}", count, main.Env.Tilde(folder));
            Raise(nameof(ProgressText));
        }), CancellationToken.None));
        root = current = tree;
        scanning = false;
        RaiseAll();
    }

    public void Open(DiskNode node)
    {
        if (!node.IsFolder) return;
        current = node;
        RaiseAll();
    }

    public List<Crumb> Crumbs => current?.Ancestors().Select(n => new Crumb(n, n == current, this)).ToList() ?? [];

    public List<MapBlock> Blocks
    {
        get
        {
            if (current is null) return [];
            var shown = current.Children.Take(MaxBlocks).Where(c => c.Size > 0).Select((c, i) => new MapBlock(c.Name, c.Size, c, i)).ToList();
            var rest = current.Children.Skip(MaxBlocks).Sum(c => c.Size) + current.SmallFiles;
            if (rest > 0) shown.Add(new MapBlock(L.T("Autres fichiers"), rest, null, shown.Count));
            return [.. shown.OrderByDescending(b => b.Size)];
        }
    }

    public List<DiskRow> Rows => current?.Children.Select(c => new DiskRow(c, current, this)).ToList() ?? [];
}
