namespace SystemMonitor.Core.Models;

/// <summary>Знімок стану процесора.</summary>
/// <param name="UsagePercent">Сумарне завантаження, 0–100.</param>
/// <param name="FrequencyMhz">Частота в МГц; null, якщо ОС її не надає.</param>
/// <param name="LogicalCoreCount">Кількість логічних ядер.</param>
public sealed record CpuMetrics(double UsagePercent, double? FrequencyMhz, int LogicalCoreCount);
