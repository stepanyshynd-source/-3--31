namespace SystemMonitor.Core.Models;

public enum DiskHealthStatus { Unknown, Good, Caution, Bad }

/// <summary>Один рядок таблиці атрибутів S.M.A.R.T. (ATA).</summary>
public sealed record SmartAttribute(int Id, string Name, int? Value, int? Worst, int? Threshold, string Raw);

/// <summary>Стан одного накопичувача (аналог вікна CrystalDiskInfo).</summary>
public sealed record DiskHealthInfo(
    string Device,
    string Model,
    string? Serial,
    string? Firmware,
    string? Interface,
    string? MediaType,
    long SizeBytes,
    DiskHealthStatus Status,
    double? TemperatureC,
    long? PowerOnHours,
    long? PowerCycles,
    long? UnsafeShutdowns,
    double? PercentUsed,
    long? TotalBytesRead,
    long? TotalBytesWritten,
    IReadOnlyList<SmartAttribute> Attributes,
    string Source,
    string? Note);
