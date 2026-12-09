using Avalonia;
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
        var hidden = args.Contains(Background.Argument);
        // Déjà ouvert (en arrière-plan) : on lui demande sa fenêtre, sauf au démarrage de session.
        if (!Background.ClaimSingleInstance(showExisting: !hidden)) return;
        App.StartHidden = hidden;
        var settings = Settings.Load();
        if (hidden && !settings.RunInBackground) return; // tâche planifiée restée alors que l’option est coupée
        L.Init(settings.Language);
        // Remet la tâche d’ouverture de session sans droits d’administrateur (les versions d’avant 1.1.3 la créaient avec).
        if (settings.RunInBackground) Background.SetLogonTask(true);
        App.StartPage = args.FirstOrDefault(a => a.StartsWith(Background.PageArgument, StringComparison.Ordinal)) is { } arg
            && Enum.TryParse<Page>(arg[Background.PageArgument.Length..], out var page) ? page : null;
        // Sur Mac (développement), l’aperçu s’appuie sur un faux arbre Windows rempli d’exemples.
        if (WinEnv.Current.IsFake && Environment.GetEnvironmentVariable("EPURE_FAKE_ROOT") is null) Preview.Seed(WinEnv.Current);
        App.Settings = settings;
        BuildAvaloniaApp().StartWithClassicDesktopLifetime(args);
    }

    public static AppBuilder BuildAvaloniaApp() => AppBuilder.Configure<App>().UsePlatformDetect();
}
