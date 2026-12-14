namespace SystemMonitor.App.ViewModels;

/// <summary>Ковзне вікно останніх значень метрики + мін/середнє/макс.</summary>
public sealed class HistorySeries
{
    private readonly List<double> _values = new();
    private readonly int _capacity;

    public HistorySeries(int capacity = 60) => _capacity = capacity;

    /// <summary>Додає значення й повертає копію (нова колекція → оновлення графіка).</summary>
    public double[] Add(double value)
    {
        _values.Add(value);
        if (_values.Count > _capacity) _values.RemoveAt(0);
        return _values.ToArray();
    }

    public double Min => _values.Count == 0 ? 0 : _values.Min();
    public double Average => _values.Count == 0 ? 0 : _values.Average();
    public double Max => _values.Count == 0 ? 0 : _values.Max();
}
