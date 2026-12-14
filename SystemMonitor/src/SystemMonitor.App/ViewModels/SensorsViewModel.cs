using CommunityToolkit.Mvvm.ComponentModel;
using SystemMonitor.Core.Models;
using SystemMonitor.Core.Services;

namespace SystemMonitor.App.ViewModels;

/// <summary>Вкладки «Температура» та «Батарея». Читання йде у фоні, щоб не гальмувати інтерфейс.</summary>
public partial class SensorsViewModel : ViewModelBase
{
    private const int BatteryEveryNTicks = 5; // батарея змінюється повільно — читаємо рідше

    private readonly ITemperatureService _temperature;
    private readonly IBatteryService _battery;
    private readonly HistorySeries _cpuTempSeries = new();

    private bool _busy;
    private int _tick;
    private bool _forceBattery = true;

    // ---- Температура ----
    [ObservableProperty] private string _cpuTempText = "—";
    [ObservableProperty] private string _cpuTempStatus = "";
    [ObservableProperty] private IReadOnlyList<double> _cpuTempHistory = Array.Empty<double>();
    [ObservableProperty] private string _tempMin = "—";
    [ObservableProperty] private string _tempAvg = "—";
    [ObservableProperty] private string _tempMax = "—";
    [ObservableProperty] private IReadOnlyList<SensorRow> _sensorRows = Array.Empty<SensorRow>();
    [ObservableProperty] private bool _hasSensors;

    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(HasTempNote))]
    private string? _tempNote;

    public bool HasTempNote => !string.IsNullOrEmpty(TempNote);

    // ---- Батарея ----
    [ObservableProperty] private bool _hasBattery;
    [ObservableProperty] private double _batteryPercent;
    [ObservableProperty] private string _batteryPercentText = "—";
    [ObservableProperty] private string _batteryStateText = "—";
    [ObservableProperty] private string _batteryTimeText = "";
    [ObservableProperty] private string _batteryCycles = "—";
    [ObservableProperty] private double _batteryHealthPercent;
    [ObservableProperty] private string _batteryHealthText = "—";
    [ObservableProperty] private string _batteryCapacityText = "—";
    [ObservableProperty] private string _batteryTempText = "—";
    [ObservableProperty] private string _batteryVoltageText = "—";

    /// <summary>Останні значення — для експорту CSV.</summary>
    public double? LatestCpuTemp { get; private set; }
    public double? LatestBatteryPercent { get; private set; }

    public SensorsViewModel(ITemperatureService temperature, IBatteryService battery)
    {
        _temperature = temperature;
        _battery = battery;
    }

    /// <summary>Наступне оновлення обов'язково прочитає й батарею (наприклад, при відкритті вкладки).</summary>
    public void RequestBatteryRefresh() => _forceBattery = true;

    public async Task RefreshAsync()
    {
        if (_busy) return;
        _busy = true;
        try
        {
            bool readBattery = _forceBattery || _tick % BatteryEveryNTicks == 0;
            _forceBattery = false;
            _tick++;

            var (temp, battery) = await Task.Run(() => (_temperature.Read(), readBattery ? _battery.Read() : null));

            ApplyTemperature(temp);
            if (battery is not null) ApplyBattery(battery);
        }
        catch
        {
            // датчики не повинні валити застосунок
        }
        finally
        {
            _busy = false;
        }
    }

    private void ApplyTemperature(TemperatureMetrics t)
    {
        TempNote = t.Note;
        HasSensors = t.Sensors.Count > 0;
        SensorRows = t.Sensors.Take(60).Select(s => new SensorRow(s.Name, $"{s.Celsius:F1} °C")).ToList();

        LatestCpuTemp = t.CpuCelsius;
        if (t.CpuCelsius is { } cpu)
        {
            CpuTempText = $"{cpu:F0} °C";
            CpuTempStatus = cpu < 60 ? "Норма" : cpu < 80 ? "Тепло" : "Гаряче";
            CpuTempHistory = _cpuTempSeries.Add(cpu);
            TempMin = $"{_cpuTempSeries.Min:F0} °C";
            TempAvg = $"{_cpuTempSeries.Average:F0} °C";
            TempMax = $"{_cpuTempSeries.Max:F0} °C";
        }
        else
        {
            CpuTempText = "—";
            CpuTempStatus = "Немає даних";
        }
    }

    private void ApplyBattery(BatteryMetrics b)
    {
        HasBattery = b.IsPresent;
        LatestBatteryPercent = b.Percent;
        if (!b.IsPresent) return;

        BatteryPercent = b.Percent ?? 0;
        BatteryPercentText = b.Percent is { } p ? $"{p:F0} %" : "—";

        BatteryStateText = b.State switch
        {
            BatteryState.Charging => "Заряджається",
            BatteryState.Discharging => "Працює від батареї",
            BatteryState.Full => "Повністю заряджена",
            BatteryState.PluggedIn => "Підключено до живлення",
            _ => "—"
        };

        BatteryTimeText = b.TimeRemaining is { } time
            ? (b.State == BatteryState.Charging ? "До повного заряду: " : "Залишилось: ") + FormatDuration(time)
            : "";

        BatteryCycles = b.CycleCount?.ToString("N0") ?? "—";

        BatteryHealthPercent = b.HealthPercent ?? 0;
        BatteryHealthText = b.HealthPercent is { } h ? $"{h:F0} %" : "—";

        BatteryCapacityText = b.FullChargeCapacity is { } full && b.DesignCapacity is { } design
            ? $"{full:N0} / {design:N0} {b.CapacityUnit}"
            : "—";

        BatteryTempText = b.TemperatureC is { } t ? $"{t:F1} °C" : "—";
        BatteryVoltageText = b.VoltageV is { } v ? $"{v:F2} В" : "—";
    }

    private static string FormatDuration(TimeSpan time) =>
        time.TotalHours >= 1 ? $"{(int)time.TotalHours} год {time.Minutes} хв" : $"{Math.Max(1, time.Minutes)} хв";
}
