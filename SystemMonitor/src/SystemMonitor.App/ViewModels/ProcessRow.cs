namespace SystemMonitor.App.ViewModels;

/// <summary>Рядок таблиці процесів (вже відформатовані значення для показу).</summary>
public sealed record ProcessRow(string Name, int Pid, string Cpu, string Memory);
