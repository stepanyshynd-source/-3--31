using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using SystemMonitor.Core.Models;
using SystemMonitor.Core.Services;

namespace SystemMonitor.App.ViewModels;

/// <summary>Вкладка «Процеси»: оновлення списку, пошук і сортування.</summary>
public partial class ProcessesViewModel : ViewModelBase
{
    private int _maxRows = 100;

    /// <summary>Скільки рядків показувати (з налаштувань).</summary>
    public int MaxRows
    {
        get => _maxRows;
        set
        {
            if (_maxRows == value) return;
            _maxRows = value;
            ApplyView();
        }
    }

    private enum SortKey { Cpu, Memory, Name, Pid }

    private readonly IProcessMonitorService _service;
    private IReadOnlyList<ProcessInfo> _all = Array.Empty<ProcessInfo>();
    private SortKey _sortKey = SortKey.Cpu;
    private bool _descending = true;
    private bool _busy;
    private bool _loaded;

    [ObservableProperty] private string _searchText = "";
    [ObservableProperty] private IReadOnlyList<ProcessRow> _rows = Array.Empty<ProcessRow>();
    [ObservableProperty] private bool _hasRows;
    [ObservableProperty] private string _emptyText = "Завантаження…";
    [ObservableProperty] private string _countText = "";
    [ObservableProperty] private string _nameHeader = "";
    [ObservableProperty] private string _pidHeader = "";
    [ObservableProperty] private string _cpuHeader = "";
    [ObservableProperty] private string _memoryHeader = "";

    public ProcessesViewModel(IProcessMonitorService service)
    {
        _service = service;
        UpdateHeaders();
    }

    /// <summary>Читає процеси у фоновому потоці (щоб не гальмувати UI) і оновлює таблицю.</summary>
    public async Task RefreshAsync()
    {
        if (_busy) return; // попереднє оновлення ще триває
        _busy = true;
        try
        {
            _all = await Task.Run(() => _service.GetProcesses());
            _loaded = true;
            ApplyView(); // після await ми знову в UI-потоці
        }
        catch (Exception ex)
        {
            EmptyText = $"Помилка читання процесів: {ex.Message}";
        }
        finally
        {
            _busy = false;
        }
    }

    // Пошук застосовується миттєво, без очікування наступного тіку таймера.
    partial void OnSearchTextChanged(string value) => ApplyView();

    /// <summary>Клік по заголовку: той самий стовпець → змінити напрям, інший → обрати його.</summary>
    [RelayCommand]
    private void Sort(string key)
    {
        var newKey = Enum.Parse<SortKey>(key);
        if (newKey == _sortKey)
        {
            _descending = !_descending;
        }
        else
        {
            _sortKey = newKey;
            _descending = newKey is SortKey.Cpu or SortKey.Memory; // числа — від більшого, текст і PID — від меншого
        }

        UpdateHeaders();
        ApplyView();
    }

    private void ApplyView()
    {
        if (!_loaded) return;

        IEnumerable<ProcessInfo> query = _all;

        var search = SearchText?.Trim();
        if (!string.IsNullOrEmpty(search))
        {
            query = query.Where(p =>
                p.Name.Contains(search, StringComparison.OrdinalIgnoreCase) ||
                p.Pid.ToString().Contains(search));
        }

        IOrderedEnumerable<ProcessInfo> ordered = _sortKey switch
        {
            SortKey.Name => _descending
                ? query.OrderByDescending(p => p.Name, StringComparer.OrdinalIgnoreCase)
                : query.OrderBy(p => p.Name, StringComparer.OrdinalIgnoreCase),
            SortKey.Pid => _descending
                ? query.OrderByDescending(p => p.Pid)
                : query.OrderBy(p => p.Pid),
            SortKey.Memory => _descending
                ? query.OrderByDescending(p => p.MemoryBytes)
                : query.OrderBy(p => p.MemoryBytes),
            _ => _descending
                ? query.OrderByDescending(p => p.CpuPercent).ThenByDescending(p => p.MemoryBytes)
                : query.OrderBy(p => p.CpuPercent).ThenBy(p => p.MemoryBytes),
        };

        var matched = ordered.ToList();
        Rows = matched.Take(MaxRows)
                      .Select(p => new ProcessRow(p.Name, p.Pid, $"{p.CpuPercent:F1} %", FormatMemory(p.MemoryBytes)))
                      .ToList();

        HasRows = Rows.Count > 0;
        EmptyText = "Нічого не знайдено";
        CountText = matched.Count > MaxRows
            ? $"Показано {Rows.Count} з {matched.Count}"
            : $"Процесів: {matched.Count}";
    }

    private void UpdateHeaders()
    {
        string Arrow(SortKey k) => _sortKey == k ? (_descending ? " ▼" : " ▲") : "";

        NameHeader = "ПРОЦЕС" + Arrow(SortKey.Name);
        PidHeader = "PID" + Arrow(SortKey.Pid);
        CpuHeader = "CPU" + Arrow(SortKey.Cpu);
        MemoryHeader = "ПАМ'ЯТЬ" + Arrow(SortKey.Memory);
    }

    private static string FormatMemory(long bytes)
    {
        double mb = bytes / 1024.0 / 1024.0;
        return mb >= 1024 ? $"{mb / 1024:F1} ГБ" : $"{mb:F0} МБ";
    }
}
