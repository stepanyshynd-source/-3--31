using System.Globalization;
using SystemMonitor.Core.Models;

namespace SystemMonitor.Core.Services.Platforms;

/// <summary>
/// Windows: теплові зони ACPI через WMI (MSAcpi_ThermalZoneTemperature). Часто потребує прав
/// адміністратора й доступна не на всіх ПК. Повні датчики дає лише драйвер (LibreHardwareMonitor).
/// Виклик PowerShell повільний, тому результат кешується.
/// </summary>
internal sealed class WindowsTemperatureService : ITemperatureService
{
    private static readonly TimeSpan CacheTime = TimeSpan.FromSeconds(5);

    private TemperatureMetrics? _cached;
    private DateTime _cachedAt = DateTime.MinValue;

    public TemperatureMetrics Read()
    {
        if (_cached is not null && DateTime.UtcNow - _cachedAt < CacheTime) return _cached;

        var sensors = new List<TemperatureSensor>();

        const string script =
            "Get-CimInstance -Namespace root/WMI -ClassName MSAcpi_ThermalZoneTemperature -ErrorAction SilentlyContinue | " +
            "ForEach-Object { \"$($_.InstanceName);$($_.CurrentTemperature)\" }";

        var run = ProcessRunner.Run("powershell.exe", new[] { "-NoProfile", "-NonInteractive", "-Command", script }, 8000);
        if (run is not null)
        {
            foreach (var line in run.Value.Output.Split('\n', StringSplitOptions.RemoveEmptyEntries))
            {
                var parts = line.Trim().Split(';');
                if (parts.Length == 2 &&
                    double.TryParse(parts[1], NumberStyles.Float, CultureInfo.InvariantCulture, out var tenthsKelvin))
                {
                    double celsius = tenthsKelvin / 10.0 - 273.15;
                    if (celsius is > -50 and < 150)
                        sensors.Add(new TemperatureSensor($"ACPI · {parts[0]}", celsius));
                }
            }
        }

        string? note = sensors.Count == 0
            ? "Windows не віддає температури без драйвера датчиків: потрібні права адміністратора " +
              "або бібліотека LibreHardwareMonitor."
            : null;

        _cached = new TemperatureMetrics(sensors.Count > 0 ? sensors.Max(s => s.Celsius) : null, sensors, note);
        _cachedAt = DateTime.UtcNow;
        return _cached;
    }
}
