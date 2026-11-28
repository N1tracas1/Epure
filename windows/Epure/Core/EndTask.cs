using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Runtime.Versioning;

namespace Epure.Core;

/// Fin de tâche en deux temps : demander la fermeture de chaque fenêtre (comme un clic sur sa croix),
/// puis, seulement après une confirmation à part, forcer l’arrêt processus par processus.
[SupportedOSPlatform("windows")]
public static class EndTask
{
    /// Jamais proposés : noyau, session, bureau, sécurité. Arrêter l’un d’eux fige ou plante Windows.
    /// IsProcessCritical et la protection PPL couvrent le reste.
    static readonly HashSet<string> Never = new(StringComparer.OrdinalIgnoreCase)
    {
        "Idle", "System", "Secure System", "Registry", "Memory Compression", "smss", "csrss", "wininit", "winlogon",
        "services", "lsass", "LsaIso", "svchost", "dwm", "fontdrvhost", "LogonUI", "LockApp", "sihost", "ctfmon",
        "explorer", "ApplicationFrameHost", "ShellExperienceHost", "StartMenuExperienceHost", "SearchHost", "SearchApp",
        "TextInputHost", "RuntimeBroker", "dllhost", "taskhostw", "conhost", "audiodg", "spoolsv", "WUDFHost",
        "MsMpEng", "NisSrv", "MpDefenderCoreService", "SecurityHealthService", "SecurityHealthSystray", "smartscreen",
    };

    static readonly int OwnSession = Process.GetCurrentProcess().SessionId;

    /// Un programme de l’utilisateur, ni critique ni protégé par Windows.
    public static bool CanEnd(Process process)
    {
        try
        {
            if (process.Id is 0 or 4 || process.Id == Environment.ProcessId || process.HasExited) return false;
            if (process.SessionId != OwnSession || Never.Contains(process.ProcessName)) return false;
        }
        catch (Exception e) when (e is InvalidOperationException or Win32Exception) { return false; }

        var handle = OpenProcess(ProcessQueryLimitedInformation, false, process.Id);
        if (handle == 0) return false; // Windows refuse même de le lire : on n’y touche pas
        try
        {
            if (IsProcessCritical(handle, out var critical) && critical) return false; // l’arrêter = écran bleu
            // Antivirus et autres processus protégés : refusés même à un administrateur.
            return !GetProcessInformation(handle, ProcessProtectionLevelInfo, out var level, sizeof(uint)) || level == ProtectionLevelNone;
        }
        finally { CloseHandle(handle); }
    }

    public enum CloseResult { Sent, NoWindow, WaitingForUser }

    /// Demande la fermeture de toutes les fenêtres du groupe, y compris le cadre d’une app du Microsoft Store.
    /// Une fenêtre bloquée par une boîte de dialogue n’est pas fermée : la boîte passe au premier plan.
    public static CloseResult RequestClose(IReadOnlyCollection<Process> group)
    {
        var ids = group.Select(p => p.Id).ToHashSet();
        var targets = new List<nint>();
        EnumWindows((window, _) =>
        {
            if (!IsWindowVisible(window) || GetWindow(window, GwOwner) != 0) return true;
            GetWindowThreadProcessId(window, out var id);
            if (ids.Contains((int)id) || HostsStoreApp(window, ids)) targets.Add(window);
            return true;
        }, 0);
        if (targets.Count == 0) return CloseResult.NoWindow;

        var waiting = false;
        foreach (var window in targets)
        {
            if (!IsWindowEnabled(window))
            {
                SetForegroundWindow(GetLastActivePopup(window));
                waiting = true;
            }
            else PostMessage(window, WmClose, 0, 0); // Post et non Send : une app figée ne bloque pas Épure
        }
        return waiting ? CloseResult.WaitingForUser : CloseResult.Sent;
    }

    static bool HostsStoreApp(nint frame, HashSet<int> ids)
    {
        var name = new char[64];
        if (new string(name, 0, GetClassName(frame, name, name.Length)) != "ApplicationFrameWindow") return false;
        var found = false;
        EnumChildWindows(frame, (child, _) =>
        {
            GetWindowThreadProcessId(child, out var id);
            found = ids.Contains((int)id);
            return !found;
        }, 0);
        return found;
    }

    /// Vrai si tout le groupe s’est arrêté avant le délai. Interroge HasExited (droits de lecture seulement) :
    /// WaitForExitAsync demande tous les droits et échoue sur un processus que Windows protège.
    public static async Task<bool> WaitGone(IReadOnlyCollection<Process> group, TimeSpan timeout)
    {
        var deadline = Environment.TickCount64 + (long)timeout.TotalMilliseconds;
        while (!group.All(HasExited))
        {
            if (Environment.TickCount64 >= deadline) return false;
            await Task.Delay(100);
        }
        return true;
    }

    /// Arrêt forcé, après confirmation. Processus par processus : arrêter l’arbre emporterait aussi
    /// des programmes d’un autre nom (un jeu lancé par Steam, les terminaux d’un éditeur).
    /// Renvoie le nombre de processus que Windows protège.
    public static int Force(IReadOnlyCollection<Process> group)
    {
        var refused = 0;
        foreach (var process in group)
        {
            try
            {
                if (process.HasExited) continue;
                if (!CanEnd(process)) { refused++; continue; }
                process.Kill();
            }
            catch (Win32Exception e) when (e.NativeErrorCode == 5) { refused++; } // accès refusé : protégé
            catch (Exception e) when (e is Win32Exception or InvalidOperationException) { } // déjà en train de s’arrêter
        }
        return refused;
    }

    static bool HasExited(Process process)
    {
        try { return process.HasExited; }
        catch (InvalidOperationException) { return true; }
        catch (Win32Exception) { return false; } // illisible : rien ne prouve qu’il s’est arrêté
    }

    const uint ProcessQueryLimitedInformation = 0x1000, WmClose = 0x0010, GwOwner = 4, ProtectionLevelNone = 0xFFFFFFFE;
    const int ProcessProtectionLevelInfo = 7;
    delegate bool EnumProc(nint window, nint parameter);

    [DllImport("kernel32.dll", SetLastError = true)] static extern nint OpenProcess(uint access, bool inherit, int id);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(nint handle);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool IsProcessCritical(nint handle, out bool critical);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool GetProcessInformation(nint handle, int infoClass, out uint info, int size);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc callback, nint parameter);
    [DllImport("user32.dll")] static extern bool EnumChildWindows(nint parent, EnumProc callback, nint parameter);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(nint window, out uint id);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(nint window);
    [DllImport("user32.dll")] static extern bool IsWindowEnabled(nint window);
    [DllImport("user32.dll")] static extern nint GetWindow(nint window, uint command);
    [DllImport("user32.dll")] static extern nint GetLastActivePopup(nint window);
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(nint window);
    [DllImport("user32.dll", EntryPoint = "PostMessageW")] static extern bool PostMessage(nint window, uint message, nint w, nint l);
    [DllImport("user32.dll", CharSet = CharSet.Unicode, EntryPoint = "GetClassNameW")] static extern int GetClassName(nint window, [Out] char[] name, int max);
}
