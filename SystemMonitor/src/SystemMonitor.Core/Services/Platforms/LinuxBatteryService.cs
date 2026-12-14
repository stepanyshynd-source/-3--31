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
