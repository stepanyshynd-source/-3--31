using SystemMonitor.Core.Models;

namespace SystemMonitor.Core.Services;

/// <summary>
/// Кросплатформова абстракція збору метрик. Реалізації stateful
/// (для % CPU та швидкостей потрібні два послідовні виміри), тому реєструються як Singleton.
/// </summary>
public interface ISystemMonitorService
{
    CpuMetrics GetCpuMetrics();
    MemoryMetrics GetMemoryMetrics();
    DiskMetrics GetDiskMetrics();
    NetworkMetrics GetNetworkMetrics();
}
