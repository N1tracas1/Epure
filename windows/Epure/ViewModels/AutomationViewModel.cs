using Avalonia.Threading;
using Epure.Core;

namespace Epure.ViewModels;

/// Message affiché près de l’horloge quand la fenêtre n’est pas au premier plan ; `Action` : ce que fait « Voir ».
public sealed record Toast(string Title, string Text, string ActionText, Action Action);

public sealed class ScheduleRow(CleanupSchedule schedule, AutomationViewModel owner)
{
    public CleanupSchedule Schedule { get; } = schedule;
    public string Title => AutomationViewModel.TitleOf(Schedule.Page);
    public string Detail => L.F("{0} · prochaine préparation le {1}", AutomationViewModel.TitleOf(Schedule.Frequency), Format.Date(Schedule.NextRun));
    public void Remove() => owner.Remove(Schedule);
}

/// Page Automatique et ce qui tourne en arrière-plan : alerte disque presque plein, nettoyages programmés.
/// Épure prépare (analyse) puis prévient ; la suppression reste toujours un clic de l’utilisateur.
public sealed class AutomationViewModel : Observable
{
    readonly MainViewModel main;
    Settings Settings => main.Settings;

    /// Fournis par l’app : afficher un message près de l’horloge, savoir si l’utilisateur a la fenêtre sous les yeux,
    /// montrer ou cacher l’icône près de l’horloge.
    public Action<Toast>? ShowToast { get; set; }
    public Func<bool> IsWindowActive { get; set; } = () => false;
    public event Action? BackgroundChanged;

    public AutomationViewModel(MainViewModel main)
    {
        this.main = main;
        var timer = new DispatcherTimer { Interval = TimeSpan.FromMinutes(1) };
        timer.Tick += (_, _) => _ = Tick(DateTime.Now);
        timer.Start();
    }

    // MARK: Arrière-plan

    public bool RunInBackground
    {
        get => Settings.RunInBackground;
        set
        {
            if (value == Settings.RunInBackground) return;
            if (main.Env.CanModify && OperatingSystem.IsWindows() && !Background.SetLogonTask(value))
            {
                main.Notice = new Notice(L.T("Le Planificateur de tâches de Windows a refusé le changement."), true);
                Raise(nameof(RunInBackground));
                return;
            }
            Settings.RunInBackground = value;
            Settings.Save();
            Raise(nameof(RunInBackground));
            BackgroundChanged?.Invoke();
            if (!main.Env.CanModify) main.Notice = main.PreviewNotice;
        }
    }

    // MARK: Disque presque plein

    public bool DiskAlert
    {
        get => Settings.DiskAlert;
        set { if (value == Settings.DiskAlert) return; Settings.DiskAlert = value; Settings.Save(); Raise(nameof(DiskAlert)); }
    }

    public List<string> DiskAlertOptions { get; } = [.. Settings.DiskAlertPresets.Select(gb => L.F("Moins de {0} libres", Format.Bytes(gb * 1_073_741_824L)))];

    public int DiskAlertIndex
    {
        get => Math.Max(0, Array.IndexOf(Settings.DiskAlertPresets, Settings.DiskAlertGigabytes));
        set
        {
            if (value < 0 || value >= Settings.DiskAlertPresets.Length || value == DiskAlertIndex) return;
            Settings.DiskAlertGigabytes = Settings.DiskAlertPresets[value];
            Settings.LastDiskAlert = null; // nouveau seuil : on peut prévenir tout de suite
            Settings.Save();
            Raise(nameof(DiskAlertIndex));
        }
    }

    // MARK: Nettoyages programmés

    /// Rubriques qu’on peut préparer sans rien demander : l’analyse complète et ce qui se nettoie régulièrement.
    static readonly Page[] Schedulable = [Page.Home, Page.Junk, Page.System, Page.Downloads, Page.Developer, Page.LargeFiles, Page.Duplicates, Page.Trash];

    public static string TitleOf(Page page) => page == Page.Home ? L.T("Analyse complète") : page.Title();

    public static string TitleOf(Frequency frequency) => frequency switch
    {
        Frequency.Daily => L.T("Chaque jour"),
        Frequency.Weekly => L.T("Chaque semaine"),
        _ => L.T("Chaque mois"),
    };

    public List<ScheduleRow> Schedules => [.. Settings.Schedules.Select(s => new ScheduleRow(s, this))];
    public bool HasSchedules => Settings.Schedules.Count > 0;

    public List<string> PageOptions { get; } = [.. Schedulable.Select(TitleOf)];
    public List<string> FrequencyOptions { get; } = [.. Enum.GetValues<Frequency>().Select(TitleOf)];
    public int NewPageIndex { get; set; } = 1;
    public int NewFrequencyIndex { get; set; } = 1;

    /// Une rubrique, un rythme : l’ajouter à nouveau change son rythme. La première préparation a lieu à la prochaine échéance.
    public void Add()
    {
        if (NewPageIndex < 0 || NewPageIndex >= Schedulable.Length || NewFrequencyIndex < 0) return;
        var page = Schedulable[NewPageIndex];
        var frequency = (Frequency)NewFrequencyIndex;
        Settings.Schedules.RemoveAll(s => s.Page == page);
        Settings.Schedules.Add(new CleanupSchedule { Page = page, Frequency = frequency, LastRun = DateTime.Now });
        Settings.Save();
        RaiseAll();
    }

    public void Remove(CleanupSchedule schedule)
    {
        if (!Settings.Schedules.Remove(schedule)) return;
        Settings.Save();
        RaiseAll();
    }

    // MARK: Mises à jour

    public string VersionText => L.F("Version {0}", Updates.CurrentVersion);
    public bool UpdatesSupported => Updates.Supported;
    string updateStatus = "";
    public string UpdateStatus { get => updateStatus; private set => Set(ref updateStatus, value); }
    bool checkingUpdates;
    public bool CanCheckUpdates => !checkingUpdates && !UpdateReady;
    public bool UpdateReady { get; private set; }

    public Task CheckUpdates() => CheckUpdates(manual: true);

    /// La nouvelle version est téléchargée tout de suite, installée au prochain lancement ou par « Redémarrer ».
    async Task CheckUpdates(bool manual)
    {
        if (checkingUpdates) return;
        checkingUpdates = true;
        if (manual) UpdateStatus = L.T("Recherche en cours…");
        RaiseAll();
        try
        {
            Settings.LastUpdateCheck = DateTime.Now;
            Settings.Save();
            if (await Updates.Download() is { } version)
            {
                UpdateReady = true;
                UpdateStatus = L.F("Épure {0} est prêt : il s’installera au prochain lancement.", version);
                if (!manual) Notify(new Toast(L.F("Mise à jour prête : Épure {0}", version), L.T("Elle s’installera au prochain lancement d’Épure."), L.T("Redémarrer maintenant"), RestartToUpdate));
            }
            else if (manual) UpdateStatus = L.T("Épure est à jour.");
        }
        catch (Exception) when (manual) { UpdateStatus = L.T("Impossible de joindre GitHub. Vérifie ta connexion à Internet."); }
        catch (Exception) { } // recherche automatique : on réessaiera demain, sans déranger
        finally
        {
            checkingUpdates = false;
            RaiseAll();
        }
    }

    public void RestartToUpdate() => Updates.Restart();

    // MARK: Échéances

    bool ticking;

    /// Toutes les minutes, que la fenêtre soit ouverte ou cachée près de l’horloge.
    public async Task Tick(DateTime now)
    {
        if (ticking) return;
        ticking = true;
        try
        {
            if (Settings.DiskAlert && Background.DailyDue(Settings.LastDiskAlert, now) && main.Env.DiskSpace() is { } disk && Background.DiskLow(disk, Settings.DiskAlertGigabytes))
            {
                Settings.LastDiskAlert = now;
                Settings.Save();
                Notify(new Toast(L.T("Disque presque plein"), L.F("Il ne reste que {0} de libre sur ton disque.", Format.Bytes(disk.Free)),
                    L.T("Faire de la place"), () => { main.Go(Page.Home); _ = main.Home.Scan(); }));
            }

            if (Updates.Supported && Background.DailyDue(Settings.LastUpdateCheck, now)) await CheckUpdates(manual: false);

            // Pas pendant que l’utilisateur travaille dans Épure : l’analyse remplacerait ce qu’il a sous les yeux.
            if (main.IsBusy || IsWindowActive() || Settings.Schedules.FirstOrDefault(s => s.NextRun <= now) is not { } due) return;
            due.LastRun = now;
            Settings.Save();
            Raise(nameof(Schedules));
            await main.Scan(due.Page);
            if (Prepared(due.Page) is { } toast) Notify(toast);
        }
        finally { ticking = false; }
    }

    /// Message une fois l’analyse faite ; rien si elle n’a rien trouvé.
    Toast? Prepared(Page page)
    {
        if (page == Page.Home)
            return new Toast(L.T("Analyse automatique terminée"), main.Home.SuggestionTitle + ". " + L.T("Rien n’a été supprimé."), L.T("Voir"), () => main.Go(Page.Home));
        var module = main.Modules[page];
        if (module.Count == 0) return null;
        return new Toast(L.F("Nettoyage prêt : {0}", page.Title()), module.Summary + ". " + L.T("Rien n’a été supprimé : vérifie, puis confirme."),
            L.T("Voir"), () => main.Go(page));
    }

    /// Fenêtre au premier plan : le bandeau habituel. Sinon, un message près de l’horloge.
    void Notify(Toast toast)
    {
        if (IsWindowActive() || ShowToast is null) main.Notice = new Notice($"{toast.Title} : {toast.Text}", false, toast.ActionText, toast.Action);
        else ShowToast(toast);
    }
}
