using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Runtime.Versioning;

namespace Epure.Core;

/// Consommation d’un programme, toutes ses instances regroupées (Chrome et ses dizaines de processus).
/// `QuitId` : processus à fenêtre que l’on peut fermer poliment, comme en cliquant sur sa croix.
public sealed record AppUsage(string Key, string Name, double Cpu, long Memory, int Processes, bool IsSystem, int? QuitId);

public sealed record UsageSnapshot(double Cpu, long MemoryUsed, long MemoryTotal, int MemoryLoad, List<AppUsage>? Apps)
{
    public double MemoryFraction => MemoryTotal > 0 ? (double)MemoryUsed / MemoryTotal : 0;
}

/// Mesure du processeur et de la mémoire, comme le Gestionnaire des tâches : l’appelant échantillonne à intervalle régulier.
public sealed class SystemMonitor
{
    (ulong Busy, ulong Total)? previousTicks;
    (DateTime Date, Dictionary<int, TimeSpan> Times)? previousTimes;
    /// Processus protégés (antivirus, système) dont Windows refuse le temps processeur : inutile de redemander.
    readonly HashSet<int> denied = [];
    readonly Dictionary<string, string> displayNames = new(StringComparer.OrdinalIgnoreCase);
    readonly Random preview = new(7);

    public UsageSnapshot Sample(bool withProcesses)
    {
        double cpu = 0;
        if (Ticks() is { } ticks)
        {
            if (previousTicks is { } before && ticks.Total > before.Total)
                cpu = (double)(ticks.Busy - before.Busy) / (ticks.Total - before.Total);
            previousTicks = ticks;
        }
        var (used, total, load) = Memory();
        return new UsageSnapshot(Math.Clamp(cpu, 0, 1), used, total, load, withProcesses ? Apps() : null);
    }

    (ulong Busy, ulong Total)? Ticks()
    {
        if (!OperatingSystem.IsWindows())
        {
            // Aperçu sur Mac : une courbe plausible.
            var total = (previousTicks?.Total ?? 0) + 1000;
            return ((previousTicks?.Busy ?? 0) + (ulong)preview.Next(80, 350), total);
        }
        return Native.SystemTimes();
    }

    (long Used, long Total, int Load) Memory()
    {
        if (OperatingSystem.IsWindows() && Native.MemoryStatus() is { } status)
            return ((long)(status.Total - status.Available), (long)status.Total, (int)status.Load);
        var physical = GC.GetGCMemoryInfo().TotalAvailableMemoryBytes;
        return ((long)(physical * 0.58), physical, 58);
    }

    List<AppUsage> Apps()
    {
        var now = DateTime.UtcNow;
        var own = Environment.ProcessId;
        var times = new Dictionary<int, TimeSpan>();
        var elapsed = previousTimes is { } p ? (now - p.Date).TotalSeconds : 0;
        var groups = new Dictionary<string, (string Name, double Cpu, long Memory, int Count, bool System, int? Quit)>(StringComparer.OrdinalIgnoreCase);

        foreach (var process in Process.GetProcesses())
        {
            using (process)
            {
                try
                {
                    if (process.Id == 0) continue; // « Processus inactif du système » : c’est le temps libre du processeur.
                    double cpu = 0;
                    if (!denied.Contains(process.Id))
                    {
                        try
                        {
                            var time = process.TotalProcessorTime;
                            times[process.Id] = time;
                            if (elapsed > 0.5 && previousTimes!.Value.Times.TryGetValue(process.Id, out var before))
                                cpu = Math.Max(0, (time - before).TotalSeconds) / elapsed / Environment.ProcessorCount;
                        }
                        catch (Exception e) when (e is System.ComponentModel.Win32Exception or InvalidOperationException or NotSupportedException) { denied.Add(process.Id); }
                    }
                    var key = process.ProcessName;
                    var hasWindow = OperatingSystem.IsWindows() && process.MainWindowHandle != IntPtr.Zero;
                    var system = OperatingSystem.IsWindows() && process.SessionId == 0;
                    var group = groups.GetValueOrDefault(key, (DisplayName(process, hasWindow), 0, 0, 0, system, null));
                    group.Cpu += cpu;
                    group.Memory += process.WorkingSet64;
                    group.Count++;
                    if (hasWindow && process.Id != own) group.Quit ??= process.Id;
                    groups[key] = group;
                }
                catch (InvalidOperationException) { } // processus terminé pendant la lecture
            }
        }
        previousTimes = (now, times);
        return [.. groups.Select(g => new AppUsage(g.Key, g.Value.Name, g.Value.Cpu, g.Value.Memory, g.Value.Count, g.Value.System, g.Value.Quit))];
    }

    /// « Google Chrome » plutôt que « chrome » : description du programme, lue une fois pour les apps à fenêtre.
    string DisplayName(Process process, bool hasWindow)
    {
        if (displayNames.TryGetValue(process.ProcessName, out var cached)) return cached;
        var name = process.ProcessName;
        if (hasWindow)
        {
            try { if (process.MainModule?.FileVersionInfo.FileDescription is { Length: > 0 } description) name = description; }
            catch (Exception e) when (e is System.ComponentModel.Win32Exception or InvalidOperationException) { }
            displayNames[process.ProcessName] = name;
        }
        return name;
    }

    /// Ferme la fenêtre principale : l’app peut demander d’enregistrer, rien n’est tué de force.
    public static bool Quit(int id)
    {
        if (id == Environment.ProcessId) return false;
        try
        {
            using var process = Process.GetProcessById(id);
            return process.CloseMainWindow();
        }
        catch (Exception e) when (e is ArgumentException or InvalidOperationException or System.ComponentModel.Win32Exception) { return false; }
    }

    [SupportedOSPlatform("windows")]
    static class Native
    {
        [DllImport("kernel32.dll", SetLastError = true)]
        static extern bool GetSystemTimes(out long idle, out long kernel, out long user);

        /// Temps du noyau (qui inclut l’inactivité) et de l’utilisateur, cumulés sur tous les cœurs.
        public static (ulong Busy, ulong Total)? SystemTimes()
        {
            if (!GetSystemTimes(out var idle, out var kernel, out var user)) return null;
            var total = (ulong)(kernel + user);
            return (total - (ulong)idle, total);
        }

        [StructLayout(LayoutKind.Sequential)]
        struct MEMORYSTATUSEX
        {
            public uint dwLength, dwMemoryLoad;
            public ulong ullTotalPhys, ullAvailPhys, ullTotalPageFile, ullAvailPageFile, ullTotalVirtual, ullAvailVirtual, ullAvailExtendedVirtual;
        }

        [DllImport("kernel32.dll", SetLastError = true)]
        static extern bool GlobalMemoryStatusEx(ref MEMORYSTATUSEX status);

        public static (ulong Total, ulong Available, uint Load)? MemoryStatus()
        {
            var status = new MEMORYSTATUSEX { dwLength = (uint)Marshal.SizeOf<MEMORYSTATUSEX>() };
            return GlobalMemoryStatusEx(ref status) ? (status.ullTotalPhys, status.ullAvailPhys, status.dwMemoryLoad) : null;
        }
    }
}
