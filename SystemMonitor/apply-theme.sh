#!/usr/bin/env bash
# Запускати з папки SystemMonitor (де SystemMonitor.sln).
# Поруч зі скриптом (або в цій же папці) має лежати background.jpg
#   bash apply-theme.sh
set -e

[ -f SystemMonitor.sln ] || { echo "Помилка: запустіть у папці SystemMonitor (де є SystemMonitor.sln)."; exit 1; }

APP=src/SystemMonitor.App
CSPROJ=$APP/SystemMonitor.App.csproj
mkdir -p "$APP/Assets"

# ---------- 1. Фонове зображення ----------
if [ -f background.jpg ]; then
  cp background.jpg "$APP/Assets/background.jpg"
elif [ ! -f "$APP/Assets/background.jpg" ]; then
  echo "Помилка: покладіть background.jpg у папку SystemMonitor і запустіть знову."
  exit 1
fi

# Ресурси Assets мають бути вбудовані в додаток
grep -q 'AvaloniaResource Include="Assets' "$CSPROJ" || \
  perl -0pi -e 's#</Project>#  <ItemGroup>\n    <AvaloniaResource Include="Assets\\**" />\n  </ItemGroup>\n</Project>#' "$CSPROJ"

# ---------- 2. Шрифт Inter (вбудований, однаковий на Windows/Linux/macOS) ----------
grep -q 'Avalonia.Fonts.Inter' "$CSPROJ" || dotnet add "$APP" package Avalonia.Fonts.Inter
grep -q 'WithInterFont' "$APP/Program.cs" || \
  perl -0pi -e 's/\.UsePlatformDetect\(\)/.UsePlatformDetect()\n            .WithInterFont()/' "$APP/Program.cs"

# ---------- 3. Тема ----------
cat > $APP/App.axaml <<'EOF'
<Application xmlns="https://github.com/avaloniaui"
             xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
             x:Class="SystemMonitor.App.App"
             RequestedThemeVariant="Light">
  <Application.Styles>
    <FluentTheme />
  </Application.Styles>
</Application>
EOF

# ---------- 4. Графік у стилі теми ----------
cat > $APP/Controls/SparklineChart.cs <<'EOF'
using Avalonia;
using Avalonia.Controls;
using Avalonia.Media;

namespace SystemMonitor.App.Controls;

/// <summary>
/// Згладжений графік реального часу: крива, градієнтна заливка, світла сітка
/// і маркер поточного значення. Найновіше значення — біля правого краю.
/// </summary>
public class SparklineChart : Control
{
    public static readonly StyledProperty<IReadOnlyList<double>?> ValuesProperty =
        AvaloniaProperty.Register<SparklineChart, IReadOnlyList<double>?>(nameof(Values));

    public static readonly StyledProperty<IBrush?> StrokeProperty =
        AvaloniaProperty.Register<SparklineChart, IBrush?>(nameof(Stroke), Brushes.SteelBlue);

    public static readonly StyledProperty<double> MaximumProperty =
        AvaloniaProperty.Register<SparklineChart, double>(nameof(Maximum), 100.0);

    public static readonly StyledProperty<int> CapacityProperty =
        AvaloniaProperty.Register<SparklineChart, int>(nameof(Capacity), 60);

    static SparklineChart()
    {
        AffectsRender<SparklineChart>(ValuesProperty, StrokeProperty, MaximumProperty, CapacityProperty);
    }

    public IReadOnlyList<double>? Values { get => GetValue(ValuesProperty); set => SetValue(ValuesProperty, value); }
    public IBrush? Stroke { get => GetValue(StrokeProperty); set => SetValue(StrokeProperty, value); }
    public double Maximum { get => GetValue(MaximumProperty); set => SetValue(MaximumProperty, value); }
    public int Capacity { get => GetValue(CapacityProperty); set => SetValue(CapacityProperty, value); }

    public override void Render(DrawingContext context)
    {
        double w = Bounds.Width, h = Bounds.Height;
        if (w <= 0 || h <= 0) return;

        // М'яка тепла сітка: 25 / 50 / 75 %
        var gridPen = new Pen(new SolidColorBrush(Color.FromArgb(22, 43, 42, 51)), 1);
        for (int i = 1; i < 4; i++)
            context.DrawLine(gridPen, new Point(0, h * i / 4), new Point(w, h * i / 4));

        var values = Values;
        if (values is null || values.Count < 2 || Maximum <= 0) return;

        // Невеликий відступ справа, щоб маркер не обрізався
        double usableW = w - 8;
        double step = usableW / Math.Max(1, Capacity - 1);
        int n = values.Count;

        var pts = new Point[n];
        for (int i = 0; i < n; i++)
            pts[i] = new Point(usableW - (n - 1 - i) * step,
                               h - Math.Clamp(values[i] / Maximum, 0, 1) * h);

        // Згладжена крива: контрольні точки по середині між сусідніми точками
        void Trace(StreamGeometryContext ctx)
        {
            for (int i = 1; i < n; i++)
            {
                double cx = (pts[i - 1].X + pts[i].X) / 2;
                ctx.CubicBezierTo(new Point(cx, pts[i - 1].Y), new Point(cx, pts[i].Y), pts[i]);
            }
        }

        var line = new StreamGeometry();
        using (var ctx = line.Open())
        {
            ctx.BeginFigure(pts[0], false);
            Trace(ctx);
            ctx.EndFigure(false);
        }

        var area = new StreamGeometry();
        using (var ctx = area.Open())
        {
            ctx.BeginFigure(pts[0], true);
            Trace(ctx);
            ctx.LineTo(new Point(pts[n - 1].X, h));
            ctx.LineTo(new Point(pts[0].X, h));
            ctx.EndFigure(true);
        }

        if (Stroke is ISolidColorBrush solid)
        {
            var c = solid.Color;
            var fill = new LinearGradientBrush
            {
                StartPoint = new RelativePoint(0, 0, RelativeUnit.Relative),
                EndPoint = new RelativePoint(0, 1, RelativeUnit.Relative),
                GradientStops =
                {
                    new GradientStop(Color.FromArgb(95, c.R, c.G, c.B), 0),
                    new GradientStop(Color.FromArgb(0, c.R, c.G, c.B), 1)
                }
            };
            context.DrawGeometry(fill, null, area);
        }

        var pen = new Pen(Stroke, 2.5, lineCap: PenLineCap.Round, lineJoin: PenLineJoin.Round);
        context.DrawGeometry(null, pen, line);

        // Маркер поточного значення
        context.DrawEllipse(Brushes.White, new Pen(Stroke, 2.5), pts[n - 1], 4.5, 4.5);
    }
}
EOF

# ---------- 5. Вікно ----------
cat > $APP/Views/MainWindow.axaml <<'EOF'
<Window xmlns="https://github.com/avaloniaui"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        xmlns:vm="using:SystemMonitor.App.ViewModels"
        xmlns:controls="using:SystemMonitor.App.Controls"
        x:Class="SystemMonitor.App.Views.MainWindow"
        x:DataType="vm:MainViewModel"
        Title="System Monitor"
        Width="960" Height="560" MinWidth="740" MinHeight="470"
        FontFamily="Inter, SF Pro Display, Segoe UI, Helvetica Neue, sans-serif">

  <!-- Фонове зображення (Assets/background.jpg) -->
  <Window.Background>
    <ImageBrush Source="avares://SystemMonitor.App/Assets/background.jpg" Stretch="UniformToFill"/>
  </Window.Background>

  <Window.Styles>
    <!-- ===== Картки: «молочне скло» ===== -->
    <Style Selector="Border.card">
      <Setter Property="Background" Value="#D9FCFAF5"/>
      <Setter Property="BorderBrush" Value="#B3FFFFFF"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="CornerRadius" Value="20"/>
      <Setter Property="Padding" Value="24"/>
      <Setter Property="BoxShadow" Value="0 10 32 0 #16403A30"/>
    </Style>

    <!-- ===== Типографіка ===== -->
    <Style Selector="TextBlock.title">
      <Setter Property="Foreground" Value="#2B2A33"/>
      <Setter Property="FontSize" Value="26"/>
      <Setter Property="FontWeight" Value="Medium"/>
    </Style>
    <Style Selector="TextBlock.subtitle">
      <Setter Property="Foreground" Value="#8C867C"/>
      <Setter Property="FontSize" Value="13"/>
    </Style>
    <Style Selector="TextBlock.caption">
      <Setter Property="Foreground" Value="#8C867C"/>
      <Setter Property="FontSize" Value="12"/>
      <Setter Property="FontWeight" Value="Medium"/>
      <Setter Property="LetterSpacing" Value="1.2"/>
    </Style>
    <Style Selector="TextBlock.value">
      <Setter Property="Foreground" Value="#2B2A33"/>
      <Setter Property="FontSize" Value="46"/>
      <Setter Property="FontWeight" Value="Light"/>
    </Style>

    <!-- ===== Мітка-«чіп» ===== -->
    <Style Selector="Border.chip">
      <Setter Property="Background" Value="#F1EBE0"/>
      <Setter Property="CornerRadius" Value="12"/>
      <Setter Property="Padding" Value="12,5"/>
      <Setter Property="HorizontalAlignment" Value="Left"/>
    </Style>
    <Style Selector="Border.chip TextBlock">
      <Setter Property="Foreground" Value="#5A5650"/>
      <Setter Property="FontSize" Value="12"/>
    </Style>

    <!-- ===== Кнопки-«пілюлі» ===== -->
    <Style Selector="Button.pill">
      <Setter Property="Background" Value="#99FFFFFF"/>
      <Setter Property="Foreground" Value="#5A5650"/>
      <Setter Property="BorderBrush" Value="#CCEDE6DA"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="CornerRadius" Value="20"/>
      <Setter Property="Padding" Value="18,8"/>
      <Setter Property="FontSize" Value="13"/>
      <Setter Property="FontWeight" Value="Medium"/>
    </Style>
    <Style Selector="Button.pill:pointerover /template/ ContentPresenter#PART_ContentPresenter">
      <Setter Property="Background" Value="#F2FFFFFF"/>
      <Setter Property="BorderBrush" Value="#E3D9C8"/>
      <Setter Property="Foreground" Value="#2B2A33"/>
    </Style>
    <Style Selector="Button.pill:pressed /template/ ContentPresenter#PART_ContentPresenter">
      <Setter Property="Background" Value="#F1EBE0"/>
    </Style>

    <!-- Активна вкладка навігації -->
    <Style Selector="Button.pill.active">
      <Setter Property="Background" Value="#2B2A33"/>
      <Setter Property="Foreground" Value="#FFFFFF"/>
      <Setter Property="BorderBrush" Value="#2B2A33"/>
    </Style>
    <Style Selector="Button.pill.active /template/ ContentPresenter#PART_ContentPresenter">
      <Setter Property="Background" Value="#2B2A33"/>
      <Setter Property="Foreground" Value="#FFFFFF"/>
    </Style>
    <Style Selector="Button.pill.active:pointerover /template/ ContentPresenter#PART_ContentPresenter">
      <Setter Property="Background" Value="#3D3B47"/>
      <Setter Property="Foreground" Value="#FFFFFF"/>
    </Style>
  </Window.Styles>

  <Grid Margin="28" RowDefinitions="Auto,Auto,*">

    <!-- ===== Шапка ===== -->
    <Grid Grid.Row="0" ColumnDefinitions="*,Auto">
      <StackPanel Grid.Column="0" Spacing="2">
        <TextBlock Classes="title" Text="System Monitor"/>
        <TextBlock Classes="subtitle" Text="Моніторинг системних ресурсів · оновлення щосекунди"/>
      </StackPanel>

      <!-- Кнопки-заглушки (функціонал буде додано пізніше) -->
      <StackPanel Grid.Column="1" Orientation="Horizontal" Spacing="8" VerticalAlignment="Center">
        <Button Classes="pill" Content="Пауза" ToolTip.Tip="Незабаром"/>
        <Button Classes="pill" Content="Експорт" ToolTip.Tip="Незабаром"/>
        <Button Classes="pill" Content="Налаштування" ToolTip.Tip="Незабаром"/>
      </StackPanel>
    </Grid>

    <!-- ===== Навігація (заглушки) ===== -->
    <StackPanel Grid.Row="1" Orientation="Horizontal" Spacing="8" Margin="0,22,0,20">
      <Button Classes="pill active" Content="Огляд"/>
      <Button Classes="pill" Content="Диск" ToolTip.Tip="Незабаром"/>
      <Button Classes="pill" Content="Мережа" ToolTip.Tip="Незабаром"/>
      <Button Classes="pill" Content="Процеси" ToolTip.Tip="Незабаром"/>
    </StackPanel>

    <!-- ===== Картки ===== -->
    <Grid Grid.Row="2" ColumnDefinitions="*,*" ColumnSpacing="20">

      <!-- CPU -->
      <Border Grid.Column="0" Classes="card">
        <Grid RowDefinitions="Auto,Auto,*,Auto" RowSpacing="6">
          <TextBlock Grid.Row="0" Classes="caption" Text="ПРОЦЕСОР · CPU"/>
          <TextBlock Grid.Row="1" Classes="value">
            <Run Text="{Binding CpuUsage, StringFormat='{}{0:F1}'}"/>
            <Run Text=" %" FontSize="20" Foreground="#9A948A"/>
          </TextBlock>
          <controls:SparklineChart Grid.Row="2" Margin="0,10,0,14"
                                   Values="{Binding CpuHistory}"
                                   Stroke="#6A9FA0" Maximum="100" Capacity="60"/>
          <Border Grid.Row="3" Classes="chip">
            <TextBlock Text="{Binding CpuCores, StringFormat='Логічних ядер: {0}'}"/>
          </Border>
        </Grid>
      </Border>

      <!-- RAM -->
      <Border Grid.Column="1" Classes="card">
        <Grid RowDefinitions="Auto,Auto,*,Auto" RowSpacing="6">
          <TextBlock Grid.Row="0" Classes="caption" Text="ОПЕРАТИВНА ПАМ'ЯТЬ · RAM"/>
          <TextBlock Grid.Row="1" Classes="value">
            <Run Text="{Binding MemoryUsage, StringFormat='{}{0:F1}'}"/>
            <Run Text=" %" FontSize="20" Foreground="#9A948A"/>
          </TextBlock>
          <controls:SparklineChart Grid.Row="2" Margin="0,10,0,14"
                                   Values="{Binding MemoryHistory}"
                                   Stroke="#C08A62" Maximum="100" Capacity="60"/>
          <Border Grid.Row="3" Classes="chip">
            <TextBlock Text="{Binding MemoryDetails, StringFormat='Використано: {0}'}"/>
          </Border>
        </Grid>
      </Border>

    </Grid>
  </Grid>
</Window>
EOF

echo "Тему застосовано. Збірка..."
dotnet build && dotnet run --project $APP
