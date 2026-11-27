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
        HomeViewModel => new HomeView(),
        DiskMapViewModel => new DiskMapView(),
        PerformanceViewModel => new PerformanceView(),
        SecurityViewModel => new SecurityView(),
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
