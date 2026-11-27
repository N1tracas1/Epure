using Avalonia;
using Epure.Core;

namespace Epure;

static class Program
{
    [STAThread]
    public static void Main(string[] args)
    {
        var settings = Settings.Load();
        L.Init(settings.Language);
        // Sur Mac (développement), l’aperçu s’appuie sur un faux arbre Windows rempli d’exemples.
        if (WinEnv.Current.IsFake && Environment.GetEnvironmentVariable("EPURE_FAKE_ROOT") is null) Preview.Seed(WinEnv.Current);
        App.Settings = settings;
        BuildAvaloniaApp().StartWithClassicDesktopLifetime(args);
    }

    public static AppBuilder BuildAvaloniaApp() => AppBuilder.Configure<App>().UsePlatformDetect();
}
