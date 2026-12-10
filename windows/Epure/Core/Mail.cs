using System.Runtime.InteropServices;
using System.Text.RegularExpressions;
using Microsoft.CSharp.RuntimeBinder;

namespace Epure.Core;

/// Un message de la boîte de réception, réduit à ses métadonnées : jamais le contenu ni les pièces jointes.
/// `Id` et `Store` sont les identifiants Outlook du message et de son compte.
public sealed record MailMessage(string Id, string Store, string Sender, string Subject, DateTime Date, long Size, bool IsRead)
{
    public string Address => MailRules.Address(Sender);
}

public enum MailCategory { Newsletters, UnreadOld, Large, Old, Duplicates }

/// Résultat de l’analyse : les messages, les expéditeurs de newsletters et leur page de désinscription.
public sealed record MailScan(List<MailMessage> Messages, HashSet<string> Newsletters, Dictionary<string, Uri> Unsubscribe);

/// Règles de classement, les mêmes que sur Mac (MailCleaner.swift) : fonctions pures, testées dans Checks.cs.
public static class MailRules
{
    public static readonly TimeSpan UnreadAge = TimeSpan.FromDays(30);
    public static readonly TimeSpan OldAge = TimeSpan.FromDays(365);
    public const long LargeSize = 1_048_576;
    public const int NewsletterMinimum = 3;
    /// Pages de désinscription ouvertes au plus par clic : pas de rafale d’onglets.
    public const int UnsubscribeLimit = 10;

    /// Adresse seule, en minuscules : « Nom &lt;a@b.fr&gt; » → « a@b.fr ».
    public static string Address(string sender)
    {
        int open = sender.LastIndexOf('<'), close = sender.LastIndexOf('>');
        return (open >= 0 && open < close ? sender[(open + 1)..close] : sender).Trim().ToLowerInvariant();
    }

    public static Dictionary<MailCategory, List<MailMessage>> Categorize(IReadOnlyList<MailMessage> messages, IReadOnlySet<string> newsletterSenders, DateTime now)
    {
        var result = Enum.GetValues<MailCategory>().ToDictionary(c => c, _ => new List<MailMessage>());
        foreach (var message in messages)
        {
            var age = now - message.Date;
            if (newsletterSenders.Contains(message.Address)) result[MailCategory.Newsletters].Add(message);
            if (!message.IsRead && age > UnreadAge) result[MailCategory.UnreadOld].Add(message);
            if (message.Size >= LargeSize) result[MailCategory.Large].Add(message);
            if (age > OldAge) result[MailCategory.Old].Add(message);
        }
        // Même expéditeur, même objet, même taille : le plus récent est gardé, les autres listés.
        foreach (var group in messages.GroupBy(m => (m.Address, m.Subject, m.Size)).Where(g => g.Count() > 1))
            result[MailCategory.Duplicates].AddRange(group.OrderByDescending(m => m.Date).Skip(1));
        return result;
    }

    /// Expéditeurs assez fréquents pour vérifier s’il s’agit d’une newsletter : leur message le plus récent sert de témoin.
    public static Dictionary<string, MailMessage> NewsletterCandidates(IEnumerable<MailMessage> messages) =>
        messages.GroupBy(m => m.Address).Where(g => g.Count() >= NewsletterMinimum).ToDictionary(g => g.Key, g => g.MaxBy(m => m.Date)!);

    /// Valeur d’un en-tête dans les en-têtes bruts d’un message, lignes repliées comprises.
    public static string? Header(string headers, string name)
    {
        var unfolded = Regex.Replace(headers, @"\r?\n[ \t]+", " ");
        return unfolded.Split('\n')
            .Where(line => line.StartsWith(name + ":", StringComparison.OrdinalIgnoreCase))
            .Select(line => line[(name.Length + 1)..].Trim())
            .FirstOrDefault();
    }

    /// « &lt;mailto:x&gt;, &lt;https://y&gt; » → https://y. Le désabonnement par e-mail n’est jamais utilisé.
    public static Uri? UnsubscribeUrl(string header)
    {
        var link = header.Split(',').Select(p => p.Trim(' ', '<', '>', '\t', '\r', '\n'))
            .FirstOrDefault(p => p.StartsWith("https://", StringComparison.OrdinalIgnoreCase));
        // Pas d’identifiants cachés dans l’adresse (https://banque.fr@piege.com) et un vrai site.
        return Uri.TryCreate(link, UriKind.Absolute, out var url) && url.Host.Length > 0 && url.UserInfo.Length == 0
            && !link!.StartsWith("https:///", StringComparison.Ordinal) ? url : null;
    }
}

/// Outlook classique (celui d’Office ou de Microsoft 365), piloté par COM : le seul moyen de lire une boîte mail
/// sous Windows. Le nouvel Outlook et l’app Courrier n’offrent aucun accès aux autres apps.
/// Analyse en lecture seule ; aucun e-mail n’est jamais envoyé.
public static class Outlook
{
    public sealed class Failure(string title, string message) : Exception(message)
    {
        public string Title { get; } = title;
    }

    const int InboxFolder = 6, DeletedItemsFolder = 3;
    const string HeadersProperty = "http://schemas.microsoft.com/mapi/proptag/0x007D001F";
    static readonly string[] Columns = ["EntryID", "SenderName", "SenderEmailAddress", "Subject", "ReceivedTime", "Size", "UnRead"];

    static dynamic Session()
    {
        var type = Type.GetTypeFromProgID("Outlook.Application") ?? throw new Failure(L.T("Outlook classique introuvable"),
            L.T("Épure passe par Outlook classique, celui d’Office ou de Microsoft 365. Le nouvel Outlook, l’app Courrier et les webmails ne laissent aucune autre app lire la boîte : ils ne sont pas pris en charge."));
        dynamic app = Activator.CreateInstance(type)!;
        dynamic session = app.GetNamespace("MAPI");
        session.Logon("", "", false, false); // profil par défaut ; ne fait rien si Outlook est déjà ouvert
        return session;
    }

    /// Métadonnées de la boîte de réception de chaque compte, lues par table (rapide, ne marque rien comme lu),
    /// puis l’en-tête List-Unsubscribe d’un message témoin par expéditeur fréquent.
    public static MailScan Read(Action<string> status)
    {
        if (!OperatingSystem.IsWindows()) return Preview.Mail();
        try
        {
            var session = Session();
            var messages = new List<MailMessage>();
            var inboxes = 0;
            dynamic stores = session.Stores;
            for (var i = 1; i <= (int)stores.Count; i++)
            {
                dynamic store = stores.Item(i);
                dynamic inbox;
                try { inbox = store.GetDefaultFolder(InboxFolder); }
                catch (COMException) { continue; } // dossiers publics, fichier .pst d’archives : pas de boîte de réception
                inboxes++;
                string storeId = store.StoreID;
                dynamic table = inbox.GetTable();
                table.Columns.RemoveAll();
                foreach (var column in Columns) table.Columns.Add(column);
                while (!(bool)table.EndOfTable)
                {
                    var v = (object?[])table.GetNextRow().GetValues();
                    var sender = $"{v[1]} <{v[2]}>";
                    messages.Add(new MailMessage((string)v[0]!, storeId, sender, v[3] as string ?? "", v[4] is DateTime date ? date : DateTime.Now,
                        Convert.ToInt64(v[5] ?? 0), v[6] is not true));
                }
            }
            if (inboxes == 0) throw new Failure(L.T("Aucun compte dans Outlook"), L.T("Ajoute ton compte dans Outlook classique (Fichier → Ajouter un compte), puis réessaie."));

            var candidates = MailRules.NewsletterCandidates(messages);
            status(L.F("Repérage des newsletters ({0} expéditeurs fréquents)…", candidates.Count));
            var newsletters = new HashSet<string>();
            var links = new Dictionary<string, Uri>();
            foreach (var (address, sample) in candidates)
            {
                try
                {
                    dynamic item = session.GetItemFromID(sample.Id, sample.Store);
                    string headers = item.PropertyAccessor.GetProperty(HeadersProperty);
                    if (MailRules.Header(headers, "List-Unsubscribe") is not { } value) continue;
                    newsletters.Add(address);
                    if (MailRules.UnsubscribeUrl(value) is { } url) links[address] = url;
                }
                catch (Exception e) when (e is COMException or RuntimeBinderException or InvalidCastException) { } // message déplacé depuis, ou sans en-têtes (Exchange interne)
            }
            return new MailScan(messages, newsletters, links);
        }
        catch (Exception e) when (e is COMException or RuntimeBinderException or InvalidCastException)
        {
            throw new Failure(L.T("L’analyse n’a pas abouti"), e.Message);
        }
    }

    /// Déplace les messages vers les Éléments supprimés (ou le dossier d’archives) de leur compte.
    /// L’identifiant Outlook désigne le message lui-même : un message déplacé ou supprimé depuis l’analyse est introuvable, rien ne bouge.
    public static (HashSet<string> Moved, List<string> Errors) Move(IReadOnlyList<MailMessage> messages, bool archive, Action<int> progress)
    {
        var moved = new HashSet<string>();
        var errors = new List<string>();
        var session = Session();
        var targets = new Dictionary<string, dynamic?>();
        for (var i = 0; i < messages.Count; i++)
        {
            var message = messages[i];
            try
            {
                if (!targets.TryGetValue(message.Store, out var folder))
                {
                    dynamic store = session.GetStoreFromID(message.Store);
                    targets[message.Store] = folder = archive ? ArchiveFolder(store) : store.GetDefaultFolder(DeletedItemsFolder);
                }
                if (folder is null) errors.Add(L.T("pas de dossier « Archives » sur ce compte"));
                else
                {
                    session.GetItemFromID(message.Id, message.Store).Move(folder);
                    moved.Add(message.Id);
                }
            }
            catch (Exception e) when (e is COMException or RuntimeBinderException) { errors.Add(e.Message); }
            progress(i + 1);
        }
        return (moved, errors);
    }

    // ponytail: dossier « Archive » ou « Archives » à la racine du compte ; un dossier traduit autrement n’est pas trouvé (et signalé).
    static dynamic? ArchiveFolder(dynamic store)
    {
        dynamic folders = store.GetRootFolder().Folders;
        for (var i = 1; i <= (int)folders.Count; i++)
        {
            dynamic folder = folders.Item(i);
            if ((string)folder.Name is "Archive" or "Archives") return folder;
        }
        return null;
    }
}
