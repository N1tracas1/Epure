using Avalonia.Threading;
using Epure.Core;
using FluentIcons.Common;

namespace Epure.ViewModels;

public sealed class MailRow(MailMessage message, MailViewModel owner) : Observable
{
    public bool IsSelected
    {
        get => owner.IsSelected(message);
        set => owner.Toggle(message, value);
    }
    public string Subject => message.Subject.Length == 0 ? L.T("(sans objet)") : message.Subject;
    public string Sender => message.Sender;
    public string SizeText => Format.Bytes(message.Size);
    public string DateText => Format.Date(message.Date);
    public Symbol Icon => message.IsRead ? Symbol.MailRead : Symbol.MailUnread;
    public bool IsUnread => !message.IsRead;
    public string ReadText => message.IsRead ? L.T("Lu") : L.T("Non lu");
}

/// Boîte mail, comme sur Mac, mais par Outlook classique : lecture seule pendant l’analyse,
/// chaque action après un récapitulatif, rien supprimé définitivement, aucun message envoyé.
public sealed class MailViewModel : Observable
{
    public MainViewModel Main { get; }
    MailScan scan = new([], [], []);
    Dictionary<MailCategory, List<MailMessage>> categories = [];
    readonly HashSet<string> selection = [];

    public MailViewModel(MainViewModel main)
    {
        Main = main;
        Categories = [.. Enum.GetValues<MailCategory>().Select(c => new CategoryChoice(Title(c), Icon(c),
            () => L.P(categories.GetValueOrDefault(c)?.Count ?? 0, "{0} message", "{0} messages"), () => Category == c, () => Category = c))];
    }

    public Page Page => Page.Mail;

    static string Title(MailCategory category) => category switch
    {
        MailCategory.Newsletters => L.T("Newsletters"),
        MailCategory.UnreadOld => L.T("Non lus anciens"),
        MailCategory.Large => L.T("Volumineux"),
        MailCategory.Old => L.T("Anciens"),
        _ => L.T("Doublons possibles"),
    };

    static Symbol Icon(MailCategory category) => category switch
    {
        MailCategory.Newsletters => Symbol.News,
        MailCategory.UnreadOld => Symbol.MailUnread,
        MailCategory.Large => Symbol.Attach,
        MailCategory.Old => Symbol.History,
        _ => Symbol.DocumentCopy,
    };

    // MARK: Analyse

    string? status;
    bool ready;
    (int Done, int Total)? acting;
    public Outlook.Failure? Failure { get; private set; }
    public bool IsIdle => status is null && !ready && Failure is null && acting is null;
    public bool IsAnalyzing => status is not null;
    public string StatusText => status ?? "";
    public bool IsReady => ready && status is null && acting is null;
    public bool IsFailed => Failure is not null && status is null;
    public bool IsActing => acting is not null;
    public double ActingValue => acting is { Total: > 0 } a ? 100.0 * a.Done / a.Total : 0;
    public string ActingText => acting is { } a ? L.F("{0} sur {1} messages traités…", a.Done, a.Total) : "";

    public async Task Analyze()
    {
        if (status is not null) return;
        status = L.T("Lecture de la boîte de réception… (jusqu’à une minute pour une grosse boîte)");
        Failure = null;
        RaiseAll();
        try
        {
            scan = await Task.Run(() => Outlook.Read(text => Dispatcher.UIThread.Post(() =>
            {
                status = text;
                Raise(nameof(StatusText));
            })));
            ready = true;
        }
        catch (Outlook.Failure failure)
        {
            Failure = failure;
            ready = false;
        }
        status = null;
        selection.Clear();
        Recategorize();
    }

    void Recategorize()
    {
        categories = MailRules.Categorize(scan.Messages, scan.Newsletters, DateTime.Now);
        Rebuild();
    }

    // MARK: Catégories, recherche, tri

    public List<CategoryChoice> Categories { get; }

    MailCategory category;
    public MailCategory Category
    {
        get => category;
        set
        {
            if (!Set(ref category, value)) return;
            selection.Clear();
            Rebuild();
        }
    }

    public string Criteria => L.F("Critère : {0} Analyse de {1} messages de la boîte de réception.", category switch
    {
        MailCategory.Newsletters => L.T("Expéditeurs qui t’ont écrit au moins 3 fois et dont les messages contiennent un lien de désinscription (en-tête List-Unsubscribe)."),
        MailCategory.UnreadOld => L.T("Messages jamais ouverts, reçus il y a plus de 30 jours."),
        MailCategory.Large => L.T("Messages de 1 Mo ou plus : en général à cause des pièces jointes."),
        MailCategory.Old => L.T("Messages reçus il y a plus d’un an."),
        _ => L.T("Même expéditeur, même objet et même taille. Le plus récent n’est pas listé : il est gardé."),
    }, scan.Messages.Count);

    string search = "";
    public string Search
    {
        get => search;
        set { if (Set(ref search, value ?? "")) Rebuild(); }
    }

    public List<string> SortOptions { get; } = [L.T("Plus anciens"), L.T("Taille"), L.T("Expéditeur")];
    int sortIndex;
    public int SortIndex
    {
        get => sortIndex;
        set { if (value >= 0 && Set(ref sortIndex, value)) Rebuild(); }
    }

    public List<MailRow> Rows { get; private set; } = [];
    List<MailMessage> visible = [];
    public bool ShowList => IsReady && visible.Count > 0;
    public bool IsEmpty => IsReady && visible.Count == 0;
    public string EmptyTitle => search.Length == 0 ? L.T("Rien dans cette catégorie") : L.T("Aucun résultat");
    public string EmptyText => search.Length == 0 ? L.T("Ta boîte de réception est propre de ce côté-là.") : L.F("Aucun message ne correspond à « {0} ».", search);

    void Rebuild()
    {
        var found = (categories.GetValueOrDefault(category) ?? []).Where(m => search.Length == 0
            || m.Subject.Contains(search, StringComparison.CurrentCultureIgnoreCase) || m.Sender.Contains(search, StringComparison.CurrentCultureIgnoreCase));
        visible = [.. sortIndex switch
        {
            1 => found.OrderByDescending(m => m.Size),
            2 => found.OrderBy(m => m.Sender, StringComparer.Create(L.Culture, true)),
            _ => found.OrderBy(m => m.Date),
        }];
        Rows = [.. visible.Select(m => new MailRow(m, this))];
        foreach (var row in Categories) row.RaiseAll();
        RaiseAll();
    }

    // MARK: Sélection

    public bool IsSelected(MailMessage message) => selection.Contains(message.Id);

    public void Toggle(MailMessage message, bool selected)
    {
        if (selected) selection.Add(message.Id); else selection.Remove(message.Id);
        RaiseSelection();
    }

    void RaiseSelection()
    {
        foreach (var name in new[] { nameof(HasSelection), nameof(SelectionTitle), nameof(SelectionText), nameof(SelectAllText) }) Raise(name);
    }

    List<MailMessage> Selected => [.. visible.Where(IsSelected)];
    public bool HasSelection => visible.Any(IsSelected);
    public string SelectionTitle => Selected is { Count: > 0 } s ? L.P(s.Count, "{0} message sélectionné", "{0} messages sélectionnés") : L.T("Rien de sélectionné");
    public string SelectionText => Selected is { Count: > 0 } s ? Format.Bytes(s.Sum(m => m.Size)) : L.T("Coche les messages à traiter");
    bool AllSelected => visible.Count > 0 && visible.All(IsSelected);
    public string SelectAllText => AllSelected ? L.T("Tout désélectionner") : L.T("Tout sélectionner");
    public bool ShowUnsubscribe => category == MailCategory.Newsletters;

    public void SelectAll()
    {
        if (AllSelected) selection.ExceptWith(visible.Select(m => m.Id));
        else selection.UnionWith(visible.Select(m => m.Id));
        foreach (var row in Rows) row.RaiseAll();
        RaiseSelection();
    }

    // MARK: Actions, toujours après un récapitulatif

    public void RequestTrash()
    {
        var selected = Selected;
        Main.Pending = new Confirmation(L.T("Mettre à la corbeille"), L.P(selected.Count,
            "{0} message, {1}, ira dans les Éléments supprimés d’Outlook. Il reste récupérable tant que ce dossier n’est pas vidé. Rien n’est supprimé définitivement par Épure.",
            "{0} messages, {1}, iront dans les Éléments supprimés d’Outlook. Ils restent récupérables tant que ce dossier n’est pas vidé. Rien n’est supprimé définitivement par Épure.",
            Format.Bytes(selected.Sum(m => m.Size))), L.T("Mettre à la corbeille"), true, () => Move(selected, archive: false));
    }

    public void RequestArchive()
    {
        var selected = Selected;
        Main.Pending = new Confirmation(L.T("Archiver"), L.P(selected.Count,
            "{0} message, {1}, sera déplacé dans le dossier « Archives » de son compte. Réversible : tu le retrouveras dans Archives. Un compte sans dossier d’archives sera signalé, ses messages ne bougeront pas.",
            "{0} messages, {1}, seront déplacés dans le dossier « Archives » de leur compte. Réversible : tu les retrouveras dans Archives. Un compte sans dossier d’archives sera signalé, ses messages ne bougeront pas.",
            Format.Bytes(selected.Sum(m => m.Size))), L.T("Archiver"), false, () => Move(selected, archive: true));
    }

    public void RequestUnsubscribe()
    {
        var addresses = Selected.Select(m => m.Address).Distinct().Order().ToList();
        var links = addresses.Where(scan.Unsubscribe.ContainsKey).Select(a => scan.Unsubscribe[a]).ToList();
        var text = L.P(links.Count,
            "La page de désinscription de {0} expéditeur va s’ouvrir dans ton navigateur : termine la désinscription sur la page si elle le demande. Aucun message n’est déplacé ni supprimé.",
            "La page de désinscription de {0} expéditeurs va s’ouvrir dans ton navigateur : termine la désinscription sur chaque page si elle le demande. Aucun message n’est déplacé ni supprimé.");
        var hosts = links.Select(u => u.Host).Distinct().Order().ToList();
        if (hosts.Count > 0) text += " " + L.F("Sites : {0}.", string.Join(", ", hosts.Take(MailRules.UnsubscribeLimit)) + (hosts.Count > MailRules.UnsubscribeLimit ? "…" : ""));
        if (links.Count > MailRules.UnsubscribeLimit) text += " " + L.F("Seules les {0} premières pages s’ouvriront ; relance pour les suivantes.", MailRules.UnsubscribeLimit);
        var withoutLink = addresses.Count - links.Count;
        if (withoutLink > 0) text += " " + L.P(withoutLink,
            "{0} expéditeur ne propose qu’un désabonnement par e-mail : il est ignoré, car Épure n’envoie jamais de message à ta place.",
            "{0} expéditeurs ne proposent qu’un désabonnement par e-mail : ils sont ignorés, car Épure n’envoie jamais de message à ta place.");
        Main.Pending = new Confirmation(L.T("Se désabonner"), text, L.T("Se désabonner"), false, () =>
        {
            var opened = links.Take(MailRules.UnsubscribeLimit).ToList();
            if (!Main.Env.CanModify) { Main.Notice = Main.PreviewNotice; return Task.CompletedTask; }
            foreach (var url in opened) Shell.Open(url.AbsoluteUri);
            Main.Notice = new Notice(L.P(opened.Count, "{0} page de désinscription ouverte dans le navigateur.", "{0} pages de désinscription ouvertes dans le navigateur."));
            return Task.CompletedTask;
        });
    }

    async Task Move(List<MailMessage> selected, bool archive)
    {
        if (!Main.Env.CanModify) { Main.Notice = Main.PreviewNotice; return; }
        acting = (0, selected.Count);
        RaiseAll();
        HashSet<string> moved = [];
        List<string> errors = [];
        try
        {
            (moved, errors) = await Task.Run(() => Outlook.Move(selected, archive, done => Dispatcher.UIThread.Post(() =>
            {
                acting = (done, selected.Count);
                Raise(nameof(ActingValue));
                Raise(nameof(ActingText));
            })));
        }
        catch (Exception e) when (e is Outlook.Failure or System.Runtime.InteropServices.COMException) { errors.Add(e.Message); }
        acting = null;
        scan.Messages.RemoveAll(m => moved.Contains(m.Id));
        selection.ExceptWith(moved);
        Recategorize();
        var done = archive
            ? L.P(moved.Count, "{0} message archivé.", "{0} messages archivés.")
            : L.P(moved.Count, "{0} message mis à la corbeille.", "{0} messages mis à la corbeille.");
        var failed = selected.Count - moved.Count;
        Main.Notice = failed == 0 ? new Notice(done) : new Notice(done + " " + L.P(failed, "{0} message non traité : {1}.", "{0} messages non traités : {1}.",
            string.Join(" ; ", errors.Distinct().Take(2))), IsError: true);
    }
}
