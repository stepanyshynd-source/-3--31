using System.Runtime.InteropServices;
using System.Text.Json;
using SystemMonitor.Core.Models;

namespace SystemMonitor.Core.Services.Platforms;

/// <summary>
/// Стан накопичувачів. Спершу smartctl (повні дані S.M.A.R.T.); якщо його немає або немає прав —
/// запасний варіант засобами ОС: модель, серійний номер, підсумковий статус, за можливості температура.
/// </summary>
internal sealed class DiskHealthService : IDiskHealthService
{
    private readonly ITemperatureService? _temperature;

    public DiskHealthService(ITemperatureService? temperature = null) => _temperature = temperature;

    public IReadOnlyList<DiskHealthInfo> ReadAll()
    {
        var disks = SmartctlReader.ReadAll(out var smartNote);
        if (disks.Count > 0) return disks;

        List<DiskHealthInfo> fallback = OperatingSystem.IsMacOS() ? MacFallback()
                                      : OperatingSystem.IsWindows() ? WindowsFallback()
                                      : OperatingSystem.IsLinux() ? LinuxFallback()
                                      : new List<DiskHealthInfo>();

        string hint = BuildHint(smartNote);
        return fallback.Select(d => d with { Note = hint }).ToList();
    }

    private static string BuildHint(string? smartNote)
    {
        if (SmartctlReader.FindExecutable() is null)
        {
            return "Розширені дані S.M.A.R.T. (години роботи, кількість вмикань, знос) потребують smartmontools: " +
                   "macOS — brew install smartmontools; Linux — sudo apt install smartmontools; " +
                   "Windows — winget install smartmontools. Для доступу до дисків запустіть застосунок з правами " +
                   "адміністратора (sudo).";
        }

        string hint = $"smartctl не зміг прочитати диски ({smartNote ?? "невідома причина"}). " +
                      "Спробуйте запустити застосунок з правами адміністратора (sudo).";

        if (OperatingSystem.IsMacOS() && RuntimeInformation.OSArchitecture == Architecture.Arm64)
            hint += " На Apple Silicon внутрішній SSD може не віддавати S.M.A.R.T. стороннім утилітам.";

        return hint;
    }

    // ===================== macOS =====================
    private List<DiskHealthInfo> MacFallback()
    {
        var result = new List<DiskHealthInfo>();

        foreach (var (dataType, iface) in new[] { ("SPNVMeDataType", "NVMe"), ("SPSerialATADataType", "SATA") })
        {
            var run = ProcessRunner.Run("/usr/sbin/system_profiler", new[] { dataType, "-json" }, 20000);
            if (run is null) continue;

            try
            {
                using var doc = JsonDocument.Parse(run.Value.Output);
                WalkProfiler(doc.RootElement, iface, result);
            }
            catch
            {
                // непередбачений формат — пропускаємо
            }
        }
        return result;
    }

    /// <summary>Рекурсивно шукає у JSON system_profiler об'єкти-накопичувачі (структура різниться між Mac).</summary>
    private void WalkProfiler(JsonElement element, string iface, List<DiskHealthInfo> result)
    {
        if (element.ValueKind == JsonValueKind.Array)
        {
            foreach (var item in element.EnumerateArray()) WalkProfiler(item, iface, result);
            return;
        }
        if (element.ValueKind != JsonValueKind.Object) return;

        if (element.TryGetProperty("device_model", out _) || element.TryGetProperty("smart_status", out _))
        {
            string smart = GetString(element, "smart_status") ?? "";
            var status = smart switch
            {
                "Verified" => DiskHealthStatus.Good,
                "Failing" => DiskHealthStatus.Bad,
                _ => DiskHealthStatus.Unknown
            };

            result.Add(new DiskHealthInfo(
                Device: "/dev/" + (GetString(element, "bsd_name") ?? "disk"),
                Model: GetString(element, "device_model") ?? GetString(element, "_name") ?? "Накопичувач",
                Serial: GetString(element, "device_serial"),
                Firmware: GetString(element, "device_revision"),
                Interface: iface,
                MediaType: "SSD",
                SizeBytes: element.TryGetProperty("size_in_bytes", out var size) && size.TryGetInt64(out var bytes) ? bytes : 0,
                Status: status,
                TemperatureC: iface == "NVMe" ? NandTemperature() : null,
                PowerOnHours: null, PowerCycles: null, UnsafeShutdowns: null,
                PercentUsed: null, TotalBytesRead: null, TotalBytesWritten: null,
                Attributes: Array.Empty<SmartAttribute>(),
                Source: "system_profiler",
                Note: null));
        }

        foreach (var property in element.EnumerateObject())
            WalkProfiler(property.Value, iface, result);
    }

    /// <summary>Температура SSD Apple Silicon — датчик «NAND» з IOHID.</summary>
    private double? NandTemperature()
    {
        try
        {
            var nand = _temperature?.Read().Sensors
                .Where(s => s.Name.Contains("NAND", StringComparison.OrdinalIgnoreCase))
                .Select(s => s.Celsius)
                .ToList();
            return nand is { Count: > 0 } ? nand.Max() : null;
        }
        catch
        {
            return null;
        }
    }

    // ===================== Windows =====================
    private static List<DiskHealthInfo> WindowsFallback()
    {
        var result = new List<DiskHealthInfo>();

        const string script =
            "Get-PhysicalDisk | ForEach-Object { " +
            "$r = $_ | Get-StorageReliabilityCounter -ErrorAction SilentlyContinue; " +
            "[pscustomobject]@{ Model=$_.FriendlyName; Serial=$_.SerialNumber; Health=[string]$_.HealthStatus; " +
            "Bus=[string]$_.BusType; Media=[string]$_.MediaType; Size=$_.Size; Temp=$r.Temperature; " +
            "Hours=$r.PowerOnHours; Wear=$r.Wear; StartStop=$r.StartStopCycleCount } } | ConvertTo-Json -Compress";

        var run = ProcessRunner.Run("powershell.exe", new[] { "-NoProfile", "-NonInteractive", "-Command", script }, 20000);
        if (run is null || string.IsNullOrWhiteSpace(run.Value.Output)) return result;

        try
        {
            using var doc = JsonDocument.Parse(run.Value.Output);
            var items = doc.RootElement.ValueKind == JsonValueKind.Array
                ? doc.RootElement.EnumerateArray().ToList()
                : new List<JsonElement> { doc.RootElement };

            foreach (var d in items)
            {
                string health = GetString(d, "Health") ?? "";
                var status = health switch
                {
                    "Healthy" => DiskHealthStatus.Good,
                    "Warning" => DiskHealthStatus.Caution,
                    "Unhealthy" => DiskHealthStatus.Bad,
                    _ => DiskHealthStatus.Unknown
                };

                result.Add(new DiskHealthInfo(
                    Device: "PhysicalDisk",
                    Model: GetString(d, "Model") ?? "Накопичувач",
                    Serial: GetString(d, "Serial")?.Trim(),
                    Firmware: null,
                    Interface: GetString(d, "Bus"),
                    MediaType: GetString(d, "Media") is { } m && m != "Unspecified" ? m : null,
                    SizeBytes: GetLong(d, "Size") ?? 0,
                    Status: status,
                    TemperatureC: GetLong(d, "Temp"),
                    PowerOnHours: GetLong(d, "Hours"),
                    PowerCycles: GetLong(d, "StartStop"),
                    UnsafeShutdowns: null,
                    PercentUsed: GetLong(d, "Wear"),
                    TotalBytesRead: null, TotalBytesWritten: null,
                    Attributes: Array.Empty<SmartAttribute>(),
                    Source: "Windows Storage",
                    Note: null));
            }
        }
        catch
        {
            // непередбачений формат
        }
        return result;
    }

    // ===================== Linux =====================
    private static List<DiskHealthInfo> LinuxFallback()
    {
        var result = new List<DiskHealthInfo>();
        try
        {
            if (!Directory.Exists("/sys/block")) return result;

            foreach (var dir in Directory.EnumerateDirectories("/sys/block"))
            {
                string name = Path.GetFileName(dir);
                if (new[] { "loop", "ram", "dm-", "zram", "sr", "md" }.Any(name.StartsWith)) continue;

                string? model = SysFs.Text(Path.Combine(dir, "device", "model"));
                if (model is null) continue; // віртуальний пристрій

                bool nvme = name.StartsWith("nvme");
                bool rotational = SysFs.Text(Path.Combine(dir, "queue", "rotational")) == "1";

                result.Add(new DiskHealthInfo(
                    Device: "/dev/" + name,
                    Model: model,
                    Serial: SysFs.Text(Path.Combine(dir, "device", "serial")),
                    Firmware: SysFs.Text(Path.Combine(dir, "device", nvme ? "firmware_rev" : "rev")),
                    Interface: nvme ? "NVMe" : name.StartsWith("mmcblk") ? "eMMC/SD" : "SATA/USB",
                    MediaType: rotational ? "HDD" : "SSD",
                    SizeBytes: (long)((SysFs.Number(Path.Combine(dir, "size")) ?? 0) * 512),
                    Status: DiskHealthStatus.Unknown,
                    TemperatureC: LinuxDiskTemperature(dir),
                    PowerOnHours: null, PowerCycles: null, UnsafeShutdowns: null,
                    PercentUsed: null, TotalBytesRead: null, TotalBytesWritten: null,
                    Attributes: Array.Empty<SmartAttribute>(),
                    Source: "sysfs",
                    Note: null));
            }
        }
        catch
        {
            // немає доступу до /sys
        }
        return result;
    }

    /// <summary>Температура NVMe (hwmon) або SATA-диска (модуль ядра drivetemp), якщо є.</summary>
    private static double? LinuxDiskTemperature(string blockDir)
    {
        try
        {
            string device = Path.Combine(blockDir, "device");
            var candidates = new List<string>();

            if (Directory.Exists(device))
            {
                candidates.AddRange(Directory.EnumerateDirectories(device, "hwmon*"));
                string nested = Path.Combine(device, "hwmon");
                if (Directory.Exists(nested)) candidates.AddRange(Directory.EnumerateDirectories(nested));
            }

            foreach (var hwmon in candidates)
                if (SysFs.Number(Path.Combine(hwmon, "temp1_input")) is { } milli) return milli / 1000.0;
        }
        catch
        {
            // ігноруємо
        }
        return null;
    }

    // ---------- JSON ----------
    private static string? GetString(JsonElement e, string name) =>
        e.ValueKind == JsonValueKind.Object && e.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.String
            ? v.GetString()
            : null;

    private static long? GetLong(JsonElement e, string name) =>
        e.ValueKind == JsonValueKind.Object && e.TryGetProperty(name, out var v) &&
        v.ValueKind == JsonValueKind.Number && v.TryGetInt64(out var l) ? l : null;
}
