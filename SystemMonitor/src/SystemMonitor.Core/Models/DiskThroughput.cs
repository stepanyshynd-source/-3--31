namespace SystemMonitor.Core.Models;

/// <summary>Швидкість дискового вводу-виводу (байт/с). Результат платформо-залежного читання.</summary>
public readonly record struct DiskThroughput(double ReadBytesPerSecond, double WriteBytesPerSecond);
