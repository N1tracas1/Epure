using Avalonia.Input.Platform;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.ApplicationLifetimes;
using Avalonia.Markup.Xaml;
using Avalonia.Platform;
using Avalonia.Threading;
using Epure.Core;
using Epure.ViewModels;
using Epure.Views;

namespace Epure;

public partial class App : Application
{
    public static Settings Settings { get; set; } = new();
    /// Lancé à l’ouverture de session : seulement l’icône près de l’horloge, pas de fenêtre.
    public static bool StartHidden { get; set; }
    /// Relancé en administrateur depuis une rubrique : on y revient.
    public static Core.Page? StartPage { get; set; }

    public override void Initialize() => AvaloniaXamlLoader.Load(this);

    public override void OnFrameworkInitializationCompleted()
    {
        if (ApplicationLifetime is IClassicDesktopStyleApplicationLifetime desktop)
        {
            var main = new MainViewModel(Settings);
            var window = new MainWindow { DataContext = main };
            main.Clipboard = text => window.Clipboard?.SetTextAsync(text) ?? Task.CompletedTask;
            if (StartPage is { } page) main.Go(page);
            desktop.ShutdownMode = ShutdownMode.OnExplicitShutdown;
            if (!StartHidden) desktop.MainWindow = window;

            void ShowWindow()
            {
                window.Show();
                if (window.WindowState == WindowState.Minimized) window.WindowState = WindowState.Normal;
                window.Activate();
            }
            var quitting = false;
            void Quit() { quitting = true; desktop.Shutdown(); }
            main.Quit = Quit;

            // Fermer la fenêtre garde Épure près de l’horloge si l’utilisateur l’a demandé ; sinon, Épure s’arrête.
            void OnClosing(object? sender, WindowClosingEventArgs e)
            {
                if (quitting || !Settings.RunInBackground) return;
                e.Cancel = true;
                window.Hide();
                if (Settings.TrayHintShown) return;
                Settings.TrayHintShown = true;
                Settings.Save();
                main.Automation.ShowToast?.Invoke(new Toast(L.T("Épure reste actif près de l’horloge"),
                    L.T("Il te prévient si le disque se remplit et prépare tes nettoyages programmés. Clic droit sur son icône pour le quitter."), L.T("Ouvrir Épure"), ShowWindow));
            }
            window.Closing += OnClosing;
            window.Closed += (_, _) => { if (!quitting) Quit(); };

            var open = new NativeMenuItem(L.T("Ouvrir Épure"));
            open.Click += (_, _) => ShowWindow();
            var quit = new NativeMenuItem(L.T("Quitter"));
            quit.Click += (_, _) => Quit();
            var tray = new TrayIcon
            {
                Icon = new WindowIcon(AssetLoader.Open(new Uri("avares://Epure/Assets/epure.ico"))),
                ToolTipText = "Épure",
                Menu = new NativeMenu { Items = { open, quit } },
                IsVisible = Settings.RunInBackground,
            };
            tray.Clicked += (_, _) => ShowWindow();
            TrayIcon.SetIcons(this, [tray]);

            main.Automation.ShowToast = toast => new ToastWindow(toast).Show();
            main.Automation.IsWindowActive = () => window.IsVisible && window.IsActive;
            main.Automation.BackgroundChanged += () => tray.IsVisible = Settings.RunInBackground;
            Background.ShowRequested += () => Dispatcher.UIThread.Post(ShowWindow);
            // L’exe a pu changer de place depuis la création de la tâche (mise à jour, dossier déplacé).
            if (Settings.RunInBackground) Background.SetLogonTask(true);
        }
        base.OnFrameworkInitializationCompleted();
    }
}
