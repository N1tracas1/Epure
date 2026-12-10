using Avalonia.Controls;
using Avalonia.Controls.Templates;
using Avalonia.Platform.Storage;
using Epure.Core;
using Epure.ViewModels;

namespace Epure.Views;

/// Une vue neuve à chaque rubrique : réutiliser celle de la précédente garderait sa mise en page et son défilement.
public sealed class PageViews : IDataTemplate
{
    public Control? Build(object? data) => data switch
    {
        OptimizationViewModel => new OptimizationView(),
        HomeViewModel => new HomeView(),
        DiskMapViewModel => new DiskMapView(),
        PerformanceViewModel => new PerformanceView(),
        SecurityViewModel => new SecurityView(),
        AutomationViewModel => new AutomationView(),
        PhotosViewModel => new PhotosView(),
        MailViewModel => new MailView(),
        ModuleViewModel => new ModuleView(),
        _ => null,
    };

    public bool Match(object? data) => true;
}

public partial class HomeView : UserControl
{
    public HomeView() => InitializeComponent();
}

public partial class ModuleView : UserControl
{
    public ModuleView() => InitializeComponent();
}

public partial class ScanProgressView : UserControl
{
    public ScanProgressView() => InitializeComponent();
}

public partial class AutomationView : UserControl
{
    public AutomationView() => InitializeComponent();
}

public partial class PhotosView : UserControl
{
    public PhotosView() => InitializeComponent();
}

public partial class MailView : UserControl
{
    public MailView() => InitializeComponent();
}

public partial class OptimizationView : UserControl
{
    public OptimizationView() => InitializeComponent();
}

public partial class PerformanceView : UserControl
{
    public PerformanceView() => InitializeComponent();
}

public partial class DiskMapView : UserControl
{
    public DiskMapView()
    {
        InitializeComponent();
        Map.Opened += node => (DataContext as DiskMapViewModel)?.Open(node);
    }
}

public partial class SecurityView : UserControl
{
    public SecurityView()
    {
        InitializeComponent();
        ChooseFolder.Click += async (_, _) =>
        {
            if (TopLevel.GetTopLevel(this)?.StorageProvider is not { } storage || DataContext is not SecurityViewModel model) return;
            var folders = await storage.OpenFolderPickerAsync(new FolderPickerOpenOptions { Title = L.T("Dossier à analyser"), AllowMultiple = false });
            if (folders.Count > 0 && folders[0].TryGetLocalPath() is { } path) await model.ScanFolder(path);
        };
    }
}

/// Message près de l’horloge quand Épure n’est pas au premier plan : sans bordure, au-dessus des autres fenêtres,
/// absent de la barre des tâches, refermé seul au bout de 20 secondes.
public sealed class ToastWindow : Window
{
    public ToastWindow(Toast toast)
    {
        Width = 360;
        SizeToContent = SizeToContent.Height;
        WindowDecorations = WindowDecorations.BorderOnly;
        Topmost = true;
        ShowInTaskbar = false;
        ShowActivated = false;
        CanResize = false;
        Title = toast.Title;

        Button Choice(string text, bool accent, Action? then)
        {
            var button = new Button { Content = text };
            if (accent) button.Classes.Add("accent");
            button.Click += (_, _) => { Close(); then?.Invoke(); };
            return button;
        }
        Content = new Border
        {
            Padding = new Avalonia.Thickness(16, 14),
            Child = new StackPanel
            {
                Spacing = 10,
                Children =
                {
                    new StackPanel
                    {
                        Orientation = Avalonia.Layout.Orientation.Horizontal, Spacing = 8,
                        Children =
                        {
                            new Image { Source = new Avalonia.Media.Imaging.Bitmap(Avalonia.Platform.AssetLoader.Open(new Uri("avares://Epure/Assets/epure.png"))), Width = 20, Height = 20 },
                            new TextBlock { Text = toast.Title, Classes = { "headline" }, TextWrapping = Avalonia.Media.TextWrapping.Wrap, VerticalAlignment = Avalonia.Layout.VerticalAlignment.Center },
                        },
                    },
                    new TextBlock { Text = toast.Text, TextWrapping = Avalonia.Media.TextWrapping.Wrap },
                    new StackPanel
                    {
                        Orientation = Avalonia.Layout.Orientation.Horizontal, Spacing = 8, HorizontalAlignment = Avalonia.Layout.HorizontalAlignment.Right,
                        Children = { Choice(L.T("Plus tard"), false, null), Choice(toast.ActionText, true, toast.Action) },
                    },
                },
            },
        };
        Opened += (_, _) =>
        {
            if (Screens.Primary?.WorkingArea is { } area)
                Position = new Avalonia.PixelPoint(area.Right - (int)(Bounds.Width * DesktopScaling) - 12, area.Bottom - (int)(Bounds.Height * DesktopScaling) - 12);
            Avalonia.Threading.DispatcherTimer.RunOnce(Close, TimeSpan.FromSeconds(20));
        };
    }
}
