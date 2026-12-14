using System.Runtime.Versioning;
using SystemMonitor.Core.Models;

namespace SystemMonitor.Core.Services.Platforms;

/// <summary>macOS: температурні датчики через IOHID (див. MacHidTemperatureReader).</summary>
[SupportedOSPlatform("macos")]
internal sealed class MacOsTemperatureService : ITemperatureService
{
    private readonly object _lock = new();
    private MacHidTemperatureReader? _reader;
    private string? _failure;

    public TemperatureMetrics Read()
    {
        lock (_lock)
        {
            var empty = Array.Empty<TemperatureSensor>();

            // «Вимикач» на випадок проблем із непублічним API: SYSMON_NO_HID=1
            if (Environment.GetEnvironmentVariable("SYSMON_NO_HID") == "1")
                return new TemperatureMetrics(null, empty, "Читання датчиків вимкнено змінною середовища SYSMON_NO_HID.");

            if (_failure is not null) return new TemperatureMetrics(null, empty, _failure);

            try
            {
                _reader ??= new MacHidTemperatureReader();

                var sensors = _reader.Read()
                    .Select(s => new TemperatureSensor(s.Name, s.Celsius))
                    .OrderBy(s => s.Name, StringComparer.OrdinalIgnoreCase)
                    .ToList();

                string? note = sensors.Count == 0 ? "macOS не повернула жодного температурного датчика." : null;
                return new TemperatureMetrics(PickCpu(sensors), sensors, note);
            }
            catch (Exception ex)
            {
                _failure = $"Датчики температури недоступні: {ex.Message}";
                return new TemperatureMetrics(null, empty, _failure);
            }
        }
    }

    /// <summary>Apple Silicon: «PMU tdie*» — температура кристала; запасні варіанти — MTR-датчики кластерів.</summary>
    private static double? PickCpu(List<TemperatureSensor> sensors)
    {
        foreach (var key in new[] { "tdie", "MTR Temp", "CPU" })
        {
            var match = sensors.Where(s => s.Name.Contains(key, StringComparison.OrdinalIgnoreCase)).ToList();
            if (match.Count > 0) return match.Max(s => s.Celsius);
        }
        return null;
    }
}
