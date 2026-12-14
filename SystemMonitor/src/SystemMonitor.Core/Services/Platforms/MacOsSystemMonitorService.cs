using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using SystemMonitor.Core.Models;

namespace SystemMonitor.Core.Services.Platforms;

/// <summary>macOS: Mach API та sysctl з libSystem.</summary>
[SupportedOSPlatform("macos")]
public sealed partial class MacOsSystemMonitorService : SystemMonitorServiceBase
{
    private const string LibSystem = "/usr/lib/libSystem.dylib";

    private const int HostCpuLoadInfo = 3;
    private const uint HostCpuLoadInfoCount = 4;  // user, system, idle, nice
    private const int HostVmInfo64 = 4;
    private const uint HostVmInfo64Count = 38;    // sizeof(vm_statistics64) / 4

    // Зміщення (байти) полів у vm_statistics64_data_t
    private const int OffWireCount = 12;
    private const int OffPurgeableCount = 88;
    private const int OffCompressorPageCount = 128;
    private const int OffInternalPageCount = 140;

    private readonly uint _host = mach_host_self();
    private readonly long _totalBytes;
    private readonly CpuTickCalculator _cpu = new();

    public MacOsSystemMonitorService()
    {
        _totalBytes = ReadSysctlUInt64("hw.memsize");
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
        var buffer = new byte[HostVmInfo64Count * sizeof(uint)];
        uint count = HostVmInfo64Count;

        if (host_statistics64(_host, HostVmInfo64, buffer, ref count) != 0)
            throw new InvalidOperationException("host_statistics64 failed.");

        long wired      = BitConverter.ToUInt32(buffer, OffWireCount);
        long purgeable  = BitConverter.ToUInt32(buffer, OffPurgeableCount);
        long compressed = BitConverter.ToUInt32(buffer, OffCompressorPageCount);
        long @internal  = BitConverter.ToUInt32(buffer, OffInternalPageCount);

        // Як в Activity Monitor: App Memory + Wired + Compressed
        long usedPages = Math.Max(0, @internal - purgeable) + wired + compressed;
        long usedBytes = Math.Min(usedPages * Environment.SystemPageSize, _totalBytes);

        return new MemoryMetrics(_totalBytes, usedBytes);
    }

    private void ReadCpuTicks(out ulong idle, out ulong total)
    {
        var ticks = new uint[HostCpuLoadInfoCount]; // user, system, idle, nice
        uint count = HostCpuLoadInfoCount;

        if (host_statistics(_host, HostCpuLoadInfo, ticks, ref count) != 0)
            throw new InvalidOperationException("host_statistics failed.");

        idle = ticks[2];
        total = (ulong)ticks[0] + ticks[1] + ticks[2] + ticks[3];
    }

    private static long ReadSysctlUInt64(string name)
    {
        nuint size = sizeof(ulong);
        if (sysctlbyname(name, out ulong value, ref size, IntPtr.Zero, 0) != 0)
            throw new InvalidOperationException($"sysctlbyname({name}) failed.");
        return (long)value;
    }

    [DllImport(LibSystem)] private static extern uint mach_host_self();

    [DllImport(LibSystem)]
    private static extern int host_statistics(uint host, int flavor, uint[] info, ref uint count);

    [DllImport(LibSystem)]
    private static extern int host_statistics64(uint host, int flavor, byte[] info, ref uint count);

    [DllImport(LibSystem)]
    private static extern int sysctlbyname(
        [MarshalAs(UnmanagedType.LPStr)] string name,
        out ulong oldp, ref nuint oldlenp, IntPtr newp, nuint newlen);
}
