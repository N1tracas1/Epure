using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using System.Text;

namespace Epure.Core;

/// Dossiers de Windows qu’Épure analyse. Sur un Mac (développement) ou avec EPURE_FAKE_ROOT,
/// tout pointe dans un faux arbre de dossiers : rien de réel n’est jamais touché.
public sealed record WinEnv
{
    public required string Home { get; init; }
    public required string Roaming { get; init; }
    public required string Local { get; init; }
    public required string ProgramData { get; init; }
    public required string Temp { get; init; }
    public required string Downloads { get; init; }
    public required string Documents { get; init; }
    public required string Desktop { get; init; }
    public required string Videos { get; init; }
    public required string Pictures { get; init; }
    public required string WindowsDir { get; init; }
    /// Program Files, Program Files (x86) et %LOCALAPPDATA%\Programs : là où les apps s’installent.
    public required string[] ProgramFiles { get; init; }
    /// Racines des disques internes (« C:\ »), chacun avec sa corbeille.
    public required string[] Drives { get; init; }
    /// Faux arbre : aperçu sur Mac ou tests.
    public bool IsFake { get; init; }

    public static WinEnv Current { get; } = Detect();

    static WinEnv Detect()
    {
        var fake = Environment.GetEnvironmentVariable("EPURE_FAKE_ROOT");
        if (fake is not null || !OperatingSystem.IsWindows()) return Fake(fake ?? Path.Combine(Path.GetTempPath(), "epure-preview"));
        string Folder(Environment.SpecialFolder folder) => Environment.GetFolderPath(folder);
        var home = Folder(Environment.SpecialFolder.UserProfile);
        var local = Folder(Environment.SpecialFolder.LocalApplicationData);
        return new WinEnv
        {
            Home = home,
            Roaming = Folder(Environment.SpecialFolder.ApplicationData),
            Local = local,
            ProgramData = Folder(Environment.SpecialFolder.CommonApplicationData),
            Temp = Path.TrimEndingDirectorySeparator(Path.GetTempPath()),
            Downloads = Native.DownloadsFolder() ?? Path.Combine(home, "Downloads"),
            Documents = Folder(Environment.SpecialFolder.MyDocuments),
            Desktop = Folder(Environment.SpecialFolder.DesktopDirectory),
            Videos = Folder(Environment.SpecialFolder.MyVideos),
            Pictures = Folder(Environment.SpecialFolder.MyPictures),
            WindowsDir = Folder(Environment.SpecialFolder.Windows),
            ProgramFiles = new[] { Folder(Environment.SpecialFolder.ProgramFiles), Folder(Environment.SpecialFolder.ProgramFilesX86), Path.Combine(local, "Programs") }
                .Where(p => p.Length > 0).Distinct(StringComparer.OrdinalIgnoreCase).ToArray(),
            Drives = DriveInfo.GetDrives().Where(d => d.DriveType == DriveType.Fixed && d.IsReady).Select(d => d.RootDirectory.FullName).ToArray(),
        };
    }

    /// Arbre imitant Windows sous `root` : C\Users\Moi\…, C\ProgramData…
    public static WinEnv Fake(string root)
    {
        var drive = Path.Combine(root, "C");
        var home = Path.Combine(drive, "Users", "Moi");
        var local = Path.Combine(home, "AppData", "Local");
        return new WinEnv
        {
            Home = home,
            Roaming = Path.Combine(home, "AppData", "Roaming"),
            Local = local,
            ProgramData = Path.Combine(drive, "ProgramData"),
            Temp = Path.Combine(local, "Temp"),
            Downloads = Path.Combine(home, "Downloads"),
            Documents = Path.Combine(home, "Documents"),
            Desktop = Path.Combine(home, "Desktop"),
            Videos = Path.Combine(home, "Videos"),
            Pictures = Path.Combine(home, "Pictures"),
            WindowsDir = Path.Combine(drive, "Windows"),
            ProgramFiles = [Path.Combine(drive, "Program Files"), Path.Combine(drive, "Program Files (x86)"), Path.Combine(local, "Programs")],
            Drives = [drive],
            IsFake = true,
        };
    }

    /// Mise à la corbeille, Explorateur, réglages : seulement sur un vrai Windows.
    public bool CanModify => !IsFake && OperatingSystem.IsWindows();

    public string Tilde(string path) => Format.Tilde(path, Home);

    public DiskSpace? DiskSpace()
    {
        try
        {
            var drive = new DriveInfo(Path.GetPathRoot(Path.GetFullPath(Home))!);
            return new DiskSpace(drive.AvailableFreeSpace, drive.TotalSize);
        }
        catch (Exception e) when (e is IOException or ArgumentException or UnauthorizedAccessException) { return null; }
    }
}

/// Appels à Windows : corbeille, Explorateur, programmes externes.
public static class Shell
{
    /// Met des éléments à la corbeille un par un. Renvoie ceux qui ont réellement quitté leur emplacement.
    /// Windows prévient (et laisse annuler) si un élément est trop gros pour la corbeille, au lieu de le détruire.
    public static HashSet<string> Recycle(IEnumerable<string> paths)
    {
        var moved = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        if (!WinEnv.Current.CanModify || !OperatingSystem.IsWindows()) return moved;
        foreach (var path in paths.Distinct(StringComparer.OrdinalIgnoreCase))
        {
            if (!Exists(path)) continue;
            // Hors disque interne (clé USB, réseau), Windows supprimerait sans corbeille : on refuse.
            if (!OnFixedDrive(path)) continue;
            Native.SendToRecycleBin(path);
            if (!Exists(path)) moved.Add(path);
        }
        return moved;
    }

    public static bool Exists(string path) => File.Exists(path) || Directory.Exists(path);

    static bool OnFixedDrive(string path)
    {
        try { return new DriveInfo(Path.GetPathRoot(path)!).DriveType == DriveType.Fixed; }
        catch (ArgumentException) { return false; }
    }

    /// Sélectionne l’élément dans l’Explorateur (dans le Finder sur Mac).
    public static void Reveal(string path)
    {
        if (OperatingSystem.IsWindows()) Start("explorer.exe", $"/select,\"{path}\"");
        else if (OperatingSystem.IsMacOS()) Start("open", $"-R \"{path}\"");
    }

    /// Ouvre un dossier, un réglage (« ms-settings:… ») ou une page de Sécurité Windows.
    public static void Open(string target)
    {
        if (!OperatingSystem.IsWindows()) return;
        try { Process.Start(new ProcessStartInfo(target) { UseShellExecute = true }); }
        catch (Exception e) when (e is System.ComponentModel.Win32Exception or InvalidOperationException) { }
    }

    public static Process? Start(string file, string arguments, bool shellExecute = false)
    {
        try { return Process.Start(new ProcessStartInfo(file, arguments) { UseShellExecute = shellExecute }); }
        catch (Exception e) when (e is System.ComponentModel.Win32Exception or InvalidOperationException) { return null; }
    }

    public sealed record ToolResult(int Status, string Output, string Errors);

    /// Lance un outil et attend sa réponse (au plus `timeout`).
    public static ToolResult? Run(string file, string arguments, TimeSpan timeout)
    {
        try
        {
            using var process = Process.Start(new ProcessStartInfo(file, arguments)
            {
                RedirectStandardOutput = true, RedirectStandardError = true, UseShellExecute = false, CreateNoWindow = true,
                StandardOutputEncoding = Encoding.UTF8,
            });
            if (process is null) return null;
            var output = process.StandardOutput.ReadToEndAsync();
            var errors = process.StandardError.ReadToEndAsync();
            if (!process.WaitForExit(timeout)) { process.Kill(true); return null; }
            return new ToolResult(process.ExitCode, output.Result, errors.Result);
        }
        catch (Exception e) when (e is System.ComponentModel.Win32Exception or InvalidOperationException) { return null; }
    }

    /// Script PowerShell passé encodé : aucun souci de guillemets.
    public static ToolResult? PowerShell(string script, TimeSpan timeout)
    {
        var encoded = Convert.ToBase64String(Encoding.Unicode.GetBytes("[Console]::OutputEncoding = [Text.Encoding]::UTF8\n" + script));
        return Run("powershell.exe", $"-NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand {encoded}", timeout);
    }
}

[SupportedOSPlatform("windows")]
static class Native
{
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct SHFILEOPSTRUCT
    {
        public IntPtr hwnd;
        public uint wFunc;
        public string pFrom;
        public string? pTo;
        public ushort fFlags;
        public int fAnyOperationsAborted;
        public IntPtr hNameMappings;
        public string? lpszProgressTitle;
    }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    static extern int SHFileOperation(ref SHFILEOPSTRUCT operation);

    const uint FO_DELETE = 3;
    const ushort FOF_SILENT = 0x4, FOF_NOCONFIRMATION = 0x10, FOF_ALLOWUNDO = 0x40, FOF_NOERRORUI = 0x400, FOF_WANTNUKEWARNING = 0x4000;

    public static void SendToRecycleBin(string path)
    {
        var operation = new SHFILEOPSTRUCT
        {
            wFunc = FO_DELETE,
            pFrom = path + "\0\0",
            fFlags = FOF_ALLOWUNDO | FOF_NOCONFIRMATION | FOF_WANTNUKEWARNING | FOF_SILENT | FOF_NOERRORUI,
        };
        SHFileOperation(ref operation);
    }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    static extern int SHEmptyRecycleBin(IntPtr hwnd, string? rootPath, uint flags);

    const uint SHERB_NOCONFIRMATION = 1, SHERB_NOPROGRESSUI = 2, SHERB_NOSOUND = 4;

    /// Vide toutes les corbeilles. Vrai si réussi (ou déjà vide).
    public static bool EmptyRecycleBin()
    {
        var result = SHEmptyRecycleBin(IntPtr.Zero, null, SHERB_NOCONFIRMATION | SHERB_NOPROGRESSUI | SHERB_NOSOUND);
        return result == 0 || result == unchecked((int)0x8000FFFF);
    }

    [DllImport("shell32.dll")]
    static extern int SHGetKnownFolderPath([MarshalAs(UnmanagedType.LPStruct)] Guid id, uint flags, IntPtr token, out IntPtr path);

    static readonly Guid DownloadsId = new("374DE290-123F-4565-9164-39C4925E467B");

    public static string? DownloadsFolder()
    {
        if (SHGetKnownFolderPath(DownloadsId, 0, IntPtr.Zero, out var pointer) != 0) return null;
        try { return Marshal.PtrToStringUni(pointer); }
        finally { Marshal.FreeCoTaskMem(pointer); }
    }
}
