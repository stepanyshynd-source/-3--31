namespace SystemMonitor.Core.Models;

/// <summary>Налаштування користувача, що зберігаються у JSON.</summary>
public sealed class AppSettings
{
    /// <summary>Інтервал оновлення метрик, секунди (1, 2 або 5).</summary>
    public int UpdateIntervalSeconds { get; set; } = 1;

    /// <summary>Максимум рядків у таблиці процесів (50, 100 або 200).</summary>
    public int MaxProcessRows { get; set; } = 100;
}
