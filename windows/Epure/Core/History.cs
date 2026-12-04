using System.Text.Json;

namespace Epure.Core;

/// Une ligne du journal : ce qu’Épure a mis à la corbeille, d’où, et combien ça pesait.
public sealed record HistoryEntry(DateTime Date, string Path, long Size);

/// Journal de ce qu’Épure a mis à la corbeille, dans %APPDATA%\Epure\history.json. Gardé sur le PC seulement, les plus récents d’abord.
public static class History
{
    public const int Limit = 2_000;

    public static string FilePath => System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Epure", "history.json");

    public static List<HistoryEntry> Load(string? file = null)
    {
        try { return JsonSerializer.Deserialize<List<HistoryEntry>>(File.ReadAllText(file ?? FilePath)) ?? []; }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException) { return []; }
    }

    /// Ajoute en tête et garde les `Limit` plus récents.
    public static void Append(IEnumerable<HistoryEntry> entries, string? file = null)
    {
        var added = entries.ToList();
        if (added.Count > 0) Save([.. added.Concat(Load(file)).Take(Limit)], file);
    }

    public static void Save(List<HistoryEntry> entries, string? file = null)
    {
        var path = file ?? FilePath;
        try
        {
            Directory.CreateDirectory(System.IO.Path.GetDirectoryName(path)!);
            File.WriteAllText(path, JsonSerializer.Serialize(entries));
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }
}
