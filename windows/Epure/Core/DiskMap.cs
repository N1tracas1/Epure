using System.Security;

namespace Epure.Core;

/// Un dossier ou un gros fichier du dossier personnel, avec la place qu’il occupe.
public sealed class DiskNode(string path, string name, bool isFolder, DiskNode? parent)
{
    public string Path { get; } = path;
    public string Name { get; } = name;
    /// Dossier : s’ouvre dans la carte.
    public bool IsFolder { get; } = isFolder;
    public DiskNode? Parent { get; } = parent;
    /// Dossier que Windows n’a pas laissé lire.
    public bool Unmeasured { get; set; }
    public long Size { get; set; }
    public List<DiskNode> Children { get; } = [];
    /// Fichiers trop petits pour avoir leur propre bloc, additionnés.
    public long SmallFiles { get; set; }

    /// Additionne les tailles de bas en haut et trie chaque niveau du plus gros au plus petit.
    public long Total()
    {
        Size += SmallFiles + Children.Sum(c => c.Total());
        Children.Sort((a, b) => b.Size.CompareTo(a.Size));
        return Size;
    }

    public List<DiskNode> Ancestors()
    {
        var chain = new List<DiskNode>();
        for (var node = this; node is not null; node = node.Parent) chain.Insert(0, node);
        return chain;
    }
}

public readonly record struct Box(double X, double Y, double Width, double Height);

public static class DiskMap
{
    /// Fichiers à partir de cette taille : un bloc à eux ; en dessous, regroupés dans « Autres fichiers ».
    public const long OwnBlockSize = 50 * 1_048_576L;

    /// Mesure tout le dossier. Les jonctions (« Application Data »…) ne sont pas suivies : elles mènent ailleurs.
    // ponytail: taille logique des fichiers (FileInfo.Length) ; la place réelle sur disque (compression NTFS) demanderait GetCompressedFileSize.
    public static DiskNode Build(string root, Action<int, string> progress, CancellationToken token)
    {
        var rootNode = new DiskNode(root, System.IO.Path.GetFileName(root), true, null);
        var files = 0;
        var lastReport = DateTime.MinValue;
        var stack = new Stack<DiskNode>([rootNode]);
        while (stack.TryPop(out var folder))
        {
            token.ThrowIfCancellationRequested();
            try
            {
                foreach (var entry in new DirectoryInfo(folder.Path).EnumerateFileSystemInfos("*", Scanner.Shallow))
                {
                    if (entry is DirectoryInfo directory)
                    {
                        if (directory.Attributes.HasFlag(FileAttributes.ReparsePoint)) continue;
                        var node = new DiskNode(directory.FullName, directory.Name, true, folder);
                        folder.Children.Add(node);
                        stack.Push(node);
                    }
                    else if (entry is FileInfo file && !Scanner.IsCloudOnly(file.Attributes))
                    {
                        files++;
                        if (file.Length >= OwnBlockSize) folder.Children.Add(new DiskNode(file.FullName, file.Name, false, folder) { Size = file.Length });
                        else folder.SmallFiles += file.Length;
                    }
                }
            }
            catch (Exception e) when (e is UnauthorizedAccessException or IOException or SecurityException) { folder.Unmeasured = true; }
            if ((DateTime.UtcNow - lastReport).TotalSeconds > 0.1)
            {
                lastReport = DateTime.UtcNow;
                progress(files, folder.Path);
            }
        }
        rootNode.Total();
        return rootNode;
    }

    /// Disposition « squarified » : des blocs proportionnels aux valeurs (triées du plus grand au plus petit),
    /// aussi proches du carré que possible.
    public static Box[] Treemap(IReadOnlyList<double> values, Box rect)
    {
        var boxes = new Box[values.Count];
        var total = values.Sum();
        if (total <= 0 || rect.Width <= 0 || rect.Height <= 0) return boxes;
        // Les valeurs nulles (en fin de liste, puisqu’elle est triée) n’ont pas de bloc.
        var areas = values.TakeWhile(v => v > 0).Select(v => v / total * rect.Width * rect.Height).ToArray();
        var free = rect;
        var start = 0;
        while (start < areas.Length)
        {
            var vertical = free.Width >= free.Height;
            var side = vertical ? free.Height : free.Width;
            // Pire allongement des blocs d’une rangée posée le long du petit côté.
            double Worst(int end)
            {
                var thickness = areas[start..end].Sum() / side;
                if (thickness <= 0) return double.PositiveInfinity;
                return areas[start..end].Max(a => Math.Max(a / thickness / thickness, thickness * thickness / Math.Max(a, double.Epsilon)));
            }
            var stop = start + 1;
            while (stop < areas.Length && Worst(stop + 1) <= Worst(stop)) stop++;
            var rowThickness = areas[start..stop].Sum() / side;
            var offset = 0.0;
            for (var i = start; i < stop; i++)
            {
                var length = rowThickness > 0 ? areas[i] / rowThickness : 0;
                boxes[i] = vertical
                    ? new Box(free.X, free.Y + offset, rowThickness, length)
                    : new Box(free.X + offset, free.Y, length, rowThickness);
                offset += length;
            }
            free = vertical
                ? new Box(free.X + rowThickness, free.Y, free.Width - rowThickness, free.Height)
                : new Box(free.X, free.Y + rowThickness, free.Width, free.Height - rowThickness);
            start = stop;
        }
        return boxes;
    }
}
