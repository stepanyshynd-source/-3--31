using System.Globalization;
using System.Runtime.Versioning;
using SystemMonitor.Core.Models;

namespace SystemMonitor.Core.Services.Platforms;

/// <summary>Linux: /proc/stat, /proc/meminfo, /proc/cpuinfo.</summary>
[SupportedOSPlatform("linux")]
public sealed partial class LinuxSystemMonitorService : SystemMonitorServiceBase
{
    private readonly CpuTickCalculator _cpu = new();

    public LinuxSystemMonitorService()
    {
        var (idle, total) = ReadCpuTicks();
        _cpu.Calculate(idle, total);
    }

    public override CpuMetrics GetCpuMetrics()
    {
        var (idle, total) = ReadCpuTicks();
        return new CpuMetrics(_cpu.Calculate(idle, total), ReadFrequencyMhz(), Environment.ProcessorCount);
    }

    public override MemoryMetrics GetMemoryMetrics()
    {
        var info = ReadMemInfoKb();
        long totalKb = info.GetValueOrDefault("MemTotal");

        long availableKb = info.TryGetValue("MemAvailable", out var a)
            ? a
            : info.GetValueOrDefault("MemFree") + info.GetValueOrDefault("Buffers") + info.GetValueOrDefault("Cached");

        return new MemoryMetrics(totalKb * 1024, (totalKb - availableKb) * 1024);
    }

    private static (ulong idle, ulong total) ReadCpuTicks()
    {
        using var reader = new StreamReader("/proc/stat");
        var parts = (reader.ReadLine() ?? throw new InvalidOperationException("/proc/stat is empty"))
            .Split(' ', StringSplitOptions.RemoveEmptyEntries);

        ulong idle = 0, total = 0;
        for (int i = 1; i < parts.Length && i <= 8; i++)
        {
            ulong value = ulong.Parse(parts[i], CultureInfo.InvariantCulture);
            total += value;
            if (i == 4 || i == 5) idle += value; // idle + iowait
        }
        return (idle, total);
    }

    private static Dictionary<string, long> ReadMemInfoKb()
    {
        var result = new Dictionary<string, long>();
        foreach (var line in File.ReadLines("/proc/meminfo"))
        {
            int colon = line.IndexOf(':');
            if (colon < 0) continue;

            var valuePart = line[(colon + 1)..].Trim().Split(' ')[0];
            if (long.TryParse(valuePart, NumberStyles.Integer, CultureInfo.InvariantCulture, out var kb))
                result[line[..colon]] = kb;
        }
        return result;
    }

    private static double? ReadFrequencyMhz()
    {
        try
        {
            var values = File.ReadLines("/proc/cpuinfo")
                .Where(l => l.StartsWith("cpu MHz", StringComparison.Ordinal))
                .Select(l => double.Parse(l[(l.IndexOf(':') + 1)..].Trim(), CultureInfo.InvariantCulture))
                .ToList();
            return values.Count > 0 ? values.Average() : null;
        }
        catch { return null; }
    }
}
