using Avalonia.Media;

namespace SystemMonitor.App.ViewModels;

/// <summary>Пара «назва — значення» у картці диска.</summary>
public sealed record InfoRow(string Label, string Value);

/// <summary>Рядок таблиці атрибутів S.M.A.R.T.</summary>
public sealed record AttributeRow(string Id, string Name, string Current, string Worst, string Threshold, string Raw);

/// <summary>Готова до показу картка одного накопичувача.</summary>
public sealed record DiskCard(
    string Title,
    string Subtitle,
    string StatusText,
    IBrush StatusBrush,
    string TemperatureText,
    IReadOnlyList<InfoRow> Fields,
    IReadOnlyList<AttributeRow> Attributes,
    string Source,
    string? Note)
{
    public bool HasTemperature => !string.IsNullOrEmpty(TemperatureText);
    public bool HasAttributes => Attributes.Count > 0;
    public bool HasNote => !string.IsNullOrEmpty(Note);
}
