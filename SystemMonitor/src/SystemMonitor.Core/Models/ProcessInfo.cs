namespace SystemMonitor.Core.Models;

/// <summary>Знімок одного процесу.</summary>
/// <param name="Pid">Ідентифікатор процесу.</param>
/// <param name="Name">Назва процесу.</param>
/// <param name="CpuPercent">Частка завантаження всього CPU, 0–100 (як у Диспетчері завдань Windows).</param>
/// <param name="MemoryBytes">Резидентна пам'ять (working set), байти.</param>
public sealed record ProcessInfo(int Pid, string Name, double CpuPercent, long MemoryBytes);
