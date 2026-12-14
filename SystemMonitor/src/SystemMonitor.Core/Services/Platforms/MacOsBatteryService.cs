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
