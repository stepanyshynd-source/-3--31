using System.Text.Json;
using SystemMonitor.Core.Models;

namespace SystemMonitor.Core.Services;

/// <summary>Зберігає налаштування у JSON у теці даних програми поточного користувача.</summary>
public sealed class JsonSettingsService : ISettingsService
{
    private static readonly JsonSerializerOptions Options = new() { WriteIndented = true };

    public string FilePath { get; }

    public JsonSettingsService(string? filePath = null)
    {
        FilePath = filePath ?? Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData),
            "SystemMonitor", "settings.json");
    }

    /// <summary>Якщо файлу немає або він пошкоджений — повертає налаштування за замовчуванням.</summary>
    public AppSettings Load()
    {
        try
        {
            if (!File.Exists(FilePath)) return new AppSettings();
            return JsonSerializer.Deserialize<AppSettings>(File.ReadAllText(FilePath)) ?? new AppSettings();
        }
        catch
        {
            return new AppSettings();
        }
    }

    /// <summary>Збереження «за можливістю»: помилка запису не повинна валити програму.</summary>
    public void Save(AppSettings settings)
    {
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(FilePath)!);
            File.WriteAllText(FilePath, JsonSerializer.Serialize(settings, Options));
        }
        catch
        {
            // ігноруємо: наприклад, тека лише для читання
        }
    }
}
