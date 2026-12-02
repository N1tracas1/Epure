using Avalonia;
using System.ComponentModel;
using System.Diagnostics;
using Epure.Core;
using Velopack;

namespace Epure;

static class Program
{
    [STAThread]
    public static void Main(string[] args)
    {
        // En premier : à l’installation, à la mise à jour et à la désinstallation, Velopack lance Épure un instant puis l’arrête ici.
        VelopackApp.Build().Run();
        if (!Elevate(args)) return;
        var hidden = args.Contains(Background.Argument);
        // Déjà ouvert (en arrière-plan) : on lui demande sa fenêtre, sauf au démarrage de session.
        if (!Background.ClaimSingleInstance(showExisting: !hidden)) return;
        App.StartHidden = hidden;
        var settings = Settings.Load();
        if (hidden && !settings.RunInBackground) return; // tâche planifiée restée alors que l’option est coupée
        L.Init(settings.Language);
        // Sur Mac (développement), l’aperçu s’appuie sur un faux arbre Windows rempli d’exemples.
        if (WinEnv.Current.IsFake && Environment.GetEnvironmentVariable("EPURE_FAKE_ROOT") is null) Preview.Seed(WinEnv.Current);
        App.Settings = settings;
        BuildAvaloniaApp().StartWithClassicDesktopLifetime(args);
    }

    /// Épure a besoin des droits d’administrateur (programmes au démarrage de tous les utilisateurs, désinstalleurs) ;
    /// son manifeste ne les exige pas, sinon l’installateur ne pourrait pas le lancer : il se relance lui-même avec.
    /// Vrai si ce processus doit continuer (déjà administrateur, ou pas sous Windows).
    static bool Elevate(string[] args)
    {
        if (!OperatingSystem.IsWindows() || Environment.IsPrivilegedProcess || Environment.ProcessPath is not { } exe) return true;
        var start = new ProcessStartInfo(exe) { UseShellExecute = true, Verb = "runas" };
        foreach (var arg in args) start.ArgumentList.Add(arg);
        try { Process.Start(start); }
        catch (Win32Exception) { } // l’utilisateur a refusé la fenêtre « Autoriser » : on s’arrête
        return false;
    }

    public static AppBuilder BuildAvaloniaApp() => AppBuilder.Configure<App>().UsePlatformDetect();
}
