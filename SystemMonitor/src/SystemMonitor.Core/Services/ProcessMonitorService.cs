using System.Diagnostics;
using SystemMonitor.Core.Models;

namespace SystemMonitor.Core.Services;

/// <summary>
/// Список процесів через System.Diagnostics.Process — працює однаково на Windows, Linux і macOS.
/// % CPU = Δ(TotalProcessorTime) / Δ(реальний час) / кількість ядер.
/// </summary>
public sealed class ProcessMonitorService : IProcessMonitorService
{
    // PID → (накопичений час CPU, мітка часу виміру)
    private readonly Dictionary<int, (TimeSpan Cpu, long Stamp)> _previous = new();

    public IReadOnlyList<ProcessInfo> GetProcesses()
    {
        long now = Stopwatch.GetTimestamp();
        var result = new List<ProcessInfo>();
        var seen = new HashSet<int>();

        foreach (var process in Process.GetProcesses())
        {
            using var p = process;
            try
            {
                int pid = p.Id;
                string name = p.ProcessName;

                // Пам'ять і час CPU читаємо окремо: до системних процесів доступ може бути заборонений.
                long memory = 0;
                try { memory = p.WorkingSet64; } catch { /* немає доступу */ }

                double cpuPercent = 0;
                try
                {
                    TimeSpan total = p.TotalProcessorTime;
                    if (_previous.TryGetValue(pid, out var prev))
                    {
                        double elapsed = (now - prev.Stamp) / (double)Stopwatch.Frequency;
                        if (elapsed > 0)
                        {
                            cpuPercent = (total - prev.Cpu).TotalSeconds / elapsed
                                         / Environment.ProcessorCount * 100.0;
                        }
                    }
                    _previous[pid] = (total, now);
                    seen.Add(pid);
                }
                catch { /* немає доступу або процес завершився */ }

                result.Add(new ProcessInfo(pid, name, Math.Clamp(cpuPercent, 0, 100), memory));
            }
            catch
            {
                // Процес завершився під час читання — пропускаємо.
            }
        }

        // Прибираємо завершені процеси зі словника, щоб він не ріс.
        foreach (var pid in _previous.Keys.Where(k => !seen.Contains(k)).ToList())
            _previous.Remove(pid);

        return result;
    }
}
