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
