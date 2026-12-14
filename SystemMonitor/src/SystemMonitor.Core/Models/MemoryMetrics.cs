namespace SystemMonitor.Core.Models;

/// <summary>Знімок стану оперативної пам'яті (байти).</summary>
public sealed record MemoryMetrics(long TotalBytes, long UsedBytes)
{
    public long FreeBytes => TotalBytes - UsedBytes;

    public double UsagePercent =>
        TotalBytes > 0 ? (double)UsedBytes / TotalBytes * 100.0 : 0.0;
}
