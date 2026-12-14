using SystemMonitor.Core.Models;

namespace SystemMonitor.Core.Services;

/// <summary>Температурні датчики системи.</summary>
public interface ITemperatureService
{
    TemperatureMetrics Read();
}

/// <summary>Стан батареї.</summary>
public interface IBatteryService
{
    BatteryMetrics Read();
}

/// <summary>Стан накопичувачів (S.M.A.R.T.). Виклик важкий — виконувати поза UI-потоком.</summary>
public interface IDiskHealthService
{
    IReadOnlyList<DiskHealthInfo> ReadAll();
}
