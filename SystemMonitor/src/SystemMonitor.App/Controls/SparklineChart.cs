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
