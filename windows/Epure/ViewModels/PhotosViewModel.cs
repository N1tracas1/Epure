using FluentIcons.Common;
using Avalonia.Media.Imaging;
using Avalonia.Threading;
using Epure.Core;

namespace Epure.ViewModels;

/// Une vignette : cliquer dessus la coche (à supprimer) ou la décoche (gardée).
public sealed class PhotoTile(PhotoInfo info, bool kept, PhotosViewModel owner) : Observable
{
    public PhotoInfo Info { get; } = info;
    public bool IsSelected => owner.IsSelected(Info.Path);
    public bool IsKept => !IsSelected;
    /// Badge « Suggérée » sur la photo qu’Épure propose de garder dans un groupe.
    public bool ShowSuggested => kept && !IsSelected;
    public bool IsVideo => Info.IsVideo;
    public string Caption => owner.Caption(Info);
    public string Tip => IsSelected ? L.T("Sera supprimée. Clique pour la garder.") : L.T("Gardée. Clique pour la supprimer.");
    public void Toggle() => owner.Toggle(Info.Path);
    public void Enlarge() => owner.Enlarge(Info);

    Bitmap? image;
    bool loading;
    /// Chargée la première fois qu’elle est affichée.
    public Bitmap? Image
    {
        get
        {
            if (image is null && !loading && !Info.IsVideo)
            {
                loading = true;
                _ = Load();
            }
            return image;
        }
    }

    async Task Load()
    {
        var path = Info.Path;
        if (await Task.Run(() => PhotoLibrary.Thumbnail(path, 300)) is { } stream) image = new Bitmap(stream);
        Raise(nameof(Image));
    }
}

public sealed class PhotoGroupRow(string title, List<PhotoTile> tiles)
{
    public string Title { get; } = title;
    public List<PhotoTile> Tiles { get; } = tiles;
}

/// Photos semblables, comme sur Mac, mais dans les dossiers Images et Vidéos : rien n’est supprimé sans clic,
/// et tout part à la corbeille.
public sealed class PhotosViewModel : Observable
{
    public MainViewModel Main { get; }
    PhotoScan scan = new();
    readonly HashSet<string> deleted = new(StringComparer.OrdinalIgnoreCase);
    readonly HashSet<string> selection = new(StringComparer.OrdinalIgnoreCase);
    List<PhotoGroup> groups = [];

    public PhotosViewModel(MainViewModel main)
    {
        Main = main;
        Categories = [.. Enum.GetValues<PhotoCategory>().Select(c => new CategoryChoice(
            c switch { PhotoCategory.Similar => L.T("Semblables"), PhotoCategory.Screenshots => L.T("Captures d’écran"), _ => L.T("Vidéos lourdes") },
            c switch { PhotoCategory.Similar => Symbol.ImageMultiple, PhotoCategory.Screenshots => Symbol.Screenshot, _ => Symbol.Video },
            () => Summary(Items(c)), () => Category == c, () => Category = c))];
    }

    public Page Page => Page.Photos;

    // MARK: Analyse

    bool analyzing, ready;
    public bool IsIdle => !analyzing && !ready;
    public bool IsAnalyzing => analyzing;
    public bool IsReady => ready && !analyzing;
    (int Done, int Total) progress;
    public bool ProgressKnown => progress.Total > 0;
    public double ProgressValue => progress.Total > 0 ? 100.0 * progress.Done / progress.Total : 0;
    public string ProgressText => progress.Total > 0 ? L.F("{0} sur {1} photos comparées…", progress.Done, progress.Total) : L.T("Lecture du dossier Images…");

    public async Task Analyze()
    {
        if (analyzing) return;
        analyzing = true;
        progress = (0, 0);
        RaiseAll();
        var env = Main.Env;
        scan = await Task.Run(() => PhotoLibrary.Read(env, (done, total) => Dispatcher.UIThread.Post(() =>
        {
            progress = (done, total);
            Raise(nameof(ProgressKnown));
            Raise(nameof(ProgressValue));
            Raise(nameof(ProgressText));
        })));
        deleted.Clear();
        selection.Clear();
        analyzing = false;
        ready = true;
        Refresh(reselect: true);
    }

    /// Refait les listes ; `reselect` recoche les photos proposées des groupes (après un changement de niveau).
    void Refresh(bool reselect)
    {
        var previous = groups.SelectMany(g => g.Photos).Select(p => p.Path).ToList();
        var maxBits = similarity.MaxBits();
        var links = scan.Links
            .Where(l => l.Distance <= maxBits && !deleted.Contains(scan.Photos[l.A].Path) && !deleted.Contains(scan.Photos[l.B].Path))
            .Select(l => (l.A, l.B));
        groups = [.. PhotoRules.Groups(scan.Photos.Count, links).Select(indices =>
        {
            var members = indices.Select(i => scan.Photos[i]).ToList();
            return new PhotoGroup(members, PhotoRules.Best(members, scan.Sharpness));
        })];
        if (reselect)
        {
            selection.ExceptWith(previous);
            selection.UnionWith(groups.SelectMany(g => g.Photos.Where(p => p.Path != g.Keep).Select(p => p.Path)));
        }
        Rebuild();
    }

    // MARK: Catégories

    public List<CategoryChoice> Categories { get; }

    PhotoCategory category;
    public PhotoCategory Category
    {
        get => category;
        set { if (Set(ref category, value)) Rebuild(); }
    }

    public List<PhotoInfo> Items(PhotoCategory category) => category switch
    {
        PhotoCategory.Similar => [.. groups.SelectMany(g => g.Photos)],
        PhotoCategory.Screenshots => [.. scan.Screenshots.Where(p => !deleted.Contains(p.Path))],
        _ => [.. scan.Videos.Where(p => !deleted.Contains(p.Path))],
    };

    public string Summary(List<PhotoInfo> items) => L.P(items.Count, "{0} élément · {1}", "{0} éléments · {1}", Format.Bytes(items.Sum(p => p.Size)));

    public string Criteria => category switch
    {
        PhotoCategory.Similar => L.T("Photos prises à moins d’une minute d’écart et jugées proches par Épure. Dans chaque groupe, la plus nette, sinon la plus grande est gardée ; les autres sont cochées."),
        PhotoCategory.Screenshots => L.T("Captures d’écran de plus de 30 jours. Rien n’est coché : beaucoup servent de mémo."),
        _ => L.T("Vidéos de 100 Mo ou plus, les plus lourdes d’abord. Rien n’est coché."),
    };

    public bool IsSimilar => category == PhotoCategory.Similar;
    public List<string> SimilarityOptions { get; } = [L.T("Quasi identiques"), L.T("Très proches"), L.T("Ressemblantes")];
    Similarity similarity = Similarity.Close;
    public int SimilarityIndex
    {
        get => (int)similarity;
        set
        {
            if (value < 0 || value == (int)similarity) return;
            similarity = (Similarity)value;
            Refresh(reselect: true);
        }
    }

    // MARK: Contenu

    public List<PhotoGroupRow> Groups { get; private set; } = [];
    public List<PhotoTile> Tiles { get; private set; } = [];
    List<PhotoInfo> visible = [];
    public bool IsEmpty => IsReady && visible.Count == 0;
    public bool ShowActionBar => IsReady && visible.Count > 0;
    public bool ShowGroups => IsReady && IsSimilar && visible.Count > 0;
    public bool ShowTiles => IsReady && !IsSimilar && visible.Count > 0;

    void Rebuild()
    {
        visible = Items(category);
        Groups = !IsSimilar ? [] : [.. groups.Select(g => new PhotoGroupRow(
            L.F("{0} · {1} photos", Format.Date(g.Photos[0].Date), g.Photos.Count),
            [.. g.Photos.Select(p => new PhotoTile(p, p.Path == g.Keep, this))]))];
        Tiles = IsSimilar ? [] : [.. visible.Select(p => new PhotoTile(p, false, this))];
        RaiseAll();
        foreach (var row in Categories) row.RaiseAll();
    }

    public string Caption(PhotoInfo photo) => IsSimilar ? Format.Bytes(photo.Size) : $"{Format.Bytes(photo.Size)} · {Format.Date(photo.Date)}";

    // MARK: Sélection

    public bool IsSelected(string path) => selection.Contains(path);

    public void Toggle(string path)
    {
        if (!selection.Remove(path)) selection.Add(path);
        foreach (var tile in Groups.SelectMany(g => g.Tiles).Concat(Tiles).Where(t => t.Info.Path == path)) tile.RaiseAll();
        RaiseSelection();
    }

    List<PhotoInfo> Selected => [.. visible.Where(p => selection.Contains(p.Path))];
    public bool HasSelection => Selected.Count > 0;
    public string SelectionText => Selected is { Count: > 0 } s
        ? L.P(s.Count, "{0} élément à supprimer · {1}", "{0} éléments à supprimer · {1}", Format.Bytes(s.Sum(p => p.Size)))
        : L.T("Rien de sélectionné");
    public bool ShowSelectAll => !IsSimilar;
    public string SelectAllText => Selected.Count == visible.Count ? L.T("Tout désélectionner") : L.T("Tout sélectionner");

    public void SelectAll()
    {
        if (Selected.Count == visible.Count) selection.ExceptWith(visible.Select(p => p.Path));
        else selection.UnionWith(visible.Select(p => p.Path));
        foreach (var tile in Tiles) tile.RaiseAll();
        RaiseSelection();
    }

    void RaiseSelection()
    {
        Raise(nameof(HasSelection));
        Raise(nameof(SelectionText));
        Raise(nameof(SelectAllText));
    }

    public void Delete() => Main.RequestRecycle([.. Selected.Select(p => (p.Path, p.Size))], moved =>
    {
        deleted.UnionWith(moved);
        selection.ExceptWith(moved);
        Refresh(reselect: false);
    });

    // MARK: Aperçu

    PhotoInfo? preview;
    Bitmap? previewImage;
    public bool HasPreview => preview is not null;
    public Bitmap? PreviewImage => previewImage;
    public string PreviewCaption => preview is { } p ? $"{Format.Date(p.Date)} · {Format.Bytes(p.Size)}" : "";

    public async void Enlarge(PhotoInfo photo)
    {
        preview = photo;
        previewImage = null;
        RaiseAll();
        if (photo.IsVideo) return;
        var stream = await Task.Run(() => PhotoLibrary.Thumbnail(photo.Path, 1400));
        if (preview != photo || stream is null) return;
        previewImage = new Bitmap(stream);
        Raise(nameof(PreviewImage));
    }

    public void ClosePreview()
    {
        preview = null;
        previewImage = null;
        RaiseAll();
    }

    public void RevealPreview()
    {
        if (preview is { } p) Shell.Reveal(p.Path);
    }
}
