namespace SystemMonitor.Core.Models;

/// <summary>Знімок мережевого трафіку (байт/с) за всіма фізичними інтерфейсами.</summary>
public sealed record NetworkMetrics(double SentBytesPerSecond, double ReceivedBytesPerSecond);
