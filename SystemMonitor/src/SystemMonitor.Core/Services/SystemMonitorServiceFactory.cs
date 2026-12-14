using SystemMonitor.Core.Services.Platforms;

namespace SystemMonitor.Core.Services;

/// <summary>Обирає реалізацію сервісу залежно від ОС.</summary>
public static class SystemMonitorServiceFactory
{
    public static ISystemMonitorService Create()
    {
        if (OperatingSystem.IsWindows()) return new WindowsSystemMonitorService();
        if (OperatingSystem.IsLinux())   return new LinuxSystemMonitorService();
        if (OperatingSystem.IsMacOS())   return new MacOsSystemMonitorService();

        throw new PlatformNotSupportedException("Ця операційна система не підтримується.");
    }
}
