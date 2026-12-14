using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using SystemMonitor.Core.Models;

namespace SystemMonitor.Core.Services.Platforms;

/// <summary>Windows: kernel32 (GetSystemTimes, GlobalMemoryStatusEx).</summary>
[SupportedOSPlatform("windows")]
public sealed partial class WindowsSystemMonitorService : SystemMonitorServiceBase
{
    private readonly CpuTickCalculator _cpu = new();

    public WindowsSystemMonitorService()
    {
        ReadCpuTicks(out var idle, out var total);
        _cpu.Calculate(idle, total);
    }

    public override CpuMetrics GetCpuMetrics()
    {
        ReadCpuTicks(out var idle, out var total);
        return new CpuMetrics(_cpu.Calculate(idle, total), null, Environment.ProcessorCount);
    }

    public override MemoryMetrics GetMemoryMetrics()
    {
        var status = new MEMORYSTATUSEX { dwLength = (uint)Marshal.SizeOf<MEMORYSTATUSEX>() };
        if (!GlobalMemoryStatusEx(ref status))
            throw new InvalidOperationException("GlobalMemoryStatusEx failed.");

        return new MemoryMetrics((long)status.ullTotalPhys,
                                 (long)(status.ullTotalPhys - status.ullAvailPhys));
    }

    private static void ReadCpuTicks(out ulong idle, out ulong total)
    {
        if (!GetSystemTimes(out ulong idleTime, out ulong kernelTime, out ulong userTime))
            throw new InvalidOperationException("GetSystemTimes failed.");

        idle = idleTime;
        total = kernelTime + userTime; // kernelTime вже включає idleTime
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetSystemTimes(out ulong idle, out ulong kernel, out ulong user);

    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GlobalMemoryStatusEx(ref MEMORYSTATUSEX buffer);

    [StructLayout(LayoutKind.Sequential)]
    private struct MEMORYSTATUSEX
    {
        public uint dwLength;
        public uint dwMemoryLoad;
        public ulong ullTotalPhys;
        public ulong ullAvailPhys;
        public ulong ullTotalPageFile;
        public ulong ullAvailPageFile;
        public ulong ullTotalVirtual;
        public ulong ullAvailVirtual;
        public ulong ullAvailExtendedVirtual;
    }
}
