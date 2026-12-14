using SystemMonitor.Core.Models;
using SystemMonitor.Core.Services.Platforms;

namespace SystemMonitor.Core.Services;

/// <summary>
/// Спільна частина всіх платформ: місце на диску (DriveInfo) та мережа (NetworkInterface)
/// працюють однаково скрізь. Платформи реалізують лише CPU, RAM та дисковий ввід-вивід.
/// </summary>
public abstract class SystemMonitorServiceBase : ISystemMonitorService
{
    private readonly NetworkSampler _network = new();

    public abstract CpuMetrics GetCpuMetrics();
    public abstract MemoryMetrics GetMemoryMetrics();

    /// <summary>Швидкість читання/запису диска — залежить від ОС.</summary>
    protected abstract DiskThroughput ReadDiskThroughput();

    public DiskMetrics GetDiskMetrics()
    {
        var io = ReadDiskThroughput();
        var (total, free) = DriveSpaceReader.Read();
        return new DiskMetrics(total, free, io.ReadBytesPerSecond, io.WriteBytesPerSecond);
    }

    public NetworkMetrics GetNetworkMetrics() => _network.Sample();
}
