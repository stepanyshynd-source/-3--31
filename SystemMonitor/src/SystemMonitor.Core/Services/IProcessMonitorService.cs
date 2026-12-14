using SystemMonitor.Core.Models;

namespace SystemMonitor.Core.Services;

/// <summary>
/// Кросплатформова абстракція списку процесів. Реалізація stateful:
/// % CPU рахується за різницею часу процесора між двома викликами.
/// </summary>
public interface IProcessMonitorService
{
    /// <summary>Повертає поточний список процесів. Метод важкий — викликати поза UI-потоком.</summary>
    IReadOnlyList<ProcessInfo> GetProcesses();
}
