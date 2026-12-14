using System.Runtime.InteropServices;
using System.Runtime.Versioning;

namespace SystemMonitor.Core.Services.Platforms;

/// <summary>
/// Обгортка над Windows PDH (pdh.dll) для лічильників продуктивності.
/// Використовуємо «English»-назви, тож працює на будь-якій мові Windows.
/// </summary>
[SupportedOSPlatform("windows")]
internal sealed class PdhRateQuery : IDisposable
{
    private const uint PdhFmtDouble = 0x00000200;

    private IntPtr _query;
    private readonly IntPtr[] _counters;

    public PdhRateQuery(params string[] englishCounterPaths)
    {
        if (PdhOpenQuery(null, IntPtr.Zero, out _query) != 0)
            throw new InvalidOperationException("PdhOpenQuery failed.");

        _counters = new IntPtr[englishCounterPaths.Length];
        for (int i = 0; i < englishCounterPaths.Length; i++)
        {
            if (PdhAddEnglishCounter(_query, englishCounterPaths[i], IntPtr.Zero, out _counters[i]) != 0)
                throw new InvalidOperationException($"PdhAddEnglishCounter failed: {englishCounterPaths[i]}");
        }

        PdhCollectQueryData(_query); // базовий вимір
    }

    /// <summary>Повертає поточні значення лічильників (за час від попереднього виклику).</summary>
    public double[] Read()
    {
        var values = new double[_counters.Length];
        if (PdhCollectQueryData(_query) != 0) return values;

        for (int i = 0; i < _counters.Length; i++)
        {
            if (PdhGetFormattedCounterValue(_counters[i], PdhFmtDouble, out _, out var value) == 0)
                values[i] = value.DoubleValue;
        }
        return values;
    }

    public void Dispose()
    {
        if (_query != IntPtr.Zero)
        {
            PdhCloseQuery(_query);
            _query = IntPtr.Zero;
        }
    }

    // PDH_FMT_COUNTERVALUE: DWORD CStatus; union { ... double doubleValue ... } (union починається зі зміщення 8)
    [StructLayout(LayoutKind.Explicit)]
    private struct PdhFmtCounterValue
    {
        [FieldOffset(0)] public uint CStatus;
        [FieldOffset(8)] public double DoubleValue;
    }

    [DllImport("pdh.dll", CharSet = CharSet.Unicode)]
    private static extern uint PdhOpenQuery(string? dataSource, IntPtr userData, out IntPtr query);

    [DllImport("pdh.dll", CharSet = CharSet.Unicode)]
    private static extern uint PdhAddEnglishCounter(IntPtr query, string fullCounterPath, IntPtr userData, out IntPtr counter);

    [DllImport("pdh.dll")]
    private static extern uint PdhCollectQueryData(IntPtr query);

    [DllImport("pdh.dll")]
    private static extern uint PdhGetFormattedCounterValue(IntPtr counter, uint format, out uint type, out PdhFmtCounterValue value);

    [DllImport("pdh.dll")]
    private static extern uint PdhCloseQuery(IntPtr query);
}
