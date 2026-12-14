using SystemMonitor.Core.Models;

namespace SystemMonitor.Core.Services.Platforms;

/// <summary>Windows: дисковий ввід-вивід через PDH (PhysicalDisk\_Total).</summary>
public sealed partial class WindowsSystemMonitorService
{
    private PdhRateQuery? _diskQuery;

    protected override DiskThroughput ReadDiskThroughput()
    {
        try
        {
            _diskQuery ??= new PdhRateQuery(
                @"\PhysicalDisk(_Total)\Disk Read Bytes/sec",
                @"\PhysicalDisk(_Total)\Disk Write Bytes/sec");

            var values = _diskQuery.Read();
            return new DiskThroughput(values[0], values[1]);
        }
        catch
        {
            return new DiskThroughput(0, 0);
        }
    }
}
