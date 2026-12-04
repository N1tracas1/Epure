using System.Globalization;
using Epure.Core;

namespace Epure.ViewModels;

/// Une rubrique qui analyse le disque (fichiers inutiles, apps, corbeille…) : résultats, sélection, actions.
public sealed class ModuleViewModel(Page page, MainViewModel main) : Observable
{
    public Page Page { get; } = page;
    public MainViewModel Main { get; } = main;

    List<ItemViewModel>? results;
    List<string> notes = [];

    public string Title => Page.Title();
    public string Explanation => Page.Explanation();
    public Safety Safety => Page.Safety();
    public string SafetyText => Safety.Text();

    public bool HasResults => results is not null;

    public void Open() => Main.Go(Page);
    public Task Scan() => Main.Scan(Page);
    public bool CanScan => !Main.IsBusy;
    public void Act() => Main.RequestTrash(Page);
    public long TotalSize => results?.Sum(i => i.Item.Size) ?? 0;
    public int Count => results?.Count ?? 0;
    /// Démarrage : programmes lancés à l’ouverture de session (hors tâches, services et extensions).
    public int ActiveStartupApps => results?.Count(i => i.Category == 1 && i.StartupEnabled) ?? 0;
    /// Démarrage : éléments qui lancent un programme disparu.
    public List<string> BrokenStartup => [.. results?.Where(i => Core.Startup.IsBroken(i.Item)).Select(i => i.Item.Name) ?? []];
    public IReadOnlyList<string> Notes => HasResults && !IsScanning ? notes : [];

    /// Analyse de cette rubrique en cours (ou de l’accueil, qui la remplit).
    public bool IsScanning => Main.ScanningPage == Page || (Main.ScanningPage == Page.Home && Pages.HomeScan.Contains(Page));
    public bool ShowList => !IsScanning && Items.Count > 0;
    public bool ShowEmpty => !IsScanning && results is not null && Items.Count == 0;
    /// Le filtre du démarrage ne garde rien, alors que la rubrique a des éléments.
    bool FilteredOut => results is { Count: > 0 };
    public bool ShowPlaceholder => !IsScanning && results is null;
    public bool ShowActionBar => ShowList && Page != Page.Startup;

    public string EmptyTitle => FilteredOut ? L.T("Rien dans cette catégorie") : notes.Count == 0 ? L.T("Rien à nettoyer ici") : L.T("Rien trouvé dans ce qu’Épure a pu lire");
    public string EmptyText => FilteredOut ? L.T("Choisis « Tout » pour voir le reste.") : notes.Count == 0 ? Page.EmptyMessage() : L.T("Une partie du disque n’a pas pu être analysée (voir l’avertissement ci-dessus).");
    public string PlaceholderText => Main.IsScanning ? L.T("Une autre analyse est en cours. Patiente quelques instants.") : L.T("Lance l’analyse pour voir ce qui peut être nettoyé.");

    /// Liste triée selon le choix de l’utilisateur ; le démarrage garde son ordre (les tiens d’abord).
    public List<ItemViewModel> Items
    {
        get
        {
            if (results is null) return [];
            if (Page == Page.Startup) return category == 0 ? results : [.. results.Where(i => i.Category == category)];
            return Main.Sort switch
            {
                SortOrder.Name => [.. results.OrderBy(i => i.Item.Name, StringComparer.Create(L.Culture, CompareOptions.IgnoreCase | CompareOptions.NumericOrdering))],
                SortOrder.Date => [.. results.OrderBy(i => i.Item.Date ?? DateTime.MaxValue)],
                _ => [.. results.OrderByDescending(i => i.EffectiveSize)],
            };
        }
    }

    public void SetResults(List<ScanItem>? items, List<string> newNotes)
    {
        results = items?.Select(i => new ItemViewModel(i, this)).ToList();
        notes = newNotes;
        RaiseAll();
    }

    /// Retire les éléments partis à la corbeille (ou désinstallés).
    public void Remove(Func<ItemViewModel, bool> gone)
    {
        if (results is null || results.RemoveAll(i => gone(i)) == 0) return;
        RaiseAll();
    }

    // MARK: Sélection

    public List<ItemViewModel> Selected => results?.Where(i => i.IsSelected).ToList() ?? [];
    public long SelectedSize => Selected.Sum(i => i.EffectiveSize);
    public bool CanAct => Selected.Count > 0 && !Main.IsBusy;

    public string SelectionTitle => Page == Page.Trash
        ? L.P(Count, "{0} élément dans la corbeille", "{0} éléments dans la corbeille")
        : Selected.Count == 0 ? L.T("Rien de sélectionné") : L.P(Selected.Count, "{0} élément sélectionné", "{0} éléments sélectionnés");

    public string SelectionText => Page switch
    {
        Page.Trash when Selected.Count > 0 => L.P(Selected.Count, "{0} coché à remettre en place", "{0} cochés à remettre en place"),
        Page.Trash => L.F("{0} récupérables", Format.Bytes(TotalSize)),
        _ when Selected.Count == 0 => L.T("Coche ce que tu veux supprimer"),
        _ => L.F("{0} à libérer", Format.Bytes(SelectedSize)),
    };

    public string ActionText => Page switch { Page.Apps => L.T("Désinstaller"), Page.System => L.T("Nettoyer"), _ => L.T("Mettre à la corbeille") };
    public bool IsTrash => Page == Page.Trash;
    public bool CanRestore => Page == Page.Trash && Selected.Count > 0 && !Main.IsBusy;

    // Corbeille : journal de ce qu’Épure y a mis.
    List<HistoryEntry>? history;
    public bool ShowHistory => history is not null;
    public bool HistoryEmpty => history is [];
    public List<HistoryRow> HistoryRows => [.. (history ?? []).Select(e => new HistoryRow(e.Date.ToString("g", L.Culture), Main.Env.Tilde(e.Path), e.Path, Format.Bytes(e.Size)))];

    public void ToggleHistory()
    {
        history = history is null ? Core.History.Load() : null;
        Raise(nameof(ShowHistory)); Raise(nameof(HistoryEmpty)); Raise(nameof(HistoryRows));
    }

    public void ClearHistory() => Main.Pending = new Confirmation(L.T("Effacer l’historique ?"), L.T("Seul le journal est effacé : les fichiers restent dans la corbeille."),
        L.T("Effacer"), true, () =>
        {
            Core.History.Save([]);
            history = [];
            Raise(nameof(HistoryEmpty)); Raise(nameof(HistoryRows));
            return Task.CompletedTask;
        });

    public bool CanToggleAll => Page != Page.Startup && results is { Count: > 0 };
    public string ToggleAllText => results is { Count: > 0 } r && r.All(i => i.IsSelected) ? L.T("Tout désélectionner") : L.T("Tout sélectionner");

    public void ToggleAll()
    {
        if (results is null) return;
        var select = !results.All(i => i.IsSelected);
        foreach (var item in results) item.SetSelected(select);
        SelectionChanged();
    }

    public void SelectionChanged()
    {
        foreach (var name in new[] { nameof(Selected), nameof(SelectedSize), nameof(CanAct), nameof(SelectionTitle), nameof(SelectionText), nameof(CanRestore), nameof(ToggleAllText) }) Raise(name);
        if (Page == Page.Junk) Main.RaiseHome();
    }

    // MARK: Réglages de la rubrique

    public bool ShowThreshold => Page is Page.LargeFiles or Page.Duplicates;
    int[] Presets => Page == Page.LargeFiles ? Settings.LargeFilePresets : Settings.DuplicatePresets;
    public List<string> ThresholdOptions => [.. Presets.Select(mb => L.F("{0} et plus", Format.Bytes(mb * 1_048_576L)))];

    public int ThresholdIndex
    {
        get => Math.Max(0, Array.IndexOf(Presets, Page == Page.LargeFiles ? Main.Settings.LargeFileMegabytes : Main.Settings.DuplicateMegabytes));
        set
        {
            if (value < 0 || value >= Presets.Length || value == ThresholdIndex) return;
            if (Page == Page.LargeFiles) Main.Settings.LargeFileMegabytes = Presets[value];
            else Main.Settings.DuplicateMegabytes = Presets[value];
            Main.Settings.Save();
            Raise(nameof(ThresholdIndex));
            if (HasResults) _ = Main.Scan(Page);
        }
    }

    public bool ShowSort => Page != Page.Startup;

    // Démarrage : filtre par sorte (programmes, tâches, services, extensions).
    /// Libellés fixes : s’ils changeaient avec les résultats, la liste déroulante perdrait sa sélection.
    public List<string> CategoryOptions { get; } = [L.T("Tout"), L.T("Programmes"), L.T("Tâches planifiées"), L.T("Services"), L.T("Extensions")];
    int category;
    public bool ShowCategories => Page == Page.Startup && results is { Count: > 0 };

    public int CategoryIndex
    {
        get => category;
        set { if (value >= 0 && value < CategoryOptions.Count && Set(ref category, value)) RaiseAll(); }
    }

    /// Message d’information propre à la rubrique, avec un bouton vers l’outil de Windows qui va plus loin.
    public string? InfoText => Page switch
    {
        Page.Junk => L.T("Les fichiers de Windows lui-même (mises à jour téléchargées, ancienne version de Windows, veille prolongée) sont dans la rubrique Fichiers système."),
        Page.Apps => L.T("Les apps installées depuis le Microsoft Store se désinstallent depuis les Paramètres de Windows."),
        _ => null,
    };

    public string? InfoButton => Page switch
    {
        Page.Junk => L.T("Fichiers système"),
        Page.Apps => L.T("Ouvrir les apps installées…"),
        _ => null,
    };

    public bool HasInfo => InfoText is not null && !IsScanning;

    public void OpenInfo()
    {
        switch (Page)
        {
            case Page.Junk: Main.Go(Page.System); break;
            case Page.Apps: Shell.Open("ms-settings:appsfeatures"); break;
        }
    }

    /// Résumé d’une carte de l’accueil.
    public string Summary
    {
        get
        {
            if (IsScanning) return L.T("Analyse en cours…");
            if (results is null) return L.T("Pas encore analysé");
            if (results.Count == 0) return Page.EmptyMessage();
            var size = Format.Bytes(TotalSize);
            return Page switch
            {
                Page.Junk => L.F("{0} à libérer", size),
                Page.LargeFiles => L.P(Count, "{0} fichier · {1}", "{0} fichiers · {1}", size),
                Page.Duplicates => L.P(Count, "{0} copie · {1}", "{0} copies · {1}", size),
                Page.Apps => L.P(Count, "{0} app installée", "{0} apps installées"),
                Page.Startup => L.P(Count, "{0} élément au démarrage", "{0} éléments au démarrage"),
                Page.Trash => L.F("{0} dans la corbeille", size),
                _ => L.F("{0} à vérifier", size),
            };
        }
    }

    /// Pastille de la barre latérale.
    public string? Badge => results is { Count: > 0 } && !IsScanning
        ? Page is Page.Apps or Page.Startup ? Count.ToString(L.Culture) : Format.Bytes(TotalSize)
        : null;
}

public sealed class ItemViewModel : Observable
{
    public ItemViewModel(ScanItem item, ModuleViewModel owner)
    {
        Item = item;
        Owner = owner;
        selected = item.Recommended;
        Related = [.. item.Related.Select(f => new RelatedViewModel(f, this))];
        startupEnabled = item.Startup?.Enabled ?? item.ScheduledTask?.Enabled ?? item.Service?.StartsWithWindows ?? item.Extension?.Enabled ?? false;
    }

    public ScanItem Item { get; }
    public ModuleViewModel Owner { get; }
    public List<RelatedViewModel> Related { get; }

    public string Name => Item.Name;
    public string Detail => Item.Detail;

    bool selected;
    public bool IsSelected
    {
        get => selected;
        set { if (Set(ref selected, value)) Owner.SelectionChanged(); }
    }

    public void SetSelected(bool value) => Set(ref selected, value, nameof(IsSelected));

    public bool CanSelect => Item.Kind != Page.Startup;

    /// Taille, moins les fichiers liés que l’utilisateur a décochés.
    public long EffectiveSize => Item.Size - Related.Where(r => !r.IsIncluded).Sum(r => r.File.Size);
    public bool ShowSize => Item.Kind != Page.Startup;
    public string SizeText => Format.Bytes(EffectiveSize);

    public string DateText => Item.Date is not { } date
        ? (Item.Kind == Page.Apps ? L.T("Date d’installation inconnue") : "")
        : Item.Kind switch
        {
            Page.Apps => L.F("Installée le {0}", Format.Date(date)),
            Page.Trash => L.F("Jetée le {0}", Format.Date(date)),
            Page.Downloads or Page.Orphans => L.F("Utilisé le {0}", Format.Date(date)),
            _ => L.F("Modifié le {0}", Format.Date(date)),
        };

    public bool CanReveal => Item.Path.Length > 0 && Item.Kind != Page.Trash;
    public void Reveal() => Shell.Reveal(Item.Path);

    // Fichiers liés (restes d’une app)
    public bool HasRelated => Related.Count > 0;
    public string RelatedLabel => L.P(Related.Count(r => r.IsIncluded), "{0} fichier lié", "{0} fichiers liés");

    bool expanded;
    public bool IsExpanded { get => expanded; set => Set(ref expanded, value); }
    public void ToggleExpanded() => IsExpanded = !IsExpanded;

    public void RelatedChanged()
    {
        Raise(nameof(SizeText));
        Raise(nameof(RelatedLabel));
        Raise(nameof(EffectiveSize));
        Owner.SelectionChanged();
    }

    // Démarrage : interrupteur réversible, comme dans le Gestionnaire des tâches.
    public bool IsStartup => Item.Startup is not null || Item.ScheduledTask is not null || Item.Service is not null;
    /// 1 programme, 2 tâche planifiée, 3 service, 4 extension (l’ordre du filtre de la rubrique).
    public int Category => Item.ScheduledTask is not null ? 2 : Item.Service is not null ? 3 : Item.Extension is not null ? 4 : 1;

    bool startupEnabled;
    public bool StartupEnabled
    {
        get => startupEnabled;
        set
        {
            if (value == startupEnabled) return;
            if (Owner.Main.SetStartup(this, value)) startupEnabled = value;
            Raise(nameof(StartupEnabled));
            Raise(nameof(StartupText));
        }
    }

    public string StartupText => startupEnabled ? L.T("Activé") : L.T("Désactivé");

    /// Après une confirmation : l’interrupteur suit ce que Windows a vraiment appliqué.
    public void SetStartupEnabled(bool value)
    {
        startupEnabled = value;
        Raise(nameof(StartupEnabled));
        Raise(nameof(StartupText));
    }

    // Extension : Épure ne touche pas aux fichiers du navigateur, il ouvre sa page des extensions.
    public bool IsExtension => Item.Extension is not null;
    public string ExtensionText => Item.Extension?.Enabled == true ? L.T("Activée") : L.T("Désactivée");
    public bool CanManage => Item.Extension is { Policy: false };
    public Task Manage() => Owner.Main.ManageExtension(Item.Extension!);
}

public sealed class RelatedViewModel(RelatedFile file, ItemViewModel owner) : Observable
{
    public RelatedFile File { get; } = file;
    public string PathText => owner.Owner.Main.Env.Tilde(File.Path);
    public string SizeText => Format.Bytes(File.Size);

    bool included = true;
    public bool IsIncluded
    {
        get => included;
        set { if (Set(ref included, value)) owner.RelatedChanged(); }
    }

    public void Reveal() => Shell.Reveal(File.Path);
}

public sealed record HistoryRow(string Date, string Place, string Path, string Size);
