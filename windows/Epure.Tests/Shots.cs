using Avalonia;
using Avalonia.Headless;
using Avalonia.Threading;
using Epure.Core;
using Epure.ViewModels;
using Page = Epure.Core.Page;

namespace Epure.Tests;

/// Photographie chaque page sur les données d’exemple, sans fenêtre à l’écran :
/// dotnet run shots <dossier> [en] (dans Epure.Tests)
static class Shots
{
    public static void Run(string folder, string language)
    {
        Directory.CreateDirectory(folder);
        L.Init(language);
        Preview.Seed(WinEnv.Current);
        AppBuilder.Configure<App>().UseSkia().UseHeadless(new AvaloniaHeadlessPlatformOptions { UseHeadlessDrawing = false }).SetupWithoutStarting();
        // Pour que la suite des tâches asynchrones revienne sur ce fil, comme dans l’app.
        SynchronizationContext.SetSynchronizationContext(new AvaloniaSynchronizationContext());

        // Page Automatique : deux nettoyages programmés (sans enregistrer les réglages de ce Mac).
        App.Settings.Schedules = [
            new CleanupSchedule { Page = Page.Home, Frequency = Frequency.Weekly, LastRun = DateTime.Now.AddDays(-2) },
            new CleanupSchedule { Page = Page.Junk, Frequency = Frequency.Monthly, LastRun = DateTime.Now.AddDays(-10) },
        ];
        var main = new MainViewModel(App.Settings);
        var window = new MainWindow { DataContext = main, Width = 1180, Height = 808 };
        window.Show();

        void Save(string name)
        {
            Pump(() => true, 300);
            using (var frame = window.CaptureRenderedFrame()) frame?.Save(Path.Combine(folder, name + ".png"), new Avalonia.Media.Imaging.PngBitmapEncoderOptions());
            Console.WriteLine($"  {name}.png");
        }

        // Questionnaire du premier lancement, ses trois questions, puis fermé sans enregistrer les réglages de ce Mac.
        App.Settings.AutomationSetupDone = false;
        main.Setup.RaiseAll();
        for (var question = 1; question <= 3; question++, main.Setup.Next()) Save($"00-questionnaire-{question}");
        App.Settings.AutomationSetupDone = true;
        main.Setup.RaiseAll();

        Save("01-accueil");
        _ = main.Home.Scan();
        Pump(() => !main.IsBusy);
        Save("02-accueil-analyse");

        var index = 3;
        foreach (var page in Enum.GetValues<Page>().Where(p => p != Page.Home))
        {
            main.Go(page);
            if (page == Page.DiskMap) _ = main.DiskMap.Scan();
            if (page == Page.Optimization) _ = main.Optimization.Analyze();
            if (page == Page.Photos) _ = main.Photos.Analyze();
            if (page == Page.Mail) _ = main.Mail.Analyze();
            Pump(page switch
            {
                Page.DiskMap => () => !main.DiskMap.IsScanning,
                Page.Performance => () => !main.Performance.Loading,
                Page.Security => () => !main.Security.LoadingProtections && !main.Security.IsAuditing,
                Page.Optimization => () => main.Optimization.HasAnalysis,
                Page.Photos => () => main.Photos.IsReady,
                Page.Mail => () => main.Mail.IsReady,
                _ => () => !main.IsBusy,
            });
            Save($"{index++:00}-{page}");
        }

        foreach (var page in new[] { Page.Junk, Page.System })
        {
            main.Go(page);
            main.RequestTrash(page);
            Save($"{index++:00}-confirmation-{page}");
            main.CancelPending();
        }

        // Démarrage : confirmation avant de passer un service en manuel.
        main.Go(Page.Startup);
        main.Modules[Page.Startup].Items.First(i => i.Item.Service is { StartsWithWindows: true }).StartupEnabled = false;
        Save($"{index++:00}-confirmation-service");
        main.CancelPending();

        // Performances : confirmation de l’arrêt forcé.
        main.Go(Page.Performance);
        main.Performance.Rows.First(r => r.CanQuit).Force();
        Save($"{index++:00}-confirmation-forcer");
        main.CancelPending();

        // Message près de l’horloge après une préparation automatique.
        var toast = new Views.ToastWindow(new Toast(L.F("Nettoyage prêt : {0}", Page.Junk.Title()),
            main.Modules[Page.Junk].Summary + ". " + L.T("Rien n’a été supprimé : vérifie, puis confirme."), L.T("Voir"), () => { }));
        toast.Show();
        Pump(() => true, 300);
        using (var frame = toast.CaptureRenderedFrame()) frame?.Save(Path.Combine(folder, $"{index++:00}-notification.png"), new Avalonia.Media.Imaging.PngBitmapEncoderOptions());
        Console.WriteLine("  notification");
    }

    /// Fait tourner la boucle de l’interface jusqu’à ce que la condition soit vraie (ou le délai écoulé).
    static void Pump(Func<bool> done, int minimumMs = 0, int timeoutMs = 20000)
    {
        var start = Environment.TickCount64;
        while (Environment.TickCount64 - start < timeoutMs)
        {
            Dispatcher.UIThread.RunJobs();
            if (Environment.TickCount64 - start >= minimumMs && done()) break;
            Thread.Sleep(30);
        }
        AvaloniaHeadlessPlatform.ForceRenderTimerTick();
        Dispatcher.UIThread.RunJobs();
    }
}
