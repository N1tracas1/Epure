using System.Globalization;
using System.Reflection;
using System.Text.Json;

namespace Epure.Core;

/// Textes de l’interface. Le français est la langue source : chaque texte sert de clé,
/// et Resources/en.json en donne la traduction anglaise (vérifiée par Epure.Tests).
public static class L
{
    public static readonly string[] Available = ["fr", "en"];

    static Dictionary<string, string>? table;

    /// Langue affichée : « fr » ou « en ».
    public static string Language { get; private set; } = "fr";

    /// Langue et réglages régionaux de Windows (ordre jour/mois, séparateur décimal).
    public static CultureInfo Culture { get; private set; } = CultureInfo.GetCultureInfo("fr-FR");

    /// `choice` vide : langue de Windows si Épure la parle, sinon le français.
    public static void Init(string? choice)
    {
        var system = CultureInfo.CurrentUICulture.TwoLetterISOLanguageName;
        Language = Available.Contains(choice) ? choice! : Available.Contains(system) ? system : "fr";
        table = Language == "fr" ? null : Load(Language);
        var region = RegionInfo.CurrentRegion.TwoLetterISORegionName;
        try { Culture = CultureInfo.GetCultureInfo($"{Language}-{region}"); }
        catch (CultureNotFoundException) { Culture = CultureInfo.GetCultureInfo(Language); }
        CultureInfo.CurrentCulture = Culture;
        CultureInfo.CurrentUICulture = Culture;
    }

    public static Dictionary<string, string> Load(string language)
    {
        using var stream = Assembly.GetExecutingAssembly().GetManifestResourceStream($"{language}.json");
        return stream is null ? [] : JsonSerializer.Deserialize<Dictionary<string, string>>(stream) ?? [];
    }

    /// Texte traduit.
    public static string T(string fr) => table?.GetValueOrDefault(fr) ?? fr;

    /// Texte traduit avec des valeurs : « {0} fichiers parcourus ».
    public static string F(string fr, params object?[] args) => string.Format(Culture, T(fr), args);

    /// Singulier ou pluriel selon la langue (0 est au singulier en français, au pluriel en anglais).
    /// `{0}` est le nombre, `{1}`… les valeurs suivantes.
    public static string P(long count, string one, string many, params object?[] more)
    {
        var singular = Language == "fr" ? count < 2 : count == 1;
        return F(singular ? one : many, [count, .. more]);
    }

    /// Nom de chaque langue écrit dans cette langue.
    public static string NameOf(string code) => code switch { "fr" => "Français", "en" => "English", _ => code };
}

public static class Format
{
    /// Tailles en unités binaires, comme l’Explorateur de fichiers (« 1,5 Go »).
    public static string Bytes(long bytes)
    {
        string[] units = L.Language == "fr" ? ["o", "Ko", "Mo", "Go", "To"] : ["bytes", "KB", "MB", "GB", "TB"];
        if (bytes < 1024) return $"{bytes} {units[0]}";
        double value = bytes;
        var unit = 0;
        while (value >= 1024 && unit < units.Length - 1) { value /= 1024; unit++; }
        return value.ToString(value < 100 ? "0.#" : "0", L.Culture) + " " + units[unit];
    }

    /// « 12 nov. 2026 ».
    public static string Date(DateTime date) => date.ToLocalTime().ToString("d MMM yyyy", L.Culture);

    /// Chemin raccourci : « ~\Documents » plutôt que « C:\Users\nom\Documents ».
    public static string Tilde(string path, string home) =>
        path.StartsWith(home, StringComparison.OrdinalIgnoreCase) ? "~" + path[home.Length..] : path;
}
