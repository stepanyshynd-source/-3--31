# System Monitor

Кросплатформовий десктопний застосунок для моніторингу системних ресурсів і діагностики апаратного забезпечення в реальному часі на **Windows**, **Linux** та **macOS**.

Побудований на **.NET 10** та **Avalonia UI** за архітектурою **MVVM** із чітким розділенням на бібліотеку ядра (`SystemMonitor.Core`), графічний застосунок (`SystemMonitor.App`) та набір тестів (`SystemMonitor.Tests`).

---

## Можливості

- **Огляд** — поточне завантаження CPU (%) і використання RAM (%) із графіками історії за останні 60 вимірів, статистикою (*Мін / Середнє / Макс*), кількістю логічних ядер та обсягом зайнятої пам'яті.
- **Диск** — відсоток і обсяг зайнятого/вільного дискового простору, а також швидкість читання й запису в реальному часі з окремими графіками, піковими та середніми значеннями.
- **Мережа** — швидкість отримання (`↓`) та надсилання (`↑`) даних, графіки активності, пік, середнє значення та підрахунок трафіку за сеанс (із фільтрацією віртуальних інтерфейсів на кшталт `lo`, `docker`, `veth`, `utun`, `vmnet` тощо).
- **Процеси** — список активних процесів (назва, PID, % CPU, пам'ять) із миттєвим пошуком за назвою або PID, сортуванням за будь-яким стовпцем і налаштовуваним лімітом рядків (`50`, `100` або `200`).
- **Температура** — температура процесора (°C) зі статусом (*Норма* / *Тепло* / *Гаряче*), графіком змін, статистикою та списком до 60 апаратних датчиків.
- **Батарея** — рівень заряду, стан живлення, оцінка часу роботи чи заряджання, кількість циклів, здоров'я батареї, поточна й паспортна ємність, температура та напруга.
- **Стан дисків (S.M.A.R.T.)** — детальна інформація про накопичувачі: модель, серійний номер, версія прошивки, інтерфейс, обсяг, статус здоров'я (*Good / Caution / Bad / Unknown*), температура, напрацювання в годинах, цикли вмикання, відсоток зносу, прочитані/записані дані та таблиця ATA-атрибутів.
- **Керування та експорт**:
  - Кнопка **Пауза / Продовжити** для призупинення опитування метрик.
  - **Експорт CSV** — збереження журналу вимірів (до 3600 останніх записів: час, CPU, RAM, диск, мережа, температура CPU, заряд батареї) у папку «Документи» у форматі `SystemMonitor_YYYYMMDD_HHmmss.csv`.
  - **Налаштування** — вибір інтервалу оновлення (`1 с`, `2 с`, `5 с`) і розміру таблиці процесів (`50`, `100`, `200`); параметри автоматично зберігаються у `settings.json`.

---

## Технології

- **Платформа:** .NET 10 (`net10.0`), C# (`Nullable` та `ImplicitUsings` увімкнено у [`Directory.Build.props`](Directory.Build.props))
- **UI-фреймворк:** Avalonia UI `12.1.6` (`Avalonia.Desktop`, `Avalonia.Themes.Fluent`, `Avalonia.Fonts.Inter`)
- **MVVM та DI:** `CommunityToolkit.Mvvm` `8.4.2`, `Microsoft.Extensions.DependencyInjection` `11.0.0`
- **Тестування:** `xUnit` `2.9.3`, `Microsoft.NET.Test.Sdk`, `coverlet.collector`

---

## Як збираються метрики по платформах

Усі сервіси підбираються автоматично під час запуску через [`SystemMonitorServiceFactory`](src/SystemMonitor.Core/Services/SystemMonitorServiceFactory.cs) та [`HardwareServiceFactory`](src/SystemMonitor.Core/Services/HardwareServiceFactory.cs):

| Метрика | Windows | Linux | macOS |
| :--- | :--- | :--- | :--- |
| **CPU та RAM** | `kernel32.dll` (`GetSystemTimes`, `GlobalMemoryStatusEx`) | `/proc/stat`, `/proc/meminfo`, `/proc/cpuinfo` | `libSystem.dylib` (Mach API `host_statistics`, `host_statistics64`, `sysctlbyname`) |
| **Диск I/O** | PDH (`\PhysicalDisk(_Total)\Disk Read/Write Bytes/sec`) | `/proc/diskstats` | `ioreg -c IOBlockStorageDriver` |
| **Місце на диску** | `System.IO.DriveInfo` | `System.IO.DriveInfo` | `System.IO.DriveInfo` |
| **Мережа** | `System.Net.NetworkInformation` | `System.Net.NetworkInformation` | `System.Net.NetworkInformation` |
| **Процеси** | `System.Diagnostics.Process` | `System.Diagnostics.Process` | `System.Diagnostics.Process` |
| **Температура** | WMI `MSAcpi_ThermalZoneTemperature` (PowerShell) | `/sys/class/hwmon`, `/sys/class/thermal` | `IOHIDEventSystem` (без прав `root`) |
| **Батарея** | `GetSystemPowerStatus` + WMI | `/sys/class/power_supply/BAT*` | `ioreg -rn AppleSmartBattery` |
| **Стан дисків** | `smartctl` або PowerShell `Get-PhysicalDisk` | `smartctl` або `/sys/block` + `hwmon` | `smartctl` або `system_profiler` |

> [!NOTE]
> - На **macOS** читання температур через непублічний `IOHIDEventSystem` можна вимкнути змінною середовища `SYSMON_NO_HID=1`.
> - Для отримання повної таблиці S.M.A.R.T. потрібна утиліта **`smartctl`** (`smartmontools`) та, за потреби доступу до сирих пристроїв, запуск із правами адміністратора (`sudo`). За відсутності `smartctl` застосунок автоматично використовує базові засоби ОС.

---

## Структура проєкту

```text
SystemMonitor/
├── Directory.Build.props
├── SystemMonitor.sln
├── src/
│   ├── SystemMonitor.Core/             # Ядро: моделі, інтерфейси, фабрики та платформні сервіси
│   │   ├── Models/                     # AppSettings, CpuMetrics, MemoryMetrics, DiskMetrics, ...
│   │   └── Services/
│   │       ├── Platforms/              # Реалізації для Windows, Linux, macOS, smartctl, NetworkSampler
│   │       └── ...                     # Фабрики, JsonSettingsService, ProcessMonitorService
│   └── SystemMonitor.App/              # Десктопний клієнт на Avalonia UI
│       ├── Assets/                     # Фонове зображення (background.jpg)
│       ├── Controls/                   # SparklineChart — кастомний графік реального часу
│       ├── ViewModels/                 # MainViewModel, ProcessesViewModel, SensorsViewModel, ...
│       └── Views/                      # XAML-представлення вкладок і головного вікна
├── tests/
│   └── SystemMonitor.Tests/            # Модульні та smoke-тести (xUnit)
└── publish/                            # Зібрані self-contained пакети (osx-arm64, osx-x64, win-x64, linux-x64)
```

---

## Вимоги та запуск з вихідного коду

### Передумови

- [.NET 10 SDK](https://dotnet.microsoft.com/)
- *(Опціонально)* `smartmontools` для розширеної S.M.A.R.T.-діагностики:
  - **macOS:** `brew install smartmontools`
  - **Linux (Debian/Ubuntu):** `sudo apt install smartmontools`
  - **Windows:** `winget install smartmontools`

### Запуск застосунку

```bash
dotnet run --project src/SystemMonitor.App
```

### Збірка та запуск тестів

```bash
dotnet build SystemMonitor.sln
dotnet test SystemMonitor.sln
```

### Публікація (self-contained)

Зібрати автономний виконуваний пакет (не потребує встановленого .NET на цільовому комп'ютері) можна для потрібного RID (`osx-arm64`, `osx-x64`, `win-x64`, `linux-x64`):

```bash
dotnet publish src/SystemMonitor.App -c Release -r <RID> --self-contained true -o publish/<RID>/SystemMonitor
```

Наприклад, для Apple Silicon:

```bash
dotnet publish src/SystemMonitor.App -c Release -r osx-arm64 --self-contained true -o publish/osx-arm64/SystemMonitor
```
