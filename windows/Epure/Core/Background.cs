using System.Runtime.InteropServices;
using System.Diagnostics;
using System.Security;

namespace Epure.Core;

public enum Frequency { Daily, Weekly, Monthly }

/// Nettoyage programmé : à chaque échéance, Épure analyse la rubrique et prévient. Il ne supprime jamais rien seul.
public sealed class CleanupSchedule
{
    public Page Page { get; set; }
    public Frequency Frequency { get; set; }
    public DateTime LastRun { get; set; }

    public DateTime NextRun => Frequency switch
    {
        Frequency.Daily => LastRun.AddDays(1),
        Frequency.Weekly => LastRun.AddDays(7),
        _ => LastRun.AddMonths(1),
    };
}

/// Épure en arrière-plan : lancé à l’ouverture de session par sa propre tâche planifiée, sans droits d’administrateur,
/// un seul exemplaire à la fois.
public static class Background
{
    /// Tâche d’Épure dans le Planificateur : gérée par l’interrupteur de la page Automatique, jamais listée dans Démarrage.
    public const string TaskPath = @"\Epure";
    public const string Argument = "--background";
    const long Gigabyte = 1_073_741_824;

    public static bool DiskLow(DiskSpace disk, int gigabytes) => disk.Total > 0 && disk.Free < gigabytes * Gigabyte;

    /// Une fois par jour au plus (alerte disque, recherche de mise à jour) : toutes les minutes, ce serait insupportable.
    public static bool DailyDue(DateTime? last, DateTime now) => last is not { } l || now - l >= TimeSpan.FromHours(24);

    /// À l’ouverture de session de cet utilisateur, avec ses droits les plus élevés (sans fenêtre de confirmation),
    /// en priorité basse, sur batterie aussi, sans limite de durée.
    public static string TaskXml(string exe, string user) => $"""
        <?xml version="1.0" encoding="UTF-16"?>
        <Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
          <RegistrationInfo><Description>{SecurityElement.Escape(L.T("Garde Épure actif près de l’horloge : alerte disque presque plein et nettoyages programmés."))}</Description></RegistrationInfo>
          <Triggers><LogonTrigger><Enabled>true</Enabled><UserId>{SecurityElement.Escape(user)}</UserId><Delay>PT30S</Delay></LogonTrigger></Triggers>
          <Principals><Principal id="Author"><UserId>{SecurityElement.Escape(user)}</UserId><LogonType>InteractiveToken</LogonType><RunLevel>LeastPrivilege</RunLevel></Principal></Principals>
          <Settings>
            <MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy>
            <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
            <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
            <ExecutionTimeLimit>PT0S</ExecutionTimeLimit>
            <Priority>7</Priority>
          </Settings>
          <Actions Context="Author"><Exec><Command>{SecurityElement.Escape(exe)}</Command><Arguments>{Argument}</Arguments></Exec></Actions>
        </Task>
        """;

    /// Crée (ou remet à jour, si l’exe a changé de place) ou supprime la tâche d’Épure. Vrai si le Planificateur a accepté.
    public static bool SetLogonTask(bool enabled)
    {
        if (!OperatingSystem.IsWindows() || !WinEnv.Current.CanModify || Environment.ProcessPath is not { } exe) return false;
        try
        {
            dynamic root = StartupTasks.Connect().GetFolder(@"\");
            const int CreateOrUpdate = 6, InteractiveToken = 3;
            if (enabled) root.RegisterTask(TaskPath[1..], TaskXml(exe, $@"{Environment.UserDomainName}\{Environment.UserName}"), CreateOrUpdate, null, null, InteractiveToken, null);
            else
            {
                try { root.DeleteTask(TaskPath[1..], 0); }
                catch (COMException e) when ((uint)e.HResult == 0x80070002) { } // déjà absente
            }
            return true;
        }
        catch (Exception e) when (e is COMException or UnauthorizedAccessException) { return false; }
    }

    // MARK: Un seul Épure

    static Mutex? owner;
    /// Un autre lancement d’Épure demande la fenêtre (appelé hors du fil de l’interface).
    public static event Action? ShowRequested;

    /// Vrai pour le premier Épure. Les suivants réveillent le premier (sauf au démarrage de session) et s’arrêtent.
    public static bool ClaimSingleInstance(bool showExisting)
    {
        if (!OperatingSystem.IsWindows()) return true;
        owner = new Mutex(true, @"Local\Epure.Instance", out var first);
        var wake = new EventWaitHandle(false, EventResetMode.AutoReset, @"Local\Epure.Show");
        if (!first)
        {
            if (showExisting) wake.Set();
            return false;
        }
        new Thread(() => { while (wake.WaitOne()) ShowRequested?.Invoke(); }) { IsBackground = true, Name = "Épure : autre lancement" }.Start();
        return true;
    }

    // MARK: Droits d’administrateur à la demande

    /// Épure tourne sans droits d’administrateur : son dossier (%LocalAppData%) est modifiable par tout programme de la session,
    /// le lancer d’office en administrateur donnerait ces droits à qui le modifie. Toujours vrai hors de Windows.
    public static bool IsAdmin => !OperatingSystem.IsWindows() || Environment.IsPrivilegedProcess;

    public const string PageArgument = "--page=";

    /// Relance Épure en administrateur (Windows demande l’accord), ouvert sur `page`. Vrai si c’est parti : l’appelant quitte alors.
    public static bool RelaunchAsAdmin(Page page)
    {
        if (!OperatingSystem.IsWindows() || Environment.ProcessPath is not { } exe) return false;
        // Le nouveau lancement doit trouver la place libre, sinon il se contenterait de réveiller celui-ci.
        owner?.ReleaseMutex();
        owner?.Dispose();
        owner = null;
        var start = new ProcessStartInfo(exe) { UseShellExecute = true, Verb = "runas" };
        start.ArgumentList.Add(PageArgument + page);
        try { return Process.Start(start) is not null; }
        catch (System.ComponentModel.Win32Exception) { ClaimSingleInstance(showExisting: false); return false; } // accord refusé
    }
}
