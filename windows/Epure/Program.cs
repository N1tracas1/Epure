using Avalonia;
using Epure.Core;

namespace Epure;

static class Program
{
    [STAThread]
    public static void Main(string[] args)
    {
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

    public static AppBuilder BuildAvaloniaApp() => AppBuilder.Configure<App>().UsePlatformDetect();
}
