using SystemMonitor.Core.Models;

namespace SystemMonitor.Core.Services;

/// <summary>Збереження та читання налаштувань користувача.</summary>
public interface ISettingsService
{
    /// <summary>Шлях до файлу налаштувань.</summary>
    string FilePath { get; }

    AppSettings Load();
    void Save(AppSettings settings);
}
