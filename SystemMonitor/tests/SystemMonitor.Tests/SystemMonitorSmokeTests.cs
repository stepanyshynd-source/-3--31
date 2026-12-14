using System.Diagnostics;
using SystemMonitor.Core.Services;
using Xunit;

namespace SystemMonitor.Tests;

/// <summary>Перевіряють, що реалізація для поточної ОС повертає правдоподібні дані.</summary>
public class SystemMonitorSmokeTests
{
    [Fact]
    public void Factory_CreatesServiceForCurrentOs()
    {
        Assert.NotNull(SystemMonitorServiceFactory.Create());
    }

    [Fact]
    public void Cpu_IsWithinZeroAndHundred()
    {
        var service = SystemMonitorServiceFactory.Create();
        service.GetCpuMetrics();
        Thread.Sleep(300);

        var cpu = service.GetCpuMetrics();

        Assert.InRange(cpu.UsagePercent, 0.0, 100.0);
        Assert.True(cpu.LogicalCoreCount > 0);
    }

    [Fact]
    public void Memory_UsedDoesNotExceedTotal()
    {
        var memory = SystemMonitorServiceFactory.Create().GetMemoryMetrics();

        Assert.True(memory.TotalBytes > 0);
        Assert.InRange(memory.UsedBytes, 0L, memory.TotalBytes);
    }

    [Fact]
    public void Disk_HasSpaceInfoAndNonNegativeSpeeds()
    {
        var service = SystemMonitorServiceFactory.Create();
        service.GetDiskMetrics();
        Thread.Sleep(300);

        var disk = service.GetDiskMetrics();

        Assert.True(disk.TotalBytes > 0);
        Assert.InRange(disk.FreeBytes, 0L, disk.TotalBytes);
        Assert.True(disk.ReadBytesPerSecond >= 0);
        Assert.True(disk.WriteBytesPerSecond >= 0);
    }

    [Fact]
    public void Network_SpeedsAreNonNegative()
    {
        var service = SystemMonitorServiceFactory.Create();
        service.GetNetworkMetrics();
        Thread.Sleep(300);

        var net = service.GetNetworkMetrics();

        Assert.True(net.SentBytesPerSecond >= 0);
        Assert.True(net.ReceivedBytesPerSecond >= 0);
    }

    [Fact]
    public void Processes_ContainCurrentProcess()
    {
        var processes = new ProcessMonitorService().GetProcesses();

        Assert.NotEmpty(processes);
        Assert.Contains(processes, p => p.Pid == Environment.ProcessId);
    }
}
