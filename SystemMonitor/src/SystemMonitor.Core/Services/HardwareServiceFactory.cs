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
