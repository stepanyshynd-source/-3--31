using SystemMonitor.Core.Models;

namespace SystemMonitor.Core.Services.Platforms;

/// <summary>Linux: датчики з /sys/class/hwmon та /sys/class/thermal (root не потрібен).</summary>
internal sealed class LinuxTemperatureService : ITemperatureService
{
    public TemperatureMetrics Read()
    {
        var sensors = new List<TemperatureSensor>();

        try { ReadHwmon(sensors); } catch { /* ігноруємо — спробуємо thermal_zone */ }
        if (sensors.Count == 0)
        {
            try { ReadThermalZones(sensors); } catch { /* немає доступу */ }
        }

        string? note = sensors.Count == 0
            ? "Датчики температури недоступні (немає /sys/class/hwmon або thermal_zone)."
            : null;

        return new TemperatureMetrics(PickCpu(sensors), sensors, note);
    }

    private static void ReadHwmon(List<TemperatureSensor> sensors)
    {
        const string root = "/sys/class/hwmon";
        if (!Directory.Exists(root)) return;

        foreach (var dir in Directory.EnumerateDirectories(root))
        {
            string chip = SysFs.Text(Path.Combine(dir, "name")) ?? Path.GetFileName(dir);

            foreach (var file in Directory.EnumerateFiles(dir, "temp*_input"))
            {
                string index = Path.GetFileName(file).Replace("_input", "");
                string label = SysFs.Text(Path.Combine(dir, index + "_label")) ?? index;

                if (SysFs.Number(file) is { } milli && milli / 1000.0 is > -50 and < 150)
                    sensors.Add(new TemperatureSensor($"{chip} · {label}", milli / 1000.0));
            }
        }
    }

    private static void ReadThermalZones(List<TemperatureSensor> sensors)
    {
        const string root = "/sys/class/thermal";
        if (!Directory.Exists(root)) return;

        foreach (var dir in Directory.EnumerateDirectories(root, "thermal_zone*"))
        {
            string type = SysFs.Text(Path.Combine(dir, "type")) ?? "zone";
            if (SysFs.Number(Path.Combine(dir, "temp")) is { } milli && milli / 1000.0 is > -50 and < 150)
                sensors.Add(new TemperatureSensor($"{type} · {Path.GetFileName(dir)}", milli / 1000.0));
        }
    }

    /// <summary>Температура CPU: за пріоритетом драйверів (Intel/AMD → ARM → ACPI).</summary>
    private static double? PickCpu(List<TemperatureSensor> sensors)
    {
        var groups = new[]
        {
            new[] { "coretemp", "k10temp", "zenpower" },
            new[] { "cpu_thermal", "cpu-thermal", "x86_pkg_temp" },
            new[] { "acpitz" }
        };

        foreach (var group in groups)
        {
            var match = sensors
                .Where(s => group.Any(g => s.Name.StartsWith(g, StringComparison.OrdinalIgnoreCase)))
                .ToList();
            if (match.Count == 0) continue;

            var preferred = match
                .Where(s => s.Name.Contains("Package") || s.Name.Contains("Tctl") || s.Name.Contains("Tdie"))
                .ToList();

            return (preferred.Count > 0 ? preferred : match).Max(s => s.Celsius);
        }
        return null;
    }
}
