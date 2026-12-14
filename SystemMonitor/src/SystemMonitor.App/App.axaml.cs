using Avalonia;
using Avalonia.Controls.ApplicationLifetimes;
using Avalonia.Markup.Xaml;
using Microsoft.Extensions.DependencyInjection;
using SystemMonitor.App.ViewModels;
using SystemMonitor.App.Views;
using SystemMonitor.Core.Services;

namespace SystemMonitor.App;

public partial class App : Application
{
    public override void Initialize() => AvaloniaXamlLoader.Load(this);

    // Composition root: єдине місце, де інтерфейси зв'язуються з реалізаціями.
    public override void OnFrameworkInitializationCompleted()
    {
        var services = new ServiceCollection();

        // Core
        services.AddSingleton<ISystemMonitorService>(_ => SystemMonitorServiceFactory.Create());
        services.AddSingleton<IProcessMonitorService, ProcessMonitorService>();
        services.AddSingleton<ISettingsService>(_ => new JsonSettingsService());
        services.AddSingleton<ITemperatureService>(_ => HardwareServiceFactory.CreateTemperature());
        services.AddSingleton<IBatteryService>(_ => HardwareServiceFactory.CreateBattery());
        services.AddSingleton<IDiskHealthService>(sp =>
            HardwareServiceFactory.CreateDiskHealth(sp.GetRequiredService<ITemperatureService>()));

        // ViewModels
        services.AddSingleton<SettingsViewModel>();
        services.AddSingleton<ProcessesViewModel>();
        services.AddSingleton<SensorsViewModel>();
        services.AddSingleton<DiskHealthViewModel>();
        services.AddSingleton<MainViewModel>();

        var provider = services.BuildServiceProvider();

        if (ApplicationLifetime is IClassicDesktopStyleApplicationLifetime desktop)
        {
            desktop.MainWindow = new MainWindow
            {
                DataContext = provider.GetRequiredService<MainViewModel>()
            };
        }

        base.OnFrameworkInitializationCompleted();
    }
}
