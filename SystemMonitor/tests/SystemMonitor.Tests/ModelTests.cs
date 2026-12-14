using SystemMonitor.Core.Models;
using Xunit;

namespace SystemMonitor.Tests;

public class ModelTests
{
    [Fact]
    public void MemoryMetrics_ComputesFreeAndPercent()
    {
        var memory = new MemoryMetrics(TotalBytes: 1000, UsedBytes: 250);

        Assert.Equal(750, memory.FreeBytes);
        Assert.Equal(25.0, memory.UsagePercent, 3);
    }

    [Fact]
    public void MemoryMetrics_ZeroTotal_DoesNotDivideByZero()
    {
        Assert.Equal(0.0, new MemoryMetrics(0, 0).UsagePercent);
    }

    [Fact]
    public void DiskMetrics_ComputesUsedAndPercent()
    {
        var disk = new DiskMetrics(TotalBytes: 500, FreeBytes: 125, ReadBytesPerSecond: 0, WriteBytesPerSecond: 0);

        Assert.Equal(375, disk.UsedBytes);
        Assert.Equal(75.0, disk.UsagePercent, 3);
    }

    [Fact]
    public void DiskMetrics_ZeroTotal_ReturnsZeroPercent()
    {
        Assert.Equal(0.0, new DiskMetrics(0, 0, 0, 0).UsagePercent);
    }
}
