namespace SystemMonitor.App.ViewModels;

/// <summary>Форматування розмірів і швидкостей для показу в інтерфейсі.</summary>
public static class Formatters
{
    private static readonly string[] Units = { "Б", "КБ", "МБ", "ГБ", "ТБ" };

    public static string Bytes(double bytes)
    {
        double value = Math.Max(0, bytes);
        int unit = 0;
        while (value >= 1024 && unit < Units.Length - 1)
        {
            value /= 1024;
            unit++;
        }

        // Байти й кілобайти — без дробової частини, більші одиниці — з однією цифрою.
        return $"{value.ToString(unit < 2 ? "F0" : "F1")} {Units[unit]}";
    }

    public static string Speed(double bytesPerSecond) => Bytes(bytesPerSecond) + "/с";
}
