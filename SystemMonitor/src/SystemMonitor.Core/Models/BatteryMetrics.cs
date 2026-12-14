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
