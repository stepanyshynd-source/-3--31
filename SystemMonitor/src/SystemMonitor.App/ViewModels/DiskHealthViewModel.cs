using Avalonia.Media;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using SystemMonitor.Core.Models;
using SystemMonitor.Core.Services;

namespace SystemMonitor.App.ViewModels;

/// <summary>Вкладка «Стан дисків» (аналог CrystalDiskInfo).</summary>
public partial class DiskHealthViewModel : ViewModelBase
{
    private static readonly TimeSpan AutoRefresh = TimeSpan.FromMinutes(1);

    private readonly IDiskHealthService _service;
    private bool _busy;
    private DateTime _lastRefresh = DateTime.MinValue;

    [ObservableProperty] private IReadOnlyList<DiskCard> _disks = Array.Empty<DiskCard>();
    [ObservableProperty] private bool _hasDisks;
    [ObservableProperty] private bool _isLoading;
    [ObservableProperty] private string _statusText = "Завантаження…";

    public DiskHealthViewModel(IDiskHealthService service) => _service = service;

    /// <summary>Читає диски у фоновому потоці (smartctl може працювати кілька секунд).</summary>
    public async Task RefreshAsync()
    {
        if (_busy) return;
        _busy = true;
        IsLoading = true;
        try
        {
            var infos = await Task.Run(() => _service.ReadAll());
            Disks = infos.Select(ToCard).ToList();
            HasDisks = Disks.Count > 0;
            _lastRefresh = DateTime.Now;
            StatusText = HasDisks
                ? $"Знайдено накопичувачів: {Disks.Count} · оновлено {_lastRefresh:HH:mm:ss}"
                : "Накопичувачі не знайдено. Встановіть smartmontools і запустіть застосунок з правами адміністратора.";
        }
        catch (Exception ex)
        {
            StatusText = $"Помилка читання дисків: {ex.Message}";
        }
        finally
        {
            _busy = false;
            IsLoading = false;
        }
    }

    /// <summary>Автооновлення раз на хвилину, поки вкладка відкрита.</summary>
    public void RefreshIfStale()
    {
        if (DateTime.Now - _lastRefresh > AutoRefresh) _ = RefreshAsync();
    }

    [RelayCommand]
    private Task Reload() => RefreshAsync();

    private static DiskCard ToCard(DiskHealthInfo d)
    {
        var fields = new List<InfoRow>();
        void Add(string label, string? value)
        {
            if (!string.IsNullOrWhiteSpace(value)) fields.Add(new InfoRow(label, value));
        }

        Add("Пристрій", d.Device);
        Add("Прошивка", d.Firmware);
        Add("Серійний номер", d.Serial);
        Add("Інтерфейс", d.Interface);
        Add("Тип", d.MediaType);
        if (d.PowerOnHours is { } hours) Add("Години роботи", $"{hours:N0} год (≈ {hours / 24.0:N0} діб)");
        if (d.PowerCycles is { } cycles) Add("Кількість вмикань", cycles.ToString("N0"));
        if (d.UnsafeShutdowns is { } unsafeOff) Add("Небезпечних вимкнень", unsafeOff.ToString("N0"));
        if (d.PercentUsed is { } used) Add("Використано ресурсу", $"{used:F0} %");
        if (d.TotalBytesWritten is { } written) Add("Записано всього", Formatters.Bytes(written));
        if (d.TotalBytesRead is { } read) Add("Прочитано всього", Formatters.Bytes(read));
        Add("Джерело даних", d.Source);

        var subtitle = string.Join(" · ", new[]
        {
            d.Interface,
            d.SizeBytes > 0 ? Formatters.Bytes(d.SizeBytes) : null,
            d.MediaType
        }.Where(s => !string.IsNullOrEmpty(s)));

        var (statusText, color) = d.Status switch
        {
            DiskHealthStatus.Good => ("Добре", "#6FBF8E"),
            DiskHealthStatus.Caution => ("Увага", "#D2A24C"),
            DiskHealthStatus.Bad => ("Тривога", "#D0605E"),
            _ => ("Невідомо", "#A19B90")
        };

        var attributes = d.Attributes
            .Select(a => new AttributeRow(
                a.Id.ToString(),
                a.Name,
                a.Value?.ToString() ?? "—",
                a.Worst?.ToString() ?? "—",
                a.Threshold?.ToString() ?? "—",
                a.Raw))
            .ToList();

        return new DiskCard(
            Title: d.Model,
            Subtitle: subtitle,
            StatusText: statusText,
            StatusBrush: Brush.Parse(color),
            TemperatureText: d.TemperatureC is { } t ? $"{t:F0} °C" : "",
            Fields: fields,
            Attributes: attributes,
            Source: d.Source,
            Note: d.Note);
    }
}
