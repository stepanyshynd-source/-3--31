using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using SystemMonitor.Core.Models;
using SystemMonitor.Core.Services;

namespace SystemMonitor.App.ViewModels;

/// <summary>Вкладка «Налаштування»: інтервал оновлення та розмір таблиці процесів.</summary>
public partial class SettingsViewModel : ViewModelBase
{
    private static readonly int[] AllowedIntervals = { 1, 2, 5 };
    private static readonly int[] AllowedRows = { 50, 100, 200 };

    private readonly ISettingsService _store;

    /// <summary>Виникає після кожної зміни (і збереження) налаштувань.</summary>
    public event EventHandler? Changed;

    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(IsInterval1))]
    [NotifyPropertyChangedFor(nameof(IsInterval2))]
    [NotifyPropertyChangedFor(nameof(IsInterval5))]
    private int _intervalSeconds;

    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(IsRows50))]
    [NotifyPropertyChangedFor(nameof(IsRows100))]
    [NotifyPropertyChangedFor(nameof(IsRows200))]
    private int _maxProcessRows;

    public bool IsInterval1 => IntervalSeconds == 1;
    public bool IsInterval2 => IntervalSeconds == 2;
    public bool IsInterval5 => IntervalSeconds == 5;
    public bool IsRows50 => MaxProcessRows == 50;
    public bool IsRows100 => MaxProcessRows == 100;
    public bool IsRows200 => MaxProcessRows == 200;

    /// <summary>Де лежить файл налаштувань (показуємо користувачу).</summary>
    public string FilePath => _store.FilePath;

    public SettingsViewModel(ISettingsService store)
    {
        _store = store;
        var saved = store.Load();

        // Значення з файлу перевіряємо: його могли відредагувати вручну.
        _intervalSeconds = AllowedIntervals.Contains(saved.UpdateIntervalSeconds) ? saved.UpdateIntervalSeconds : 1;
        _maxProcessRows = AllowedRows.Contains(saved.MaxProcessRows) ? saved.MaxProcessRows : 100;
    }

    [RelayCommand]
    private void SetInterval(string seconds)
    {
        IntervalSeconds = int.Parse(seconds);
        Persist();
    }

    [RelayCommand]
    private void SetMaxRows(string rows)
    {
        MaxProcessRows = int.Parse(rows);
        Persist();
    }

    private void Persist()
    {
        _store.Save(new AppSettings
        {
            UpdateIntervalSeconds = IntervalSeconds,
            MaxProcessRows = MaxProcessRows
        });
        Changed?.Invoke(this, EventArgs.Empty);
    }
}
