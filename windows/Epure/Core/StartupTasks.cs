using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using System.Text.RegularExpressions;
using Microsoft.CSharp.RuntimeBinder;
using Microsoft.Win32;

namespace Epure.Core;

public enum TaskStart { Logon, Boot }

/// Tâche planifiée d’un autre éditeur que Microsoft, lancée à l’ouverture de session ou au démarrage.
/// `Path` (« \Dossier\Nom ») l’identifie auprès du Planificateur de tâches.
public sealed record StartupTask(string Path, string Name, string? Target, TaskStart When, bool Enabled, bool IsUpdater);

public static partial class StartupTasks
{
    /// Le dossier \Microsoft de Windows n’est jamais lu ni modifié.
    public static bool IsMicrosoftFolder(string path) =>
        path.Equals(@"\Microsoft", StringComparison.OrdinalIgnoreCase) || path.StartsWith(@"\Microsoft\", StringComparison.OrdinalIgnoreCase);

    /// Les tâches de mise à jour installent les correctifs de sécurité de l’app : on prévient avant de les désactiver.
    public static bool IsUpdater(string name, string? target) =>
        name.Contains("update", StringComparison.OrdinalIgnoreCase) || (target is not null && System.IO.Path.GetFileName(target).Contains("update", StringComparison.OrdinalIgnoreCase));

    /// « OneDrive Standalone Update Task-S-1-5-21-… » → « OneDrive Standalone Update Task ».
    public static string CleanName(string name) => UserSuffix().Replace(name, "");

    [GeneratedRegex(@"-S-1-5-21(-\d+)+$")]
    private static partial Regex UserSuffix();

    const int EnumHidden = 1, TriggerBoot = 8, TriggerLogon = 9, ActionExec = 0, ActionCom = 5;

    [SupportedOSPlatform("windows")]
    internal static dynamic Connect()
    {
        dynamic service = Activator.CreateInstance(Type.GetTypeFromProgID("Schedule.Service", throwOnError: true)!)!;
        service.Connect();
        return service;
    }

    /// Lecture par l’API COM du Planificateur : des nombres et des chemins, rien qui dépende de la langue de Windows.
    [SupportedOSPlatform("windows")]
    public static List<StartupTask> Read()
    {
        var found = new List<StartupTask>();
        Walk(Connect().GetFolder(@"\"), found);
        return found;
    }

    [SupportedOSPlatform("windows")]
    static void Walk(dynamic folder, List<StartupTask> found)
    {
        try
        {
            if (IsMicrosoftFolder((string)folder.Path)) return;
            dynamic tasks = folder.GetTasks(EnumHidden);
            for (var i = 1; i <= (int)tasks.Count; i++) Add(tasks[i], found);
            dynamic folders = folder.GetFolders(0);
            for (var i = 1; i <= (int)folders.Count; i++) Walk(folders[i], found);
        }
        catch (Exception e) when (e is COMException or UnauthorizedAccessException or RuntimeBinderException) { } // dossier illisible : on passe
    }

    [SupportedOSPlatform("windows")]
    static void Add(dynamic task, List<StartupTask> found)
    {
        try
        {
            dynamic definition = task.Definition;
            TaskStart? when = null;
            dynamic triggers = definition.Triggers;
            for (var i = 1; i <= (int)triggers.Count; i++)
            {
                int type = triggers[i].Type;
                if (type == TriggerLogon) { when = TaskStart.Logon; break; }
                if (type == TriggerBoot) when = TaskStart.Boot;
            }
            if (when is null || ((string)task.Path).Equals(Background.TaskPath, StringComparison.OrdinalIgnoreCase)) return; // celle d’Épure : page Automatique

            // Une tâche n’est à Windows que si toutes ses actions le sont : une première action leurre ne cache pas la suivante.
            string? target = null;
            var allMicrosoft = true;
            dynamic actions = definition.Actions;
            for (var i = 1; i <= (int)actions.Count; i++)
            {
                dynamic action = actions[i];
                int kind = action.Type;
                string? file = kind == ActionExec ? Resolve((string?)action.Path, (string?)action.WorkingDirectory)
                    : kind == ActionCom ? ComServer((string?)action.ClassId) : null;
                if (file is null || IsMicrosoft(file)) { target ??= file; continue; }
                if (allMicrosoft) target = file;
                allMicrosoft = false;
            }
            if (allMicrosoft && target is not null) return;
            string name = task.Name;
            found.Add(new StartupTask((string)task.Path, CleanName(name), target, when.Value, (bool)task.Enabled, IsUpdater(name, target)));
        }
        catch (Exception e) when (e is COMException or UnauthorizedAccessException or RuntimeBinderException) { } // définition illisible : on passe à la suivante
    }

    /// Comme Windows : un nom sans chemin est cherché dans le dossier de travail de la tâche, puis dans System32.
    /// Introuvable : le nom tel quel, qui ne passera jamais pour un programme de Windows.
    static string? Resolve(string? path, string? workingDirectory = null)
    {
        if (string.IsNullOrWhiteSpace(path)) return null;
        var file = Environment.ExpandEnvironmentVariables(path.Trim().Trim('"'));
        if (System.IO.Path.IsPathRooted(file)) return System.IO.Path.GetFullPath(file); // « C:\Windows\..\Users\… » ramené à sa vraie place
        if (!System.IO.Path.HasExtension(file)) file += ".exe";
        foreach (var folder in new[] { workingDirectory is { Length: > 0 } w ? Environment.ExpandEnvironmentVariables(w.Trim('"')) : null, Environment.SystemDirectory })
            if (folder is not null && System.IO.Path.Combine(folder, file) is var candidate && File.Exists(candidate)) return System.IO.Path.GetFullPath(candidate);
        return file;
    }

    [SupportedOSPlatform("windows")]
    static string? ComServer(string? id)
    {
        if (id is null) return null;
        using var key = Registry.ClassesRoot.OpenSubKey($@"CLSID\{id}\InprocServer32") ?? Registry.ClassesRoot.OpenSubKey($@"CLSID\{id}\LocalServer32");
        return key?.GetValue(null) is string server ? Resolve(CommandLine.Split(server).File) : null;
    }

    /// Programmes de Windows qui lancent autre chose (scripts, installeurs, lignes de commande) : une tâche qui passe
    /// par eux est montrée, même s’ils sont dans Windows.
    static readonly HashSet<string> Launchers = new(StringComparer.OrdinalIgnoreCase)
    {
        "cmd", "powershell", "pwsh", "wscript", "cscript", "mshta", "rundll32", "regsvr32", "conhost", "msiexec", "forfiles",
        "schtasks", "certutil", "bitsadmin", "curl", "hh", "wmic", "pcalua", "cmstp", "odbcconf", "msbuild", "installutil",
        "regasm", "regsvcs", "bash", "wsl", "mavinject", "scriptrunner",
    };

    /// Programme de Windows (fichier présent dans Windows, hors lanceurs) ou signé par Microsoft.
    /// Jamais d’après l’auteur ou l’éditeur déclarés : n’importe qui peut les écrire.
    [SupportedOSPlatform("windows")]
    static bool IsMicrosoft(string target)
    {
        if (!File.Exists(target)) return false;
        var windows = Environment.GetFolderPath(Environment.SpecialFolder.Windows);
        if (Scanner.IsSameOrInside(target, windows)) return !Launchers.Contains(System.IO.Path.GetFileNameWithoutExtension(target));
        return Signature.Organization(target) == "Microsoft Corporation";
    }

    /// Désactive ou réactive, sans jamais supprimer. Vrai si le Planificateur confirme le nouvel état.
    public static bool SetEnabled(string taskPath, bool enabled)
    {
        if (!OperatingSystem.IsWindows() || !WinEnv.Current.CanModify) return false;
        var cut = taskPath.LastIndexOf('\\');
        var folder = cut <= 0 ? @"\" : taskPath[..cut];
        var name = taskPath[(cut + 1)..];
        if (IsMicrosoftFolder(folder)) return false;
        try
        {
            dynamic parent = Connect().GetFolder(folder);
            parent.GetTask(name).Enabled = enabled;
            return (bool)parent.GetTask(name).Enabled == enabled;
        }
        catch (Exception e) when (e is COMException or UnauthorizedAccessException)
        {
            var start = new System.Diagnostics.ProcessStartInfo("schtasks.exe") { UseShellExecute = false, CreateNoWindow = true };
            foreach (var argument in new[] { "/change", "/tn", taskPath, enabled ? "/enable" : "/disable" }) start.ArgumentList.Add(argument);
            using var process = System.Diagnostics.Process.Start(start);
            return process is not null && process.WaitForExit(15_000) && process.ExitCode == 0; // le texte affiché est traduit : seul le code compte
        }
    }
}
