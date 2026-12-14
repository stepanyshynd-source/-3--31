using System.Globalization;

namespace SystemMonitor.Core.Services.Platforms;

/// <summary>Читання значень із псевдофайлів Linux (/sys).</summary>
internal static class SysFs
{
    public static string? Text(string path)
    {
        try { return File.ReadAllText(path).Trim(); }
        catch { return null; }
    }

    public static double? Number(string path) =>
        double.TryParse(Text(path), NumberStyles.Float, CultureInfo.InvariantCulture, out var value) ? value : null;
}
