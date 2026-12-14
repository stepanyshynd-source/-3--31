namespace SystemMonitor.Core.Models;

/// <summary>Знімок стану основного диска: місце та швидкість читання/запису.</summary>
/// <param name="TotalBytes">Загальний розмір, байти.</param>
/// <param name="FreeBytes">Вільне місце, байти.</param>
/// <param name="ReadBytesPerSecond">Швидкість читання, байт/с.</param>
/// <param name="WriteBytesPerSecond">Швидкість запису, байт/с.</param>
public sealed record DiskMetrics(
    long TotalBytes,
    long FreeBytes,
    double ReadBytesPerSecond,
    double WriteBytesPerSecond)
{
    public long UsedBytes => Math.Max(0, TotalBytes - FreeBytes);

    public double UsagePercent =>
        TotalBytes > 0 ? (double)UsedBytes / TotalBytes * 100.0 : 0.0;
}
