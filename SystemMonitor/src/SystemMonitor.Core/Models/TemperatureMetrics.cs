namespace SystemMonitor.Core.Models;

/// <summary>Один температурний датчик.</summary>
public sealed record TemperatureSensor(string Name, double Celsius);

/// <summary>Знімок температур системи.</summary>
/// <param name="CpuCelsius">Температура процесора; null, якщо ОС її не надає.</param>
/// <param name="Sensors">Усі знайдені датчики.</param>
/// <param name="Note">Пояснення, чому дані недоступні (якщо так).</param>
public sealed record TemperatureMetrics(
    double? CpuCelsius,
    IReadOnlyList<TemperatureSensor> Sensors,
    string? Note = null);
