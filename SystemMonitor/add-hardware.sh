#!/usr/bin/env bash
# Запускати з папки SystemMonitor (де SystemMonitor.sln):  bash add-hardware.sh
# Додає вкладки: «Температура», «Батарея», «Стан дисків» (S.M.A.R.T., як у CrystalDiskInfo).
set -e
[ -f SystemMonitor.sln ] || { echo "Помилка: запустіть у папці SystemMonitor (де є SystemMonitor.sln)."; exit 1; }
CORE=src/SystemMonitor.Core
APP=src/SystemMonitor.App
[ -f $CORE/Services/SystemMonitorServiceBase.cs ] || { echo "Спершу виконайте add-features.sh"; exit 1; }

mkdir -p $CORE/Services/Platforms

# =================== CORE: моделі ===================
cat > $CORE/Models/TemperatureMetrics.cs <<'EOF'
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
EOF

cat > $CORE/Models/BatteryMetrics.cs <<'EOF'
namespace SystemMonitor.Core.Models;

public enum BatteryState { Unknown, NoBattery, Charging, Discharging, Full, PluggedIn }

/// <summary>Знімок стану батареї.</summary>
public sealed record BatteryMetrics(
    bool IsPresent,
    double? Percent,
    BatteryState State,
    TimeSpan? TimeRemaining,
    int? CycleCount,
    double? DesignCapacity,
    double? FullChargeCapacity,
    double? TemperatureC,
    double? VoltageV,
    string CapacityUnit = "мА·год",
    string? Note = null)
{
    /// <summary>Здоров'я батареї: поточна максимальна ємність відносно паспортної.</summary>
    public double? HealthPercent =>
        DesignCapacity is > 0 && FullChargeCapacity is not null
            ? Math.Clamp(FullChargeCapacity.Value / DesignCapacity.Value * 100.0, 0, 100)
            : null;

    public static BatteryMetrics None { get; } =
        new(false, null, BatteryState.NoBattery, null, null, null, null, null, null);
}
EOF

cat > $CORE/Models/DiskHealthInfo.cs <<'EOF'
namespace SystemMonitor.Core.Models;

public enum DiskHealthStatus { Unknown, Good, Caution, Bad }

/// <summary>Один рядок таблиці атрибутів S.M.A.R.T. (ATA).</summary>
public sealed record SmartAttribute(int Id, string Name, int? Value, int? Worst, int? Threshold, string Raw);

/// <summary>Стан одного накопичувача (аналог вікна CrystalDiskInfo).</summary>
public sealed record DiskHealthInfo(
    string Device,
    string Model,
    string? Serial,
    string? Firmware,
    string? Interface,
    string? MediaType,
    long SizeBytes,
    DiskHealthStatus Status,
    double? TemperatureC,
    long? PowerOnHours,
    long? PowerCycles,
    long? UnsafeShutdowns,
    double? PercentUsed,
    long? TotalBytesRead,
    long? TotalBytesWritten,
    IReadOnlyList<SmartAttribute> Attributes,
    string Source,
    string? Note);
EOF

# =================== CORE: інтерфейси ===================
cat > $CORE/Services/IHardwareServices.cs <<'EOF'
using SystemMonitor.Core.Models;

namespace SystemMonitor.Core.Services;

/// <summary>Температурні датчики системи.</summary>
public interface ITemperatureService
{
    TemperatureMetrics Read();
}

/// <summary>Стан батареї.</summary>
public interface IBatteryService
{
    BatteryMetrics Read();
}

/// <summary>Стан накопичувачів (S.M.A.R.T.). Виклик важкий — виконувати поза UI-потоком.</summary>
public interface IDiskHealthService
{
    IReadOnlyList<DiskHealthInfo> ReadAll();
}
EOF

cat > $CORE/Services/HardwareServiceFactory.cs <<'EOF'
using SystemMonitor.Core.Services.Platforms;

namespace SystemMonitor.Core.Services;

/// <summary>Обирає реалізації апаратних сервісів залежно від ОС.</summary>
public static class HardwareServiceFactory
{
    public static ITemperatureService CreateTemperature()
    {
        if (OperatingSystem.IsMacOS())   return new MacOsTemperatureService();
        if (OperatingSystem.IsLinux())   return new LinuxTemperatureService();
        if (OperatingSystem.IsWindows()) return new WindowsTemperatureService();
        throw new PlatformNotSupportedException("Ця операційна система не підтримується.");
    }

    public static IBatteryService CreateBattery()
    {
        if (OperatingSystem.IsMacOS())   return new MacOsBatteryService();
        if (OperatingSystem.IsLinux())   return new LinuxBatteryService();
        if (OperatingSystem.IsWindows()) return new WindowsBatteryService();
        throw new PlatformNotSupportedException("Ця операційна система не підтримується.");
    }

    public static IDiskHealthService CreateDiskHealth(ITemperatureService? temperature = null) =>
        new DiskHealthService(temperature);
}
EOF

# =================== CORE: допоміжні класи ===================
cat > $CORE/Services/Platforms/ProcessRunner.cs <<'EOF'
using System.Diagnostics;

namespace SystemMonitor.Core.Services.Platforms;

internal readonly record struct RunResult(int ExitCode, string Output);

/// <summary>Запускає зовнішню утиліту з тайм-аутом і повертає її вивід (stdout).</summary>
internal static class ProcessRunner
{
    public static RunResult? Run(string file, IEnumerable<string> args, int timeoutMs = 5000)
    {
        try
        {
            var info = new ProcessStartInfo(file)
            {
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                UseShellExecute = false,
                CreateNoWindow = true
            };
            foreach (var arg in args) info.ArgumentList.Add(arg);

            using var process = Process.Start(info);
            if (process is null) return null;

            // Читаємо обидва потоки асинхронно, щоб утиліта не зависла на повному буфері.
            var stdout = process.StandardOutput.ReadToEndAsync();
            var stderr = process.StandardError.ReadToEndAsync();

            if (!process.WaitForExit(timeoutMs))
            {
                try { process.Kill(true); } catch { /* вже завершився */ }
                return null;
            }

            process.WaitForExit(); // дочекатися завершення читання потоків
            return new RunResult(process.ExitCode, stdout.Result);
        }
        catch
        {
            return null; // утиліти немає або немає прав на запуск
        }
    }
}
EOF

cat > $CORE/Services/Platforms/SysFs.cs <<'EOF'
using System.Globalization;

namespace SystemMonitor.Core.Services.Platforms;

/// <summary>Читання значень із псевдофайлів Linux (/sys).</summary>
internal static class SysFs
{
    public static string? Text(string path)
    {
        try { return File.ReadAllText(path).Trim(); }
        catch { return null; }
    }

    public static double? Number(string path) =>
        double.TryParse(Text(path), NumberStyles.Float, CultureInfo.InvariantCulture, out var value) ? value : null;
}
EOF

# =================== CORE: температура ===================
cat > $CORE/Services/Platforms/LinuxTemperatureService.cs <<'EOF'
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
EOF

cat > $CORE/Services/Platforms/MacHidTemperatureReader.cs <<'EOF'
using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using System.Text;

namespace SystemMonitor.Core.Services.Platforms;

/// <summary>
/// Читання температурних датчиків macOS (Apple Silicon та Intel) через IOHIDEventSystem —
/// той самий механізм, що використовують утиліти на кшталт Stats. Права root не потрібні.
/// Увага: це непублічний API Apple, тому на новіших версіях macOS він може змінитись.
/// </summary>
[SupportedOSPlatform("macos")]
internal sealed class MacHidTemperatureReader : IDisposable
{
    private const string CoreFoundation = "/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation";
    private const string IOKit = "/System/Library/Frameworks/IOKit.framework/IOKit";

    private const uint Utf8 = 0x08000100;          // kCFStringEncodingUTF8
    private const int NumberSInt32 = 3;            // kCFNumberSInt32Type
    private const long TemperatureEventType = 15;  // kIOHIDEventTypeTemperature
    private const int TemperatureField = 15 << 16; // IOHIDEventFieldBase(type)

    private IntPtr _client;
    private IntPtr _services;

    public MacHidTemperatureReader()
    {
        IntPtr cf = NativeLibrary.Load(CoreFoundation);
        IntPtr keyCallbacks = NativeLibrary.GetExport(cf, "kCFTypeDictionaryKeyCallBacks");
        IntPtr valueCallbacks = NativeLibrary.GetExport(cf, "kCFTypeDictionaryValueCallBacks");

        // Фільтр: датчики виробника (usage page 0xff00), usage 5 = температура
        IntPtr keyPage = CreateString("PrimaryUsagePage");
        IntPtr keyUsage = CreateString("PrimaryUsage");
        IntPtr valPage = CreateNumber(0xff00);
        IntPtr valUsage = CreateNumber(5);

        IntPtr matching = CFDictionaryCreate(
            IntPtr.Zero,
            new[] { keyPage, keyUsage },
            new[] { valPage, valUsage },
            2, keyCallbacks, valueCallbacks);

        _client = IOHIDEventSystemClientCreate(IntPtr.Zero);
        if (_client == IntPtr.Zero) throw new InvalidOperationException("IOHIDEventSystemClientCreate failed.");

        IOHIDEventSystemClientSetMatching(_client, matching);
        _services = IOHIDEventSystemClientCopyServices(_client);

        foreach (var obj in new[] { matching, keyPage, keyUsage, valPage, valUsage })
            if (obj != IntPtr.Zero) CFRelease(obj);
    }

    /// <summary>Повертає (назва, °C) усіх доступних датчиків.</summary>
    public List<(string Name, double Celsius)> Read()
    {
        var result = new List<(string, double)>();
        if (_services == IntPtr.Zero) return result;

        nint count = CFArrayGetCount(_services);
        for (nint i = 0; i < count; i++)
        {
            IntPtr service = CFArrayGetValueAtIndex(_services, i);
            IntPtr evt = IOHIDServiceClientCopyEvent(service, TemperatureEventType, 0, 0);
            if (evt == IntPtr.Zero) continue;

            double value = IOHIDEventGetFloatValue(evt, TemperatureField);
            CFRelease(evt);

            if (value is > 0 and < 150)
                result.Add((ProductName(service) ?? $"Sensor {i}", value));
        }
        return result;
    }

    private static string? ProductName(IntPtr service)
    {
        IntPtr key = CreateString("Product");
        IntPtr value = IOHIDServiceClientCopyProperty(service, key);
        CFRelease(key);
        if (value == IntPtr.Zero) return null;

        try
        {
            if (CFGetTypeID(value) != CFStringGetTypeID()) return null;

            var buffer = new byte[256];
            if (!CFStringGetCString(value, buffer, buffer.Length, Utf8)) return null;

            int length = Array.IndexOf(buffer, (byte)0);
            return Encoding.UTF8.GetString(buffer, 0, length < 0 ? buffer.Length : length);
        }
        finally
        {
            CFRelease(value);
        }
    }

    private static IntPtr CreateString(string text) => CFStringCreateWithCString(IntPtr.Zero, text, Utf8);

    private static IntPtr CreateNumber(int number) => CFNumberCreate(IntPtr.Zero, NumberSInt32, ref number);

    public void Dispose()
    {
        if (_services != IntPtr.Zero) { CFRelease(_services); _services = IntPtr.Zero; }
        if (_client != IntPtr.Zero) { CFRelease(_client); _client = IntPtr.Zero; }
    }

    // ---------- CoreFoundation ----------
    [DllImport(CoreFoundation)]
    private static extern IntPtr CFStringCreateWithCString(
        IntPtr allocator, [MarshalAs(UnmanagedType.LPUTF8Str)] string text, uint encoding);

    [DllImport(CoreFoundation)]
    private static extern IntPtr CFNumberCreate(IntPtr allocator, int type, ref int value);

    [DllImport(CoreFoundation)]
    private static extern IntPtr CFDictionaryCreate(
        IntPtr allocator, IntPtr[] keys, IntPtr[] values, nint count, IntPtr keyCallbacks, IntPtr valueCallbacks);

    [DllImport(CoreFoundation)] private static extern nint CFArrayGetCount(IntPtr array);
    [DllImport(CoreFoundation)] private static extern IntPtr CFArrayGetValueAtIndex(IntPtr array, nint index);
    [DllImport(CoreFoundation)] private static extern void CFRelease(IntPtr obj);
    [DllImport(CoreFoundation)] private static extern nint CFGetTypeID(IntPtr obj);
    [DllImport(CoreFoundation)] private static extern nint CFStringGetTypeID();

    [DllImport(CoreFoundation)]
    [return: MarshalAs(UnmanagedType.U1)]
    private static extern bool CFStringGetCString(IntPtr str, byte[] buffer, nint bufferSize, uint encoding);

    // ---------- IOKit (HID event system) ----------
    [DllImport(IOKit)] private static extern IntPtr IOHIDEventSystemClientCreate(IntPtr allocator);
    [DllImport(IOKit)] private static extern int IOHIDEventSystemClientSetMatching(IntPtr client, IntPtr matching);
    [DllImport(IOKit)] private static extern IntPtr IOHIDEventSystemClientCopyServices(IntPtr client);
    [DllImport(IOKit)] private static extern IntPtr IOHIDServiceClientCopyProperty(IntPtr service, IntPtr key);
    [DllImport(IOKit)] private static extern IntPtr IOHIDServiceClientCopyEvent(IntPtr service, long type, int options, long timestamp);
    [DllImport(IOKit)] private static extern double IOHIDEventGetFloatValue(IntPtr evt, int field);
}
EOF

cat > $CORE/Services/Platforms/MacOsTemperatureService.cs <<'EOF'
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
EOF

cat > $CORE/Services/Platforms/WindowsTemperatureService.cs <<'EOF'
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
EOF

# =================== CORE: батарея ===================
cat > $CORE/Services/Platforms/MacOsBatteryService.cs <<'EOF'
using System.Globalization;
using System.Text.RegularExpressions;
using SystemMonitor.Core.Models;

namespace SystemMonitor.Core.Services.Platforms;

/// <summary>macOS: стан батареї з реєстру IOKit (ioreg -rn AppleSmartBattery). Права root не потрібні.</summary>
internal sealed class MacOsBatteryService : IBatteryService
{
    private static readonly Regex Line = new(
        @"^[\s|]*""(?<k>[^""]+)""\s*=\s*(?<v>.+?)\s*$",
        RegexOptions.Multiline | RegexOptions.Compiled);

    public BatteryMetrics Read()
    {
        var run = ProcessRunner.Run("/usr/sbin/ioreg", new[] { "-rn", "AppleSmartBattery", "-w0" });
        if (run is null || string.IsNullOrWhiteSpace(run.Value.Output)) return BatteryMetrics.None;

        return Build(Parse(run.Value.Output));
    }

    /// <summary>Розбирає рядки виду "Key" = value у словник.</summary>
    internal static Dictionary<string, string> Parse(string text)
    {
        var result = new Dictionary<string, string>();
        foreach (Match match in Line.Matches(text))
            result.TryAdd(match.Groups["k"].Value, match.Groups["v"].Value);
        return result;
    }

    internal static BatteryMetrics Build(Dictionary<string, string> p)
    {
        double? N(string key) =>
            p.TryGetValue(key, out var v) &&
            double.TryParse(v, NumberStyles.Float, CultureInfo.InvariantCulture, out var d) ? d : null;

        bool Yes(string key) => p.TryGetValue(key, out var v) && v == "Yes";

        if (!p.ContainsKey("CurrentCapacity") && !p.ContainsKey("CycleCount")) return BatteryMetrics.None;
        if (p.TryGetValue("BatteryInstalled", out var installed) && installed == "No") return BatteryMetrics.None;

        // Apple Silicon: CurrentCapacity вже у відсотках (MaxCapacity = 100); Intel: у мА·год.
        double? current = N("CurrentCapacity"), max = N("MaxCapacity");
        double? percent = current is null ? null : (max is > 100 ? current / max * 100.0 : current);

        var state = Yes("FullyCharged") ? BatteryState.Full
                  : Yes("IsCharging") ? BatteryState.Charging
                  : Yes("ExternalConnected") ? BatteryState.PluggedIn
                  : BatteryState.Discharging;

        double? minutes = state == BatteryState.Charging ? N("AvgTimeToFull")
                        : state == BatteryState.Discharging ? (N("TimeRemaining") ?? N("AvgTimeToEmpty"))
                        : null;
        TimeSpan? remaining = minutes is > 0 and < 65535 ? TimeSpan.FromMinutes(minutes.Value) : null;

        // Максимальна ємність, як у «Налаштуваннях системи»
        double? full = N("NominalChargeCapacity") ?? N("AppleRawMaxCapacity") ?? (max is > 100 ? max : null);

        return new BatteryMetrics(
            IsPresent: true,
            Percent: percent,
            State: state,
            TimeRemaining: remaining,
            CycleCount: N("CycleCount") is { } c ? (int)c : null,
            DesignCapacity: N("DesignCapacity"),
            FullChargeCapacity: full,
            TemperatureC: N("Temperature") is { } t ? t / 100.0 : null, // сотих долі °C
            VoltageV: N("Voltage") is { } v2 ? v2 / 1000.0 : null);     // мВ → В
    }
}
EOF

cat > $CORE/Services/Platforms/LinuxBatteryService.cs <<'EOF'
using SystemMonitor.Core.Models;

namespace SystemMonitor.Core.Services.Platforms;

/// <summary>Linux: батарея з /sys/class/power_supply/BAT*.</summary>
internal sealed class LinuxBatteryService : IBatteryService
{
    public BatteryMetrics Read()
    {
        try
        {
            const string root = "/sys/class/power_supply";
            if (!Directory.Exists(root)) return BatteryMetrics.None;

            foreach (var dir in Directory.EnumerateDirectories(root))
            {
                if (SysFs.Text(Path.Combine(dir, "type")) != "Battery") continue;
                if (SysFs.Text(Path.Combine(dir, "scope")) == "Device") continue; // батареї периферії (миша тощо)

                return Read(dir);
            }
        }
        catch
        {
            // немає доступу
        }
        return BatteryMetrics.None;
    }

    private static BatteryMetrics Read(string dir)
    {
        double? Num(string name) => SysFs.Number(Path.Combine(dir, name));

        // Ємність може бути в мкА·год (charge_*) або мкВт·год (energy_*)
        bool byCharge = Num("charge_full_design") is not null;
        string prefix = byCharge ? "charge" : "energy";
        double? design = Num($"{prefix}_full_design") / 1000.0;
        double? full = Num($"{prefix}_full") / 1000.0;
        double? now = Num($"{prefix}_now");
        double? rate = Math.Abs(Num(byCharge ? "current_now" : "power_now") ?? 0);

        var state = (SysFs.Text(Path.Combine(dir, "status")) ?? "") switch
        {
            "Charging" => BatteryState.Charging,
            "Discharging" => BatteryState.Discharging,
            "Full" => BatteryState.Full,
            "Not charging" => BatteryState.PluggedIn,
            _ => BatteryState.Unknown
        };

        TimeSpan? remaining = null;
        if (rate > 0 && now is not null)
        {
            if (state == BatteryState.Discharging)
                remaining = TimeSpan.FromHours(now.Value / rate.Value);
            else if (state == BatteryState.Charging && Num($"{prefix}_full") is { } fullRaw)
                remaining = TimeSpan.FromHours(Math.Max(0, fullRaw - now.Value) / rate.Value);
        }

        return new BatteryMetrics(
            IsPresent: true,
            Percent: Num("capacity"),
            State: state,
            TimeRemaining: remaining,
            CycleCount: Num("cycle_count") is { } c ? (int)c : null,
            DesignCapacity: design,
            FullChargeCapacity: full,
            TemperatureC: Num("temp") / 10.0,
            VoltageV: Num("voltage_now") / 1_000_000.0,
            CapacityUnit: byCharge ? "мА·год" : "мВт·год");
    }
}
EOF

cat > $CORE/Services/Platforms/WindowsBatteryService.cs <<'EOF'
using System.Globalization;
using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using SystemMonitor.Core.Models;

namespace SystemMonitor.Core.Services.Platforms;

/// <summary>
/// Windows: відсоток і стан живлення через GetSystemPowerStatus (швидко),
/// ємність і цикли через WMI/PowerShell (повільно → кешується на 10 хвилин; не всі ноутбуки їх віддають).
/// </summary>
[SupportedOSPlatform("windows")]
internal sealed class WindowsBatteryService : IBatteryService
{
    private static readonly TimeSpan StaticCacheTime = TimeSpan.FromMinutes(10);

    private DateTime _staticAt = DateTime.MinValue;
    private (double? Design, double? Full, int? Cycles) _static;

    public BatteryMetrics Read()
    {
        if (!GetSystemPowerStatus(out var s)) return BatteryMetrics.None;
        if ((s.BatteryFlag & 128) != 0) return BatteryMetrics.None; // батареї немає

        double? percent = s.BatteryLifePercent <= 100 ? s.BatteryLifePercent : null;
        bool charging = (s.BatteryFlag & 8) != 0;
        bool ac = s.AcLineStatus == 1;

        var state = charging ? BatteryState.Charging
                  : ac && percent >= 100 ? BatteryState.Full
                  : ac ? BatteryState.PluggedIn
                  : BatteryState.Discharging;

        TimeSpan? remaining = state == BatteryState.Discharging && s.BatteryLifeTime != 0xFFFFFFFF
            ? TimeSpan.FromSeconds(s.BatteryLifeTime)
            : null;

        RefreshStaticInfo();

        return new BatteryMetrics(
            IsPresent: true,
            Percent: percent,
            State: state,
            TimeRemaining: remaining,
            CycleCount: _static.Cycles,
            DesignCapacity: _static.Design,
            FullChargeCapacity: _static.Full,
            TemperatureC: null,
            VoltageV: null,
            CapacityUnit: "мВт·год");
    }

    private void RefreshStaticInfo()
    {
        if (DateTime.UtcNow - _staticAt < StaticCacheTime) return;
        _staticAt = DateTime.UtcNow;

        const string script =
            "$d=(Get-CimInstance -Namespace root/WMI -ClassName BatteryStaticData -ErrorAction SilentlyContinue | Select-Object -First 1).DesignedCapacity;" +
            "$f=(Get-CimInstance -Namespace root/WMI -ClassName BatteryFullChargedCapacity -ErrorAction SilentlyContinue | Select-Object -First 1).FullChargedCapacity;" +
            "$c=(Get-CimInstance -Namespace root/WMI -ClassName BatteryCycleCount -ErrorAction SilentlyContinue | Select-Object -First 1).CycleCount;" +
            "\"$d;$f;$c\"";

        var run = ProcessRunner.Run("powershell.exe", new[] { "-NoProfile", "-NonInteractive", "-Command", script }, 10000);
        if (run is null) return;

        var parts = run.Value.Output.Trim().Split(';');
        if (parts.Length != 3) return;

        double? Parse(string text) =>
            double.TryParse(text, NumberStyles.Float, CultureInfo.InvariantCulture, out var v) && v > 0 ? v : null;

        _static = (Parse(parts[0]), Parse(parts[1]), Parse(parts[2]) is { } c ? (int)c : null);
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct SystemPowerStatus
    {
        public byte AcLineStatus;
        public byte BatteryFlag;
        public byte BatteryLifePercent;
        public byte SystemStatusFlag;
        public uint BatteryLifeTime;
        public uint BatteryFullLifeTime;
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetSystemPowerStatus(out SystemPowerStatus status);
}
EOF

# =================== CORE: S.M.A.R.T. ===================
cat > $CORE/Services/Platforms/SmartctlReader.cs <<'EOF'
using System.Text.Json;
using SystemMonitor.Core.Models;

namespace SystemMonitor.Core.Services.Platforms;

/// <summary>
/// Читає S.M.A.R.T. через утиліту smartctl (smartmontools) у JSON-форматі —
/// єдиний кросплатформовий спосіб отримати повні дані (як у CrystalDiskInfo).
/// Зазвичай потребує прав адміністратора.
/// </summary>
internal static class SmartctlReader
{
    public static string? FindExecutable()
    {
        string exe = OperatingSystem.IsWindows() ? "smartctl.exe" : "smartctl";
        var candidates = new List<string>();

        // Програма, запущена з Finder/меню, має куцу змінну PATH — тому перевіряємо відомі місця.
        var path = Environment.GetEnvironmentVariable("PATH");
        if (path is not null)
            foreach (var dir in path.Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries))
                candidates.Add(Path.Combine(dir, exe));

        candidates.AddRange(new[]
        {
            "/opt/homebrew/bin/smartctl", "/opt/homebrew/sbin/smartctl",
            "/usr/local/bin/smartctl", "/usr/local/sbin/smartctl",
            "/usr/sbin/smartctl", "/usr/bin/smartctl",
            @"C:\Program Files\smartmontools\bin\smartctl.exe"
        });

        return candidates.FirstOrDefault(File.Exists);
    }

    /// <summary>Повертає всі диски, які вдалося прочитати; у note — причина, якщо жодного.</summary>
    public static List<DiskHealthInfo> ReadAll(out string? note)
    {
        note = null;
        var result = new List<DiskHealthInfo>();

        var exe = FindExecutable();
        if (exe is null)
        {
            note = "smartctl не знайдено";
            return result;
        }

        var scan = ProcessRunner.Run(exe, new[] { "--scan", "--json" }, 8000);
        if (scan is null)
        {
            note = "smartctl не відповів";
            return result;
        }

        var devices = new List<(string Name, string? Type)>();
        try
        {
            using var doc = JsonDocument.Parse(scan.Value.Output);
            if (doc.RootElement.TryGetProperty("devices", out var array))
                foreach (var d in array.EnumerateArray())
                    devices.Add((Str(d, "name") ?? "", Str(d, "type")));
        }
        catch
        {
            note = "некоректна відповідь smartctl --scan";
            return result;
        }

        var errors = new List<string>();
        foreach (var (name, type) in devices)
        {
            if (name.Length == 0) continue;

            var args = new List<string> { "-a", "--json" };
            if (type is not null) { args.Add("-d"); args.Add(type); }
            args.Add(name);

            // smartctl повертає ненульовий код навіть за успішного читання (бітова маска), тож дивимось на JSON
            var run = ProcessRunner.Run(exe, args, 20000);
            if (run is null) continue;

            var info = Parse(run.Value.Output, name, out var error);
            if (info is not null) result.Add(info);
            else if (error is not null) errors.Add(error);
        }

        if (result.Count == 0 && errors.Count > 0) note = errors[0];
        return result;
    }

    /// <summary>Розбирає JSON одного диска (вивід smartctl -a --json).</summary>
    internal static DiskHealthInfo? Parse(string json, string deviceName, out string? error)
    {
        error = null;

        JsonDocument doc;
        try { doc = JsonDocument.Parse(json); }
        catch
        {
            error = "Некоректна відповідь smartctl";
            return null;
        }

        using (doc)
        {
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return null;

            error = FirstError(root);

            string? model = Str(root, "model_name") ?? Str(root, "scsi_model_name") ?? Str(root, "product");
            if (model is null) return null;

            root.TryGetProperty("device", out var device);
            string? protocol = Str(device, "protocol");

            root.TryGetProperty("nvme_smart_health_information_log", out var nvme);
            bool isNvme = nvme.ValueKind == JsonValueKind.Object;

            // ---- Атрибути ATA ----
            var attributes = new List<SmartAttribute>();
            if (root.TryGetProperty("ata_smart_attributes", out var ata) &&
                ata.TryGetProperty("table", out var table) &&
                table.ValueKind == JsonValueKind.Array)
            {
                foreach (var a in table.EnumerateArray())
                {
                    int id = (int)(Num(a, "id") ?? 0);
                    a.TryGetProperty("raw", out var raw);
                    string rawText = Str(raw, "string") ?? Num(raw, "value")?.ToString() ?? "";

                    attributes.Add(new SmartAttribute(
                        id,
                        Str(a, "name") ?? $"Attribute {id}",
                        (int?)Num(a, "value"),
                        (int?)Num(a, "worst"),
                        (int?)Num(a, "thresh"),
                        rawText));
                }
            }

            // ---- Стан здоров'я ----
            bool? passed = Bool(root, "smart_status", "passed");
            bool bad = passed == false;
            bool caution = false;

            double? percentUsed = isNvme ? Num(nvme, "percentage_used") : null;
            if (isNvme)
            {
                long critical = Num(nvme, "critical_warning") ?? 0;
                long? spare = Num(nvme, "available_spare");
                long? spareThreshold = Num(nvme, "available_spare_threshold");

                if (critical != 0 || (spare is not null && spareThreshold is not null && spare < spareThreshold)) bad = true;
                if (percentUsed >= 80 || Num(nvme, "media_errors") > 0) caution = true;
            }

            foreach (var a in attributes)
            {
                // 5 — перепризначені сектори, 197 — очікують перепризначення, 198 — невиправні
                if (a.Id is 5 or 197 or 198 && long.TryParse(a.Raw.Split(' ')[0], out var rawValue) && rawValue > 0)
                    caution = true;
                if (a.Threshold is > 0 && a.Value is not null && a.Value <= a.Threshold) bad = true;
            }

            var status = bad ? DiskHealthStatus.Bad
                       : caution ? DiskHealthStatus.Caution
                       : passed == true ? DiskHealthStatus.Good
                       : DiskHealthStatus.Unknown;

            // ---- Тип носія ----
            long? rotation = Num(root, "rotation_rate");
            string? media = rotation switch
            {
                0 => "SSD",
                > 0 => $"HDD ({rotation} об/хв)",
                _ => isNvme ? "SSD" : null
            };

            const long NvmeUnitBytes = 512_000; // одиниця «data units» у NVMe

            return new DiskHealthInfo(
                Device: Str(device, "name") ?? deviceName,
                Model: model,
                Serial: Str(root, "serial_number"),
                Firmware: Str(root, "firmware_version"),
                Interface: protocol,
                MediaType: media,
                SizeBytes: Num(root, "user_capacity", "bytes") ?? 0,
                Status: status,
                TemperatureC: Num(root, "temperature", "current") ?? (isNvme ? Num(nvme, "temperature") : null),
                PowerOnHours: Num(root, "power_on_time", "hours") ?? (isNvme ? Num(nvme, "power_on_hours") : null),
                PowerCycles: Num(root, "power_cycle_count") ?? (isNvme ? Num(nvme, "power_cycles") : null),
                UnsafeShutdowns: isNvme ? Num(nvme, "unsafe_shutdowns") : null,
                PercentUsed: percentUsed,
                TotalBytesRead: isNvme && Num(nvme, "data_units_read") is { } r ? r * NvmeUnitBytes : null,
                TotalBytesWritten: isNvme && Num(nvme, "data_units_written") is { } w ? w * NvmeUnitBytes : null,
                Attributes: attributes,
                Source: "smartctl",
                Note: null);
        }
    }

    // ---------- JSON-помічники ----------
    private static string? Str(JsonElement e, string name) =>
        e.ValueKind == JsonValueKind.Object && e.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.String
            ? v.GetString()
            : null;

    private static long? Num(JsonElement e, params string[] path)
    {
        var current = e;
        foreach (var name in path)
        {
            if (current.ValueKind != JsonValueKind.Object || !current.TryGetProperty(name, out var next)) return null;
            current = next;
        }
        return current.ValueKind == JsonValueKind.Number && current.TryGetInt64(out var value) ? value : null;
    }

    private static bool? Bool(JsonElement e, params string[] path)
    {
        var current = e;
        foreach (var name in path)
        {
            if (current.ValueKind != JsonValueKind.Object || !current.TryGetProperty(name, out var next)) return null;
            current = next;
        }
        return current.ValueKind is JsonValueKind.True or JsonValueKind.False ? current.GetBoolean() : null;
    }

    private static string? FirstError(JsonElement root)
    {
        if (root.TryGetProperty("smartctl", out var smartctl) &&
            smartctl.ValueKind == JsonValueKind.Object &&
            smartctl.TryGetProperty("messages", out var messages) &&
            messages.ValueKind == JsonValueKind.Array)
        {
            foreach (var m in messages.EnumerateArray())
                if (Str(m, "severity") == "error") return Str(m, "string");
        }
        return null;
    }
}
EOF

cat > $CORE/Services/Platforms/DiskHealthService.cs <<'EOF'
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
EOF

# =================== APP: ViewModels ===================
cat > $APP/ViewModels/SensorRow.cs <<'EOF'
namespace SystemMonitor.App.ViewModels;

/// <summary>Рядок списку температурних датчиків.</summary>
public sealed record SensorRow(string Name, string Value);
EOF

cat > $APP/ViewModels/DiskCard.cs <<'EOF'
using Avalonia.Media;

namespace SystemMonitor.App.ViewModels;

/// <summary>Пара «назва — значення» у картці диска.</summary>
public sealed record InfoRow(string Label, string Value);

/// <summary>Рядок таблиці атрибутів S.M.A.R.T.</summary>
public sealed record AttributeRow(string Id, string Name, string Current, string Worst, string Threshold, string Raw);

/// <summary>Готова до показу картка одного накопичувача.</summary>
public sealed record DiskCard(
    string Title,
    string Subtitle,
    string StatusText,
    IBrush StatusBrush,
    string TemperatureText,
    IReadOnlyList<InfoRow> Fields,
    IReadOnlyList<AttributeRow> Attributes,
    string Source,
    string? Note)
{
    public bool HasTemperature => !string.IsNullOrEmpty(TemperatureText);
    public bool HasAttributes => Attributes.Count > 0;
    public bool HasNote => !string.IsNullOrEmpty(Note);
}
EOF

cat > $APP/ViewModels/SensorsViewModel.cs <<'EOF'
using CommunityToolkit.Mvvm.ComponentModel;
using SystemMonitor.Core.Models;
using SystemMonitor.Core.Services;

namespace SystemMonitor.App.ViewModels;

/// <summary>Вкладки «Температура» та «Батарея». Читання йде у фоні, щоб не гальмувати інтерфейс.</summary>
public partial class SensorsViewModel : ViewModelBase
{
    private const int BatteryEveryNTicks = 5; // батарея змінюється повільно — читаємо рідше

    private readonly ITemperatureService _temperature;
    private readonly IBatteryService _battery;
    private readonly HistorySeries _cpuTempSeries = new();

    private bool _busy;
    private int _tick;
    private bool _forceBattery = true;

    // ---- Температура ----
    [ObservableProperty] private string _cpuTempText = "—";
    [ObservableProperty] private string _cpuTempStatus = "";
    [ObservableProperty] private IReadOnlyList<double> _cpuTempHistory = Array.Empty<double>();
    [ObservableProperty] private string _tempMin = "—";
    [ObservableProperty] private string _tempAvg = "—";
    [ObservableProperty] private string _tempMax = "—";
    [ObservableProperty] private IReadOnlyList<SensorRow> _sensorRows = Array.Empty<SensorRow>();
    [ObservableProperty] private bool _hasSensors;

    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(HasTempNote))]
    private string? _tempNote;

    public bool HasTempNote => !string.IsNullOrEmpty(TempNote);

    // ---- Батарея ----
    [ObservableProperty] private bool _hasBattery;
    [ObservableProperty] private double _batteryPercent;
    [ObservableProperty] private string _batteryPercentText = "—";
    [ObservableProperty] private string _batteryStateText = "—";
    [ObservableProperty] private string _batteryTimeText = "";
    [ObservableProperty] private string _batteryCycles = "—";
    [ObservableProperty] private double _batteryHealthPercent;
    [ObservableProperty] private string _batteryHealthText = "—";
    [ObservableProperty] private string _batteryCapacityText = "—";
    [ObservableProperty] private string _batteryTempText = "—";
    [ObservableProperty] private string _batteryVoltageText = "—";

    /// <summary>Останні значення — для експорту CSV.</summary>
    public double? LatestCpuTemp { get; private set; }
    public double? LatestBatteryPercent { get; private set; }

    public SensorsViewModel(ITemperatureService temperature, IBatteryService battery)
    {
        _temperature = temperature;
        _battery = battery;
    }

    /// <summary>Наступне оновлення обов'язково прочитає й батарею (наприклад, при відкритті вкладки).</summary>
    public void RequestBatteryRefresh() => _forceBattery = true;

    public async Task RefreshAsync()
    {
        if (_busy) return;
        _busy = true;
        try
        {
            bool readBattery = _forceBattery || _tick % BatteryEveryNTicks == 0;
            _forceBattery = false;
            _tick++;

            var (temp, battery) = await Task.Run(() => (_temperature.Read(), readBattery ? _battery.Read() : null));

            ApplyTemperature(temp);
            if (battery is not null) ApplyBattery(battery);
        }
        catch
        {
            // датчики не повинні валити застосунок
        }
        finally
        {
            _busy = false;
        }
    }

    private void ApplyTemperature(TemperatureMetrics t)
    {
        TempNote = t.Note;
        HasSensors = t.Sensors.Count > 0;
        SensorRows = t.Sensors.Take(60).Select(s => new SensorRow(s.Name, $"{s.Celsius:F1} °C")).ToList();

        LatestCpuTemp = t.CpuCelsius;
        if (t.CpuCelsius is { } cpu)
        {
            CpuTempText = $"{cpu:F0} °C";
            CpuTempStatus = cpu < 60 ? "Норма" : cpu < 80 ? "Тепло" : "Гаряче";
            CpuTempHistory = _cpuTempSeries.Add(cpu);
            TempMin = $"{_cpuTempSeries.Min:F0} °C";
            TempAvg = $"{_cpuTempSeries.Average:F0} °C";
            TempMax = $"{_cpuTempSeries.Max:F0} °C";
        }
        else
        {
            CpuTempText = "—";
            CpuTempStatus = "Немає даних";
        }
    }

    private void ApplyBattery(BatteryMetrics b)
    {
        HasBattery = b.IsPresent;
        LatestBatteryPercent = b.Percent;
        if (!b.IsPresent) return;

        BatteryPercent = b.Percent ?? 0;
        BatteryPercentText = b.Percent is { } p ? $"{p:F0} %" : "—";

        BatteryStateText = b.State switch
        {
            BatteryState.Charging => "Заряджається",
            BatteryState.Discharging => "Працює від батареї",
            BatteryState.Full => "Повністю заряджена",
            BatteryState.PluggedIn => "Підключено до живлення",
            _ => "—"
        };

        BatteryTimeText = b.TimeRemaining is { } time
            ? (b.State == BatteryState.Charging ? "До повного заряду: " : "Залишилось: ") + FormatDuration(time)
            : "";

        BatteryCycles = b.CycleCount?.ToString("N0") ?? "—";

        BatteryHealthPercent = b.HealthPercent ?? 0;
        BatteryHealthText = b.HealthPercent is { } h ? $"{h:F0} %" : "—";

        BatteryCapacityText = b.FullChargeCapacity is { } full && b.DesignCapacity is { } design
            ? $"{full:N0} / {design:N0} {b.CapacityUnit}"
            : "—";

        BatteryTempText = b.TemperatureC is { } t ? $"{t:F1} °C" : "—";
        BatteryVoltageText = b.VoltageV is { } v ? $"{v:F2} В" : "—";
    }

    private static string FormatDuration(TimeSpan time) =>
        time.TotalHours >= 1 ? $"{(int)time.TotalHours} год {time.Minutes} хв" : $"{Math.Max(1, time.Minutes)} хв";
}
EOF

cat > $APP/ViewModels/DiskHealthViewModel.cs <<'EOF'
using Avalonia.Media;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using SystemMonitor.Core.Models;
using SystemMonitor.Core.Services;

namespace SystemMonitor.App.ViewModels;

/// <summary>Вкладка «Стан дисків» (аналог CrystalDiskInfo).</summary>
public partial class DiskHealthViewModel : ViewModelBase
{
    private static readonly TimeSpan AutoRefresh = TimeSpan.FromMinutes(1);

    private readonly IDiskHealthService _service;
    private bool _busy;
    private DateTime _lastRefresh = DateTime.MinValue;

    [ObservableProperty] private IReadOnlyList<DiskCard> _disks = Array.Empty<DiskCard>();
    [ObservableProperty] private bool _hasDisks;
    [ObservableProperty] private bool _isLoading;
    [ObservableProperty] private string _statusText = "Завантаження…";

    public DiskHealthViewModel(IDiskHealthService service) => _service = service;

    /// <summary>Читає диски у фоновому потоці (smartctl може працювати кілька секунд).</summary>
    public async Task RefreshAsync()
    {
        if (_busy) return;
        _busy = true;
        IsLoading = true;
        try
        {
            var infos = await Task.Run(() => _service.ReadAll());
            Disks = infos.Select(ToCard).ToList();
            HasDisks = Disks.Count > 0;
            _lastRefresh = DateTime.Now;
            StatusText = HasDisks
                ? $"Знайдено накопичувачів: {Disks.Count} · оновлено {_lastRefresh:HH:mm:ss}"
                : "Накопичувачі не знайдено. Встановіть smartmontools і запустіть застосунок з правами адміністратора.";
        }
        catch (Exception ex)
        {
            StatusText = $"Помилка читання дисків: {ex.Message}";
        }
        finally
        {
            _busy = false;
            IsLoading = false;
        }
    }

    /// <summary>Автооновлення раз на хвилину, поки вкладка відкрита.</summary>
    public void RefreshIfStale()
    {
        if (DateTime.Now - _lastRefresh > AutoRefresh) _ = RefreshAsync();
    }

    [RelayCommand]
    private Task Reload() => RefreshAsync();

    private static DiskCard ToCard(DiskHealthInfo d)
    {
        var fields = new List<InfoRow>();
        void Add(string label, string? value)
        {
            if (!string.IsNullOrWhiteSpace(value)) fields.Add(new InfoRow(label, value));
        }

        Add("Пристрій", d.Device);
        Add("Прошивка", d.Firmware);
        Add("Серійний номер", d.Serial);
        Add("Інтерфейс", d.Interface);
        Add("Тип", d.MediaType);
        if (d.PowerOnHours is { } hours) Add("Години роботи", $"{hours:N0} год (≈ {hours / 24.0:N0} діб)");
        if (d.PowerCycles is { } cycles) Add("Кількість вмикань", cycles.ToString("N0"));
        if (d.UnsafeShutdowns is { } unsafeOff) Add("Небезпечних вимкнень", unsafeOff.ToString("N0"));
        if (d.PercentUsed is { } used) Add("Використано ресурсу", $"{used:F0} %");
        if (d.TotalBytesWritten is { } written) Add("Записано всього", Formatters.Bytes(written));
        if (d.TotalBytesRead is { } read) Add("Прочитано всього", Formatters.Bytes(read));
        Add("Джерело даних", d.Source);

        var subtitle = string.Join(" · ", new[]
        {
            d.Interface,
            d.SizeBytes > 0 ? Formatters.Bytes(d.SizeBytes) : null,
            d.MediaType
        }.Where(s => !string.IsNullOrEmpty(s)));

        var (statusText, color) = d.Status switch
        {
            DiskHealthStatus.Good => ("Добре", "#6FBF8E"),
            DiskHealthStatus.Caution => ("Увага", "#D2A24C"),
            DiskHealthStatus.Bad => ("Тривога", "#D0605E"),
            _ => ("Невідомо", "#A19B90")
        };

        var attributes = d.Attributes
            .Select(a => new AttributeRow(
                a.Id.ToString(),
                a.Name,
                a.Value?.ToString() ?? "—",
                a.Worst?.ToString() ?? "—",
                a.Threshold?.ToString() ?? "—",
                a.Raw))
            .ToList();

        return new DiskCard(
            Title: d.Model,
            Subtitle: subtitle,
            StatusText: statusText,
            StatusBrush: Brush.Parse(color),
            TemperatureText: d.TemperatureC is { } t ? $"{t:F0} °C" : "",
            Fields: fields,
            Attributes: attributes,
            Source: d.Source,
            Note: d.Note);
    }
}
EOF

cat > $APP/ViewModels/MainViewModel.cs <<'EOF'
using System.Globalization;
using System.Runtime.InteropServices;
using System.Text;
using Avalonia.Threading;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using SystemMonitor.Core.Services;

namespace SystemMonitor.App.ViewModels;

/// <summary>Вкладки застосунку.</summary>
public enum AppTab { Overview, Disk, Network, Processes, Temperature, Battery, DiskHealth, Settings }

/// <summary>Головна ViewModel: опитує ISystemMonitorService за таймером, керує вкладками й паузою.</summary>
public partial class MainViewModel : ViewModelBase
{
    private const int MaxLogLength = 3600;            // скільки вимірів тримати для експорту
    private const double MinDiskScale = 1024 * 1024;  // мінімальна шкала графіків диска: 1 МБ/с
    private const double MinNetScale = 64 * 1024;     // мінімальна шкала графіків мережі: 64 КБ/с

    private readonly ISystemMonitorService _monitor;
    private readonly DispatcherTimer _timer;

    private readonly HistorySeries _cpuSeries = new();
    private readonly HistorySeries _memorySeries = new();
    private readonly HistorySeries _diskReadSeries = new();
    private readonly HistorySeries _diskWriteSeries = new();
    private readonly HistorySeries _netRecvSeries = new();
    private readonly HistorySeries _netSentSeries = new();

    private double _netRecvTotal; // байти за сеанс (наближено: швидкість × інтервал)
    private double _netSentTotal;

    private readonly record struct LogEntry(
        DateTime Time, double Cpu, double Ram,
        double DiskRead, double DiskWrite, double NetSent, double NetRecv,
        double? CpuTemp, double? Battery);

    private readonly List<LogEntry> _log = new();

    // ---- Вкладки ----
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(IsOverviewTab))]
    [NotifyPropertyChangedFor(nameof(IsDiskTab))]
    [NotifyPropertyChangedFor(nameof(IsNetworkTab))]
    [NotifyPropertyChangedFor(nameof(IsProcessesTab))]
    [NotifyPropertyChangedFor(nameof(IsTemperatureTab))]
    [NotifyPropertyChangedFor(nameof(IsBatteryTab))]
    [NotifyPropertyChangedFor(nameof(IsDiskHealthTab))]
    [NotifyPropertyChangedFor(nameof(IsSettingsTab))]
    private AppTab _currentTab = AppTab.Overview;

    public bool IsOverviewTab => CurrentTab == AppTab.Overview;
    public bool IsDiskTab => CurrentTab == AppTab.Disk;
    public bool IsNetworkTab => CurrentTab == AppTab.Network;
    public bool IsProcessesTab => CurrentTab == AppTab.Processes;
    public bool IsTemperatureTab => CurrentTab == AppTab.Temperature;
    public bool IsBatteryTab => CurrentTab == AppTab.Battery;
    public bool IsDiskHealthTab => CurrentTab == AppTab.DiskHealth;
    public bool IsSettingsTab => CurrentTab == AppTab.Settings;

    public ProcessesViewModel Processes { get; }
    public SettingsViewModel Settings { get; }
    public SensorsViewModel Sensors { get; }
    public DiskHealthViewModel DiskHealth { get; }
    public string SystemInfo { get; }

    // ---- CPU ----
    [ObservableProperty] private double _cpuUsage;
    [ObservableProperty] private int _cpuCores;
    [ObservableProperty] private IReadOnlyList<double> _cpuHistory = Array.Empty<double>();
    [ObservableProperty] private double _cpuMin;
    [ObservableProperty] private double _cpuAvg;
    [ObservableProperty] private double _cpuMax;

    // ---- RAM ----
    [ObservableProperty] private double _memoryUsage;
    [ObservableProperty] private string _memoryDetails = "—";
    [ObservableProperty] private IReadOnlyList<double> _memoryHistory = Array.Empty<double>();
    [ObservableProperty] private double _memoryMin;
    [ObservableProperty] private double _memoryAvg;
    [ObservableProperty] private double _memoryMax;

    // ---- Диск ----
    [ObservableProperty] private double _diskUsagePercent;
    [ObservableProperty] private string _diskTotalText = "—";
    [ObservableProperty] private string _diskUsedText = "—";
    [ObservableProperty] private string _diskFreeText = "—";
    [ObservableProperty] private string _diskReadText = "—";
    [ObservableProperty] private string _diskWriteText = "—";
    [ObservableProperty] private string _diskReadPeak = "—";
    [ObservableProperty] private string _diskReadAvg = "—";
    [ObservableProperty] private string _diskWritePeak = "—";
    [ObservableProperty] private string _diskWriteAvg = "—";
    [ObservableProperty] private double _diskChartMax = MinDiskScale;
    [ObservableProperty] private IReadOnlyList<double> _diskReadHistory = Array.Empty<double>();
    [ObservableProperty] private IReadOnlyList<double> _diskWriteHistory = Array.Empty<double>();

    // ---- Мережа ----
    [ObservableProperty] private string _netRecvText = "—";
    [ObservableProperty] private string _netSentText = "—";
    [ObservableProperty] private string _netRecvPeak = "—";
    [ObservableProperty] private string _netRecvAvg = "—";
    [ObservableProperty] private string _netRecvSession = "—";
    [ObservableProperty] private string _netSentPeak = "—";
    [ObservableProperty] private string _netSentAvg = "—";
    [ObservableProperty] private string _netSentSession = "—";
    [ObservableProperty] private double _netChartMax = MinNetScale;
    [ObservableProperty] private IReadOnlyList<double> _netRecvHistory = Array.Empty<double>();
    [ObservableProperty] private IReadOnlyList<double> _netSentHistory = Array.Empty<double>();

    // ---- Керування та рядок стану ----
    [ObservableProperty] private bool _isPaused;
    [ObservableProperty] private string _pauseButtonText = "Пауза";
    [ObservableProperty] private string _statusText = "";
    [ObservableProperty] private string _statusMessage = "";
    [ObservableProperty] private string _lastUpdate = "—";

    public MainViewModel(
        ISystemMonitorService monitor,
        ProcessesViewModel processes,
        SettingsViewModel settings,
        SensorsViewModel sensors,
        DiskHealthViewModel diskHealth)
    {
        _monitor = monitor;
        Processes = processes;
        Settings = settings;
        Sensors = sensors;
        DiskHealth = diskHealth;

        var os = OperatingSystem.IsWindows() ? "Windows"
               : OperatingSystem.IsMacOS()   ? "macOS"
               : OperatingSystem.IsLinux()   ? "Linux" : "OS";
        SystemInfo = $"{os} · {RuntimeInformation.OSArchitecture} · .NET {Environment.Version.Major}";

        _timer = new DispatcherTimer();
        _timer.Tick += (_, _) => Refresh();

        Settings.Changed += (_, _) => ApplySettings();
        ApplySettings();

        _timer.Start();
        Refresh();
    }

    private string LiveText() => $"Live · оновлення кожні {Settings.IntervalSeconds} с";

    /// <summary>Застосовує налаштування: інтервал таймера та розмір таблиці процесів.</summary>
    private void ApplySettings()
    {
        _timer.Interval = TimeSpan.FromSeconds(Settings.IntervalSeconds);
        Processes.MaxRows = Settings.MaxProcessRows;
        if (!IsPaused) StatusText = LiveText();
    }

    partial void OnIsPausedChanged(bool value)
    {
        PauseButtonText = value ? "Продовжити" : "Пауза";
        StatusText = value ? "Пауза" : LiveText();
    }

    [RelayCommand]
    private void ShowTab(AppTab tab)
    {
        CurrentTab = tab;

        // При відкритті вкладки одразу оновлюємо її дані, не чекаючи тіку таймера.
        switch (tab)
        {
            case AppTab.Processes:
                _ = Processes.RefreshAsync();
                break;
            case AppTab.Battery:
                Sensors.RequestBatteryRefresh();
                _ = Sensors.RefreshAsync();
                break;
            case AppTab.DiskHealth:
                _ = DiskHealth.RefreshAsync();
                break;
        }
    }

    [RelayCommand]
    private void TogglePause()
    {
        IsPaused = !IsPaused;
        if (IsPaused)
        {
            _timer.Stop();
        }
        else
        {
            _timer.Start();
            Refresh();
        }
    }

    /// <summary>Зберігає історію вимірів у CSV у теці «Документи».</summary>
    [RelayCommand]
    private void Export()
    {
        if (_log.Count == 0)
        {
            StatusMessage = "Немає даних для експорту";
            return;
        }

        try
        {
            var inv = CultureInfo.InvariantCulture;
            var dir = Environment.GetFolderPath(Environment.SpecialFolder.MyDocuments);
            var path = Path.Combine(dir, $"SystemMonitor_{DateTime.Now:yyyyMMdd_HHmmss}.csv");

            var sb = new StringBuilder(
                "timestamp,cpu_percent,ram_percent,disk_read_bps,disk_write_bps,net_sent_bps,net_recv_bps,cpu_temp_c,battery_percent\n");

            foreach (var e in _log)
            {
                sb.Append(e.Time.ToString("yyyy-MM-dd HH:mm:ss", inv)).Append(',')
                  .Append(e.Cpu.ToString("F1", inv)).Append(',')
                  .Append(e.Ram.ToString("F1", inv)).Append(',')
                  .Append(e.DiskRead.ToString("F0", inv)).Append(',')
                  .Append(e.DiskWrite.ToString("F0", inv)).Append(',')
                  .Append(e.NetSent.ToString("F0", inv)).Append(',')
                  .Append(e.NetRecv.ToString("F0", inv)).Append(',')
                  .Append(e.CpuTemp?.ToString("F1", inv)).Append(',')
                  .Append(e.Battery?.ToString("F0", inv)).Append('\n');
            }

            File.WriteAllText(path, sb.ToString(), new UTF8Encoding(true));
            StatusMessage = $"Збережено: {Path.GetFileName(path)} (Документи)";
        }
        catch (Exception ex)
        {
            StatusMessage = $"Помилка експорту: {ex.Message}";
        }
    }

    private void Refresh()
    {
        // ---- CPU ----
        var cpu = _monitor.GetCpuMetrics();
        CpuUsage = cpu.UsagePercent;
        CpuCores = cpu.LogicalCoreCount;
        CpuHistory = _cpuSeries.Add(cpu.UsagePercent);
        CpuMin = _cpuSeries.Min; CpuAvg = _cpuSeries.Average; CpuMax = _cpuSeries.Max;

        // ---- RAM ----
        var ram = _monitor.GetMemoryMetrics();
        MemoryUsage = ram.UsagePercent;
        MemoryDetails = $"{Formatters.Bytes(ram.UsedBytes)} / {Formatters.Bytes(ram.TotalBytes)}";
        MemoryHistory = _memorySeries.Add(ram.UsagePercent);
        MemoryMin = _memorySeries.Min; MemoryAvg = _memorySeries.Average; MemoryMax = _memorySeries.Max;

        // ---- Диск ----
        var disk = _monitor.GetDiskMetrics();
        DiskUsagePercent = disk.UsagePercent;
        DiskTotalText = Formatters.Bytes(disk.TotalBytes);
        DiskUsedText = Formatters.Bytes(disk.UsedBytes);
        DiskFreeText = Formatters.Bytes(disk.FreeBytes);
        DiskReadText = Formatters.Speed(disk.ReadBytesPerSecond);
        DiskWriteText = Formatters.Speed(disk.WriteBytesPerSecond);
        DiskReadHistory = _diskReadSeries.Add(disk.ReadBytesPerSecond);
        DiskWriteHistory = _diskWriteSeries.Add(disk.WriteBytesPerSecond);
        DiskReadPeak = Formatters.Speed(_diskReadSeries.Max);
        DiskReadAvg = Formatters.Speed(_diskReadSeries.Average);
        DiskWritePeak = Formatters.Speed(_diskWriteSeries.Max);
        DiskWriteAvg = Formatters.Speed(_diskWriteSeries.Average);
        DiskChartMax = Math.Max(MinDiskScale, Math.Max(_diskReadSeries.Max, _diskWriteSeries.Max) * 1.25);

        // ---- Мережа ----
        var net = _monitor.GetNetworkMetrics();
        double interval = _timer.Interval.TotalSeconds;
        _netRecvTotal += net.ReceivedBytesPerSecond * interval;
        _netSentTotal += net.SentBytesPerSecond * interval;

        NetRecvText = Formatters.Speed(net.ReceivedBytesPerSecond);
        NetSentText = Formatters.Speed(net.SentBytesPerSecond);
        NetRecvHistory = _netRecvSeries.Add(net.ReceivedBytesPerSecond);
        NetSentHistory = _netSentSeries.Add(net.SentBytesPerSecond);
        NetRecvPeak = Formatters.Speed(_netRecvSeries.Max);
        NetRecvAvg = Formatters.Speed(_netRecvSeries.Average);
        NetRecvSession = Formatters.Bytes(_netRecvTotal);
        NetSentPeak = Formatters.Speed(_netSentSeries.Max);
        NetSentAvg = Formatters.Speed(_netSentSeries.Average);
        NetSentSession = Formatters.Bytes(_netSentTotal);
        NetChartMax = Math.Max(MinNetScale, Math.Max(_netRecvSeries.Max, _netSentSeries.Max) * 1.25);

        // ---- Журнал для експорту ----
        _log.Add(new LogEntry(DateTime.Now, cpu.UsagePercent, ram.UsagePercent,
            disk.ReadBytesPerSecond, disk.WriteBytesPerSecond,
            net.SentBytesPerSecond, net.ReceivedBytesPerSecond,
            Sensors.LatestCpuTemp, Sensors.LatestBatteryPercent));
        if (_log.Count > MaxLogLength) _log.RemoveAt(0);

        LastUpdate = DateTime.Now.ToString("HH:mm:ss");

        // ---- Повільні джерела: у фоні, з захистом від накладання ----
        _ = Sensors.RefreshAsync();                       // температура щотіку, батарея рідше
        if (IsProcessesTab) _ = Processes.RefreshAsync(); // лише коли вкладка відкрита
        if (IsDiskHealthTab) DiskHealth.RefreshIfStale(); // раз на хвилину
    }
}
EOF

cat > $APP/App.axaml.cs <<'EOF'
using Avalonia;
using Avalonia.Controls.ApplicationLifetimes;
using Avalonia.Markup.Xaml;
using Microsoft.Extensions.DependencyInjection;
using SystemMonitor.App.ViewModels;
using SystemMonitor.App.Views;
using SystemMonitor.Core.Services;

namespace SystemMonitor.App;

public partial class App : Application
{
    public override void Initialize() => AvaloniaXamlLoader.Load(this);

    // Composition root: єдине місце, де інтерфейси зв'язуються з реалізаціями.
    public override void OnFrameworkInitializationCompleted()
    {
        var services = new ServiceCollection();

        // Core
        services.AddSingleton<ISystemMonitorService>(_ => SystemMonitorServiceFactory.Create());
        services.AddSingleton<IProcessMonitorService, ProcessMonitorService>();
        services.AddSingleton<ISettingsService>(_ => new JsonSettingsService());
        services.AddSingleton<ITemperatureService>(_ => HardwareServiceFactory.CreateTemperature());
        services.AddSingleton<IBatteryService>(_ => HardwareServiceFactory.CreateBattery());
        services.AddSingleton<IDiskHealthService>(sp =>
            HardwareServiceFactory.CreateDiskHealth(sp.GetRequiredService<ITemperatureService>()));

        // ViewModels
        services.AddSingleton<SettingsViewModel>();
        services.AddSingleton<ProcessesViewModel>();
        services.AddSingleton<SensorsViewModel>();
        services.AddSingleton<DiskHealthViewModel>();
        services.AddSingleton<MainViewModel>();

        var provider = services.BuildServiceProvider();

        if (ApplicationLifetime is IClassicDesktopStyleApplicationLifetime desktop)
        {
            desktop.MainWindow = new MainWindow
            {
                DataContext = provider.GetRequiredService<MainViewModel>()
            };
        }

        base.OnFrameworkInitializationCompleted();
    }
}
EOF

# =================== APP: Views ===================
for V in Temperature Battery DiskHealth; do
cat > $APP/Views/${V}View.axaml.cs <<EOF
using Avalonia.Controls;

namespace SystemMonitor.App.Views;

public partial class ${V}View : UserControl
{
    public ${V}View() => InitializeComponent();
}
EOF
done

cat > $APP/Views/TemperatureView.axaml <<'EOF'
<UserControl xmlns="https://github.com/avaloniaui"
             xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
             xmlns:vm="using:SystemMonitor.App.ViewModels"
             xmlns:controls="using:SystemMonitor.App.Controls"
             x:Class="SystemMonitor.App.Views.TemperatureView"
             x:DataType="vm:MainViewModel">

  <Grid ColumnDefinitions="*,*" ColumnSpacing="20" VerticalAlignment="Top">

    <!-- Температура CPU -->
    <Border Grid.Column="0" Classes="card">
      <Grid RowDefinitions="Auto,Auto,Auto,Auto,Auto" RowSpacing="4">
        <TextBlock Grid.Row="0" Classes="caption" Text="ТЕМПЕРАТУРА · ПРОЦЕСОР"/>
        <TextBlock Grid.Row="1" Classes="value" Text="{Binding Sensors.CpuTempText}"/>

        <controls:SparklineChart Grid.Row="2" Height="140" Margin="0,12,0,0"
                                 Values="{Binding Sensors.CpuTempHistory}"
                                 Stroke="#D98F6B" Maximum="100" Capacity="60"/>

        <Border Grid.Row="3" Height="1" Background="#1F2B2A33" Margin="0,16,0,14"/>

        <Grid Grid.Row="4" ColumnDefinitions="*,*,*,Auto" ColumnSpacing="10">
          <StackPanel Grid.Column="0" Spacing="2">
            <TextBlock Classes="statLabel" Text="МІН"/>
            <TextBlock Classes="statValue" Text="{Binding Sensors.TempMin}"/>
          </StackPanel>
          <StackPanel Grid.Column="1" Spacing="2">
            <TextBlock Classes="statLabel" Text="СЕРЕДНЄ"/>
            <TextBlock Classes="statValue" Text="{Binding Sensors.TempAvg}"/>
          </StackPanel>
          <StackPanel Grid.Column="2" Spacing="2">
            <TextBlock Classes="statLabel" Text="МАКС"/>
            <TextBlock Classes="statValue" Text="{Binding Sensors.TempMax}"/>
          </StackPanel>
          <Border Grid.Column="3" Classes="chip">
            <TextBlock Text="{Binding Sensors.CpuTempStatus}"/>
          </Border>
        </Grid>
      </Grid>
    </Border>

    <!-- Усі датчики -->
    <Border Grid.Column="1" Classes="card">
      <StackPanel Spacing="10">
        <TextBlock Classes="caption" Text="ДАТЧИКИ"/>

        <ScrollViewer MaxHeight="330" IsVisible="{Binding Sensors.HasSensors}">
          <ItemsControl ItemsSource="{Binding Sensors.SensorRows}" Margin="0,0,8,0">
            <ItemsControl.ItemTemplate>
              <DataTemplate x:DataType="vm:SensorRow">
                <Border Classes="row">
                  <Grid ColumnDefinitions="*,Auto">
                    <TextBlock Grid.Column="0" Classes="cellMuted" Text="{Binding Name}"
                               TextTrimming="CharacterEllipsis"/>
                    <TextBlock Grid.Column="1" Classes="cell" Text="{Binding Value}"/>
                  </Grid>
                </Border>
              </DataTemplate>
            </ItemsControl.ItemTemplate>
          </ItemsControl>
        </ScrollViewer>

        <TextBlock Classes="subtitle" TextWrapping="Wrap"
                   Text="{Binding Sensors.TempNote}" IsVisible="{Binding Sensors.HasTempNote}"/>
      </StackPanel>
    </Border>
  </Grid>
</UserControl>
EOF

cat > $APP/Views/BatteryView.axaml <<'EOF'
<UserControl xmlns="https://github.com/avaloniaui"
             xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
             xmlns:vm="using:SystemMonitor.App.ViewModels"
             x:Class="SystemMonitor.App.Views.BatteryView"
             x:DataType="vm:MainViewModel">

  <Panel VerticalAlignment="Top">

    <!-- Батареї немає (настільний ПК) -->
    <Border Classes="card" IsVisible="{Binding !Sensors.HasBattery}">
      <StackPanel Spacing="6">
        <TextBlock Classes="caption" Text="БАТАРЕЯ"/>
        <TextBlock Classes="cell" FontSize="16" Text="Батарею не виявлено"/>
        <TextBlock Classes="subtitle" TextWrapping="Wrap"
                   Text="Ймовірно, це настільний комп'ютер або система не надає даних про живлення."/>
      </StackPanel>
    </Border>

    <!-- Батарея є -->
    <Border Classes="card" IsVisible="{Binding Sensors.HasBattery}">
      <StackPanel Spacing="22">

        <Grid ColumnDefinitions="Auto,*" ColumnSpacing="36">
          <StackPanel Grid.Column="0" Spacing="4">
            <TextBlock Classes="caption" Text="БАТАРЕЯ · ЗАРЯД"/>
            <TextBlock Classes="value" Text="{Binding Sensors.BatteryPercentText}"/>
          </StackPanel>

          <StackPanel Grid.Column="1" VerticalAlignment="Center" Spacing="10">
            <ProgressBar Classes="space" Minimum="0" Maximum="100" Value="{Binding Sensors.BatteryPercent}"/>
            <Grid ColumnDefinitions="*,Auto">
              <TextBlock Grid.Column="0" Classes="cell" Text="{Binding Sensors.BatteryStateText}"/>
              <TextBlock Grid.Column="1" Classes="cellMuted" Text="{Binding Sensors.BatteryTimeText}"/>
            </Grid>
          </StackPanel>
        </Grid>

        <Border Height="1" Background="#1F2B2A33"/>

        <UniformGrid Columns="4">
          <StackPanel Spacing="2">
            <TextBlock Classes="statLabel" Text="ЦИКЛІВ ЗАРЯДУ"/>
            <TextBlock Classes="statValue" Text="{Binding Sensors.BatteryCycles}"/>
          </StackPanel>
          <StackPanel Spacing="2">
            <TextBlock Classes="statLabel" Text="ЗДОРОВ'Я"/>
            <TextBlock Classes="statValue" Text="{Binding Sensors.BatteryHealthText}"/>
          </StackPanel>
          <StackPanel Spacing="2">
            <TextBlock Classes="statLabel" Text="ТЕМПЕРАТУРА"/>
            <TextBlock Classes="statValue" Text="{Binding Sensors.BatteryTempText}"/>
          </StackPanel>
          <StackPanel Spacing="2">
            <TextBlock Classes="statLabel" Text="НАПРУГА"/>
            <TextBlock Classes="statValue" Text="{Binding Sensors.BatteryVoltageText}"/>
          </StackPanel>
        </UniformGrid>

        <StackPanel Spacing="8">
          <Grid ColumnDefinitions="*,Auto">
            <TextBlock Grid.Column="0" Classes="statLabel" Text="МАКСИМАЛЬНА ЄМНІСТЬ ВІДНОСНО ПАСПОРТНОЇ"/>
            <TextBlock Grid.Column="1" Classes="cellMuted" Text="{Binding Sensors.BatteryCapacityText}"/>
          </Grid>
          <ProgressBar Classes="space" Minimum="0" Maximum="100" Value="{Binding Sensors.BatteryHealthPercent}"/>
        </StackPanel>
      </StackPanel>
    </Border>
  </Panel>
</UserControl>
EOF

cat > $APP/Views/DiskHealthView.axaml <<'EOF'
<UserControl xmlns="https://github.com/avaloniaui"
             xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
             xmlns:vm="using:SystemMonitor.App.ViewModels"
             x:Class="SystemMonitor.App.Views.DiskHealthView"
             x:DataType="vm:MainViewModel">

  <Grid RowDefinitions="Auto,*" RowSpacing="14">

    <!-- Панель: оновити + статус -->
    <Grid Grid.Row="0" ColumnDefinitions="Auto,*" ColumnSpacing="14">
      <Button Grid.Column="0" Classes="btn" Content="Оновити" Command="{Binding DiskHealth.ReloadCommand}"/>
      <TextBlock Grid.Column="1" Classes="subtitle" VerticalAlignment="Center" TextWrapping="Wrap"
                 Text="{Binding DiskHealth.StatusText}"/>
    </Grid>

    <ScrollViewer Grid.Row="1">
      <ItemsControl ItemsSource="{Binding DiskHealth.Disks}" Margin="0,0,8,0">
        <ItemsControl.ItemTemplate>
          <DataTemplate x:DataType="vm:DiskCard">
            <Border Classes="card" Margin="0,0,0,16">
              <StackPanel Spacing="14">

                <!-- Заголовок: модель, температура, статус -->
                <Grid ColumnDefinitions="*,Auto,Auto" ColumnSpacing="10">
                  <StackPanel Grid.Column="0" Spacing="2">
                    <TextBlock Classes="cell" FontSize="17" FontWeight="SemiBold" Text="{Binding Title}"/>
                    <TextBlock Classes="subtitle" Text="{Binding Subtitle}"/>
                  </StackPanel>

                  <Border Grid.Column="1" Classes="chip" IsVisible="{Binding HasTemperature}">
                    <TextBlock Text="{Binding TemperatureText}"/>
                  </Border>

                  <Border Grid.Column="2" CornerRadius="8" Padding="14,6" VerticalAlignment="Center"
                          Background="{Binding StatusBrush}">
                    <TextBlock Text="{Binding StatusText}" Foreground="White" FontSize="12" FontWeight="Medium"/>
                  </Border>
                </Grid>

                <Border Height="1" Background="#1F2B2A33"/>

                <!-- Властивості у два стовпці -->
                <ItemsControl ItemsSource="{Binding Fields}">
                  <ItemsControl.ItemsPanel>
                    <ItemsPanelTemplate>
                      <UniformGrid Columns="2"/>
                    </ItemsPanelTemplate>
                  </ItemsControl.ItemsPanel>
                  <ItemsControl.ItemTemplate>
                    <DataTemplate x:DataType="vm:InfoRow">
                      <Grid ColumnDefinitions="170,*" Margin="0,4,12,4">
                        <TextBlock Grid.Column="0" Classes="cellMuted" Text="{Binding Label}"/>
                        <TextBlock Grid.Column="1" Classes="cell" Text="{Binding Value}"
                                   TextTrimming="CharacterEllipsis"/>
                      </Grid>
                    </DataTemplate>
                  </ItemsControl.ItemTemplate>
                </ItemsControl>

                <!-- Таблиця атрибутів S.M.A.R.T. (ATA) -->
                <StackPanel Spacing="4" IsVisible="{Binding HasAttributes}">
                  <Border Height="1" Background="#1F2B2A33" Margin="0,4"/>
                  <TextBlock Classes="caption" Text="АТРИБУТИ S.M.A.R.T."/>
                  <Grid ColumnDefinitions="50,*,80,80,80,140" Margin="12,6,12,0">
                    <TextBlock Grid.Column="0" Classes="statLabel" Text="ID"/>
                    <TextBlock Grid.Column="1" Classes="statLabel" Text="АТРИБУТ"/>
                    <TextBlock Grid.Column="2" Classes="statLabel" Text="ЗНАЧ." HorizontalAlignment="Right"/>
                    <TextBlock Grid.Column="3" Classes="statLabel" Text="НАЙГІРШЕ" HorizontalAlignment="Right"/>
                    <TextBlock Grid.Column="4" Classes="statLabel" Text="ПОРІГ" HorizontalAlignment="Right"/>
                    <TextBlock Grid.Column="5" Classes="statLabel" Text="RAW" HorizontalAlignment="Right"/>
                  </Grid>
                  <ItemsControl ItemsSource="{Binding Attributes}">
                    <ItemsControl.ItemTemplate>
                      <DataTemplate x:DataType="vm:AttributeRow">
                        <Border Classes="row" Padding="12,6">
                          <Grid ColumnDefinitions="50,*,80,80,80,140">
                            <TextBlock Grid.Column="0" Classes="cellMuted" Text="{Binding Id}"/>
                            <TextBlock Grid.Column="1" Classes="cell" Text="{Binding Name}"
                                       TextTrimming="CharacterEllipsis"/>
                            <TextBlock Grid.Column="2" Classes="cell" Text="{Binding Current}" HorizontalAlignment="Right"/>
                            <TextBlock Grid.Column="3" Classes="cellMuted" Text="{Binding Worst}" HorizontalAlignment="Right"/>
                            <TextBlock Grid.Column="4" Classes="cellMuted" Text="{Binding Threshold}" HorizontalAlignment="Right"/>
                            <TextBlock Grid.Column="5" Classes="cell" Text="{Binding Raw}" HorizontalAlignment="Right"
                                       TextTrimming="CharacterEllipsis"/>
                          </Grid>
                        </Border>
                      </DataTemplate>
                    </ItemsControl.ItemTemplate>
                  </ItemsControl>
                </StackPanel>

                <TextBlock Classes="subtitle" TextWrapping="Wrap" Text="{Binding Note}"
                           IsVisible="{Binding HasNote}"/>
              </StackPanel>
            </Border>
          </DataTemplate>
        </ItemsControl.ItemTemplate>
      </ItemsControl>
    </ScrollViewer>
  </Grid>
</UserControl>
EOF

# =================== APP: головне вікно (патч) ===================
WIN=$APP/Views/MainWindow.axaml
if ! grep -q 'AppTab.Temperature' "$WIN"; then
  # Навігація: три нові кнопки після «Процеси»
  perl -0pi -e 's#(CommandParameter="\{x:Static vm:AppTab\.Processes\}"/>)#$1
      <Button Classes="btn" Classes.active="{Binding IsTemperatureTab}" Content="Температура"
              Command="{Binding ShowTabCommand}" CommandParameter="{x:Static vm:AppTab.Temperature}"/>
      <Button Classes="btn" Classes.active="{Binding IsBatteryTab}" Content="Батарея"
              Command="{Binding ShowTabCommand}" CommandParameter="{x:Static vm:AppTab.Battery}"/>
      <Button Classes="btn" Classes.active="{Binding IsDiskHealthTab}" Content="Стан дисків"
              Command="{Binding ShowTabCommand}" CommandParameter="{x:Static vm:AppTab.DiskHealth}"/>#' "$WIN"

  # Вміст: три нові вкладки
  perl -0pi -e 's#(<views:ProcessesView IsVisible="\{Binding IsProcessesTab\}"/>)#$1
      <views:TemperatureView IsVisible="{Binding IsTemperatureTab}" VerticalAlignment="Top"/>
      <views:BatteryView IsVisible="{Binding IsBatteryTab}" VerticalAlignment="Top"/>
      <views:DiskHealthView IsVisible="{Binding IsDiskHealthTab}"/>#' "$WIN"
fi
grep -q 'views:DiskHealthView' "$WIN" && grep -q 'AppTab.DiskHealth' "$WIN" || { echo "Не вдалося оновити MainWindow.axaml"; exit 1; }

# =================== Тести (якщо проєкт тестів уже створено) ===================
if [ -d tests/SystemMonitor.Tests ]; then
cat > tests/SystemMonitor.Tests/HardwareTests.cs <<'EOF'
using SystemMonitor.Core.Models;
using SystemMonitor.Core.Services.Platforms;
using Xunit;

namespace SystemMonitor.Tests;

public class SmartctlParsingTests
{
    private const string NvmeJson = """
    {
      "device": { "name": "/dev/nvme0", "protocol": "NVMe" },
      "model_name": "Samsung SSD 980 1TB",
      "serial_number": "S6XXXX",
      "firmware_version": "2B4QFXO7",
      "user_capacity": { "bytes": 1000204886016 },
      "smart_status": { "passed": true },
      "nvme_smart_health_information_log": {
        "critical_warning": 0, "temperature": 38, "available_spare": 100,
        "available_spare_threshold": 10, "percentage_used": 3,
        "data_units_read": 1000, "data_units_written": 2000,
        "power_cycles": 120, "power_on_hours": 3400, "unsafe_shutdowns": 7, "media_errors": 0
      }
    }
    """;

    private const string AtaJson = """
    {
      "device": { "name": "/dev/sda", "protocol": "ATA" },
      "model_name": "WDC WD10EZEX",
      "serial_number": "WD-1",
      "firmware_version": "01.01A01",
      "user_capacity": { "bytes": 1000204886016 },
      "rotation_rate": 7200,
      "smart_status": { "passed": true },
      "temperature": { "current": 35 },
      "power_on_time": { "hours": 12000 },
      "power_cycle_count": 900,
      "ata_smart_attributes": { "table": [
        { "id": 5, "name": "Reallocated_Sector_Ct", "value": 100, "worst": 100, "thresh": 36,
          "raw": { "value": 8, "string": "8" } }
      ] }
    }
    """;

    [Fact]
    public void Nvme_ParsesHealthCountersAndBytes()
    {
        var disk = SmartctlReader.Parse(NvmeJson, "/dev/nvme0", out _);

        Assert.NotNull(disk);
        Assert.Equal(DiskHealthStatus.Good, disk!.Status);
        Assert.Equal("Samsung SSD 980 1TB", disk.Model);
        Assert.Equal(38, disk.TemperatureC);
        Assert.Equal(3400, disk.PowerOnHours);
        Assert.Equal(120, disk.PowerCycles);
        Assert.Equal(7, disk.UnsafeShutdowns);
        Assert.Equal(3, disk.PercentUsed);
        Assert.Equal(2000L * 512_000, disk.TotalBytesWritten);
    }

    [Fact]
    public void Ata_ReallocatedSectors_GiveCautionStatus()
    {
        var disk = SmartctlReader.Parse(AtaJson, "/dev/sda", out _);

        Assert.NotNull(disk);
        Assert.Equal(DiskHealthStatus.Caution, disk!.Status);
        Assert.Single(disk.Attributes);
        Assert.Contains("HDD", disk.MediaType);
        Assert.Equal(12000, disk.PowerOnHours);
    }

    [Fact]
    public void FailedSmartStatus_IsBad()
    {
        var json = NvmeJson.Replace("\"passed\": true", "\"passed\": false");
        Assert.Equal(DiskHealthStatus.Bad, SmartctlReader.Parse(json, "/dev/nvme0", out _)!.Status);
    }

    [Fact]
    public void PermissionError_ReturnsNullWithMessage()
    {
        const string json = """
        { "smartctl": { "messages": [ { "string": "Permission denied", "severity": "error" } ] } }
        """;

        Assert.Null(SmartctlReader.Parse(json, "/dev/disk0", out var error));
        Assert.Equal("Permission denied", error);
    }

    [Fact]
    public void InvalidJson_ReturnsNull()
    {
        Assert.Null(SmartctlReader.Parse("не json", "/dev/x", out var error));
        Assert.NotNull(error);
    }
}

public class BatteryTests
{
    [Fact]
    public void MacBattery_ParsesIoregOutput()
    {
        const string ioreg = """
        +-o AppleSmartBattery  <class AppleSmartBattery, id 0x1, registered, matched, active>
          {
            "CycleCount" = 123
            "DesignCapacity" = 6249
            "NominalChargeCapacity" = 5900
            "MaxCapacity" = 100
            "CurrentCapacity" = 80
            "IsCharging" = No
            "ExternalConnected" = No
            "FullyCharged" = No
            "BatteryInstalled" = Yes
            "Temperature" = 3050
            "Voltage" = 12700
            "TimeRemaining" = 360
          }
        """;

        var battery = MacOsBatteryService.Build(MacOsBatteryService.Parse(ioreg));

        Assert.True(battery.IsPresent);
        Assert.Equal(80, battery.Percent);
        Assert.Equal(123, battery.CycleCount);
        Assert.Equal(BatteryState.Discharging, battery.State);
        Assert.Equal(TimeSpan.FromHours(6), battery.TimeRemaining);
        Assert.Equal(30.5, battery.TemperatureC!.Value, 3);
        Assert.Equal(12.7, battery.VoltageV!.Value, 3);
        Assert.Equal(94.4, battery.HealthPercent!.Value, 1);
    }

    [Fact]
    public void EmptyIoreg_MeansNoBattery()
    {
        Assert.False(MacOsBatteryService.Build(new Dictionary<string, string>()).IsPresent);
    }

    [Fact]
    public void HealthPercent_IsClampedToHundred()
    {
        var battery = new BatteryMetrics(true, 50, BatteryState.Full, null, null, 1000, 1200, null, null);
        Assert.Equal(100.0, battery.HealthPercent!.Value, 3);
    }
}
EOF
fi

echo "Файли створено. Збірка..."
dotnet build
if [ -d tests/SystemMonitor.Tests ]; then
  echo "Тести..."
  dotnet test --no-build
fi
dotnet run --project $APP
