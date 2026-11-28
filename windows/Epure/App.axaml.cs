using Avalonia.Input.Platform;
using Avalonia;
using Avalonia.Controls.ApplicationLifetimes;
using Avalonia.Markup.Xaml;
using Epure.Core;
using Epure.ViewModels;

namespace Epure;

public partial class App : Application
{
    public static Settings Settings { get; set; } = new();

    public override void Initialize() => AvaloniaXamlLoader.Load(this);

    public override void OnFrameworkInitializationCompleted()
    {
        if (ApplicationLifetime is IClassicDesktopStyleApplicationLifetime desktop)
        {
            var main = new MainViewModel(Settings);
            var window = new MainWindow { DataContext = main };
            main.Clipboard = text => window.Clipboard?.SetTextAsync(text) ?? Task.CompletedTask;
            desktop.MainWindow = window;
        }
        base.OnFrameworkInitializationCompleted();
    }
}
