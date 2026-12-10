using System.Globalization;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Data.Converters;
using Avalonia.Input;
using Avalonia.Markup.Xaml;
using Avalonia.Media;
using Epure.Core;
using Epure.ViewModels;
using Page = Epure.Core.Page;

namespace Epure.Views;

/// Texte traduit dans le XAML : {l:T 'Analyser'}.
public sealed class TExtension(string text) : MarkupExtension
{
    public override object ProvideValue(IServiceProvider serviceProvider) => L.T(text);
}

/// Couleurs d’Épure, reprises par les pinceaux d’App.axaml.
public static class Palette
{
    public static readonly Color Accent = Color.Parse("#29A861");
    public static readonly Color Warning = Color.Parse("#E8890C");
    public static readonly Color Danger = Color.Parse("#D93A3A");
    public static readonly Color Gray = Color.Parse("#808080");
}

public static class Converters
{
    internal static Color SafetyColor(Safety safety) => safety switch
    {
        Safety.Safe => Palette.Accent,
        Safety.Permanent => Palette.Danger,
        _ => Palette.Warning,
    };

    /// Couleur du niveau de risque d’une rubrique, pleine ou en fond pâle.
    public static readonly IValueConverter SafetyBrush = new FuncValueConverter<Safety, IBrush>(s => new SolidColorBrush(SafetyColor(s)));
    public static readonly IValueConverter SafetySoftBrush = new FuncValueConverter<Safety, IBrush>(s => new SolidColorBrush(SafetyColor(s), 0.12));

    /// Vert si vrai, orange sinon.
    public static readonly IValueConverter GoodBrush = new FuncValueConverter<bool, IBrush>(ok => new SolidColorBrush(ok ? Palette.Accent : Palette.Warning));

    /// Rouge si vrai, orange sinon (alerte grave ou simple vigilance).
    public static readonly IValueConverter DangerBrush = new FuncValueConverter<bool, IBrush>(danger => new SolidColorBrush(danger ? Palette.Danger : Palette.Warning));

    /// Pression mémoire : 0 normale, 1 sous tension, 2 saturée.
    public static readonly IValueConverter PressureBrush = new FuncValueConverter<int, IBrush>(level => new SolidColorBrush(level switch { 0 => Palette.Accent, 1 => Palette.Warning, _ => Palette.Danger }));

    /// Vignette de photo cochée (à supprimer) : bord rouge et image pâlie.
    public static readonly IValueConverter SelectedBorder = new FuncValueConverter<bool, IBrush>(selected => selected ? new SolidColorBrush(Palette.Danger) : Brushes.Transparent);
    public static readonly IValueConverter UnreadBrush = new FuncValueConverter<bool, IBrush>(unread => unread ? new SolidColorBrush(Palette.Accent) : new SolidColorBrush(Palette.Gray));
    public static readonly IValueConverter SelectedOpacity = new FuncValueConverter<bool, double>(selected => selected ? 0.55 : 1);

    public static readonly IValueConverter Icon = new FuncValueConverter<Page, FluentIcons.Common.Symbol>(MainViewModel.IconOf);

    static Color LevelColor(HealthLevel level) => level switch
    {
        HealthLevel.Ok => Palette.Accent,
        HealthLevel.Warning => Palette.Warning,
        HealthLevel.Problem => Palette.Danger,
        _ => Palette.Gray,
    };

    /// Couleur d’un contrôle d’Optimisation, pleine ou en fond pâle, et son pictogramme.
    public static readonly IValueConverter LevelBrush = new FuncValueConverter<HealthLevel, IBrush>(l => new SolidColorBrush(LevelColor(l)));
    public static readonly IValueConverter LevelSoftBrush = new FuncValueConverter<HealthLevel, IBrush>(l => new SolidColorBrush(LevelColor(l), 0.10));
    public static readonly IValueConverter LevelIcon = new FuncValueConverter<HealthLevel, FluentIcons.Common.Symbol>(l => l switch
    {
        HealthLevel.Ok => FluentIcons.Common.Symbol.CheckmarkCircle,
        HealthLevel.Warning => FluentIcons.Common.Symbol.ErrorCircle,
        HealthLevel.Problem => FluentIcons.Common.Symbol.DismissCircle,
        _ => FluentIcons.Common.Symbol.QuestionCircle,
    });
}

/// Anneau d’occupation du disque.
public sealed class DiskRing : Control
{
    public static readonly StyledProperty<double> FractionProperty = AvaloniaProperty.Register<DiskRing, double>(nameof(Fraction));
    public static readonly StyledProperty<bool> AlertProperty = AvaloniaProperty.Register<DiskRing, bool>(nameof(Alert));

    static DiskRing() => AffectsRender<DiskRing>(FractionProperty, AlertProperty);

    public double Fraction { get => GetValue(FractionProperty); set => SetValue(FractionProperty, value); }
    public bool Alert { get => GetValue(AlertProperty); set => SetValue(AlertProperty, value); }

    public override void Render(DrawingContext context)
    {
        const double thickness = 14;
        var radius = Math.Min(Bounds.Width, Bounds.Height) / 2 - thickness / 2;
        if (radius <= 0) return;
        var center = new Point(Bounds.Width / 2, Bounds.Height / 2);
        context.DrawEllipse(null, new Pen(new SolidColorBrush(Palette.Gray, 0.2), thickness), center, radius, radius);
        var fraction = Math.Clamp(Fraction, 0, 0.9999);
        if (fraction <= 0) return;
        var angle = fraction * 2 * Math.PI;
        Point At(double a) => new(center.X + radius * Math.Sin(a), center.Y - radius * Math.Cos(a));
        var geometry = new StreamGeometry();
        using (var g = geometry.Open())
        {
            g.BeginFigure(At(0), false);
            g.ArcTo(At(angle), new Size(radius, radius), 0, angle > Math.PI, SweepDirection.Clockwise);
            g.EndFigure(false);
        }
        context.DrawGeometry(null, new Pen(new SolidColorBrush(Alert ? Palette.Danger : Palette.Accent), thickness, lineCap: PenLineCap.Round), geometry);
    }
}

/// Courbe des dernières mesures (0 à 100 %).
public sealed class UsageChart : Control
{
    public static readonly StyledProperty<IReadOnlyList<double>?> ValuesProperty = AvaloniaProperty.Register<UsageChart, IReadOnlyList<double>?>(nameof(Values));

    static UsageChart() => AffectsRender<UsageChart>(ValuesProperty);

    public IReadOnlyList<double>? Values { get => GetValue(ValuesProperty); set => SetValue(ValuesProperty, value); }

    public override void Render(DrawingContext context)
    {
        var bounds = new Rect(Bounds.Size);
        context.DrawRectangle(new SolidColorBrush(Palette.Gray, 0.08), null, bounds, 8, 8);
        if (Values is not { Count: > 1 } values) return;
        var step = bounds.Width / (PerformanceViewModel.HistoryLength - 1);
        var start = bounds.Width - step * (values.Count - 1);
        Point At(int i) => new(start + i * step, bounds.Height - Math.Clamp(values[i], 0, 100) / 100 * (bounds.Height - 4) - 2);
        var line = new StreamGeometry();
        var area = new StreamGeometry();
        using (var g = line.Open())
        {
            g.BeginFigure(At(0), false);
            for (var i = 1; i < values.Count; i++) g.LineTo(At(i));
            g.EndFigure(false);
        }
        using (var g = area.Open())
        {
            g.BeginFigure(new Point(start, bounds.Height), true);
            for (var i = 0; i < values.Count; i++) g.LineTo(At(i));
            g.LineTo(new Point(bounds.Width, bounds.Height));
            g.EndFigure(true);
        }
        context.DrawGeometry(new SolidColorBrush(Palette.Accent, 0.15), null, area);
        context.DrawGeometry(null, new Pen(new SolidColorBrush(Palette.Accent), 2), line);
    }
}

/// Blocs proportionnels à la taille de chaque élément ; un clic ouvre un dossier.
public sealed class Treemap : Control
{
    public static readonly StyledProperty<IReadOnlyList<MapBlock>?> BlocksProperty = AvaloniaProperty.Register<Treemap, IReadOnlyList<MapBlock>?>(nameof(Blocks));

    static Treemap() => AffectsRender<Treemap>(BlocksProperty);

    public IReadOnlyList<MapBlock>? Blocks { get => GetValue(BlocksProperty); set => SetValue(BlocksProperty, value); }

    public event Action<DiskNode>? Opened;

    Box[] boxes = [];

    Box[] Layout() => Blocks is { } blocks ? DiskMap.Treemap([.. blocks.Select(b => (double)b.Size)], new Box(0, 0, Bounds.Width, Bounds.Height)) : [];

    static Color ColorOf(MapBlock block) => block.Node switch
    {
        null => Color.FromArgb(128, 128, 128, 128),
        { IsFolder: false } => Color.FromArgb(190, 128, 128, 128),
        _ => HsvColor.ToRgb((0.38 + block.Index * 0.11) % 1 * 360, 0.45, 0.72),
    };

    public override void Render(DrawingContext context)
    {
        if (Blocks is not { } blocks) return;
        boxes = Layout();
        var typeface = new Typeface(FontFamily.Default, FontStyle.Normal, FontWeight.SemiBold);
        for (var i = 0; i < blocks.Count; i++)
        {
            var box = boxes[i];
            var rect = new Rect(box.X + 1, box.Y + 1, Math.Max(0, box.Width - 2), Math.Max(0, box.Height - 2));
            if (rect.Width <= 0 || rect.Height <= 0) continue;
            context.DrawRectangle(new SolidColorBrush(ColorOf(blocks[i])), null, rect, 4, 4);
            if (rect.Width <= 70 || rect.Height <= 34) continue;
            using (context.PushClip(rect))
            {
                var name = new FormattedText(blocks[i].Label, CultureInfo.CurrentUICulture, FlowDirection.LeftToRight, typeface, 12, Brushes.White) { MaxTextWidth = rect.Width - 10, MaxLineCount = 1, Trimming = TextTrimming.CharacterEllipsis };
                var size = new FormattedText(blocks[i].SizeText, CultureInfo.CurrentUICulture, FlowDirection.LeftToRight, Typeface.Default, 11, Brushes.White);
                context.DrawText(name, new Point(rect.X + 5, rect.Y + 4));
                context.DrawText(size, new Point(rect.X + 5, rect.Y + 20));
            }
        }
    }

    protected override void OnPointerPressed(PointerPressedEventArgs e)
    {
        base.OnPointerPressed(e);
        if (Blocks is not { } blocks) return;
        var point = e.GetPosition(this);
        for (var i = 0; i < Math.Min(boxes.Length, blocks.Count); i++)
        {
            var b = boxes[i];
            if (point.X >= b.X && point.X < b.X + b.Width && point.Y >= b.Y && point.Y < b.Y + b.Height)
            {
                if (blocks[i].Node is { IsFolder: true } node) Opened?.Invoke(node);
                return;
            }
        }
    }

    protected override void OnSizeChanged(SizeChangedEventArgs e)
    {
        base.OnSizeChanged(e);
        InvalidateVisual();
    }
}

/// En-tête d’une rubrique : icône teintée selon le risque, titre, badge de risque et explication.
public sealed class PageHeading : UserControl
{
    public static readonly StyledProperty<Page> PageProperty = AvaloniaProperty.Register<PageHeading, Page>(nameof(Page));
    public Page Page { get => GetValue(PageProperty); set => SetValue(PageProperty, value); }

    protected override void OnPropertyChanged(AvaloniaPropertyChangedEventArgs change)
    {
        base.OnPropertyChanged(change);
        if (change.Property != PageProperty) return;
        var color = Converters.SafetyColor(Page.Safety());
        var soft = new SolidColorBrush(color, 0.12);
        var strong = new SolidColorBrush(color);
        var icon = new Border
        {
            Width = 46, Height = 46, CornerRadius = new CornerRadius(11), Margin = new Thickness(0, 0, 14, 0),
            VerticalAlignment = Avalonia.Layout.VerticalAlignment.Top, Background = soft,
            Child = new FluentIcons.Avalonia.SymbolIcon { Symbol = MainViewModel.IconOf(Page), FontSize = 22, Foreground = strong },
        };
        var badge = new Border
        {
            CornerRadius = new CornerRadius(10), Padding = new Thickness(8, 3), VerticalAlignment = Avalonia.Layout.VerticalAlignment.Center, Background = soft,
            Child = new TextBlock { Text = Page.Safety().Text(), Classes = { "caption" }, FontWeight = FontWeight.SemiBold, Foreground = strong },
        };
        var text = new StackPanel
        {
            Spacing = 6,
            Children =
            {
                new StackPanel { Orientation = Avalonia.Layout.Orientation.Horizontal, Spacing = 10, Children = { new TextBlock { Text = Page.Title(), Classes = { "title" } }, badge } },
                new TextBlock { Text = Page.Explanation(), Classes = { "secondary" }, TextWrapping = TextWrapping.Wrap, MaxLines = 4 },
            },
        };
        Grid.SetColumn(text, 1);
        Content = new Grid { ColumnDefinitions = new ColumnDefinitions("Auto,*"), Children = { icon, text } };
    }
}
