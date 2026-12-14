using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using System.Text;

namespace SystemMonitor.Core.Services.Platforms;

/// <summary>
/// Читання температурних датчиків macOS (Apple Silicon та Intel) через IOHIDEventSystem —
/// той самий механізм, що використовують утиліти на кшталт Stats. Права root не потрібні.
/// Увага: це непублічний API Apple, тому на новіших версіях macOS він може змінитись.
/// </summary>
[SupportedOSPlatform("macos")]
internal sealed class MacHidTemperatureReader : IDisposable
{
    private const string CoreFoundation = "/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation";
    private const string IOKit = "/System/Library/Frameworks/IOKit.framework/IOKit";

    private const uint Utf8 = 0x08000100;          // kCFStringEncodingUTF8
    private const int NumberSInt32 = 3;            // kCFNumberSInt32Type
    private const long TemperatureEventType = 15;  // kIOHIDEventTypeTemperature
    private const int TemperatureField = 15 << 16; // IOHIDEventFieldBase(type)

    private IntPtr _client;
    private IntPtr _services;

    public MacHidTemperatureReader()
    {
        IntPtr cf = NativeLibrary.Load(CoreFoundation);
        IntPtr keyCallbacks = NativeLibrary.GetExport(cf, "kCFTypeDictionaryKeyCallBacks");
        IntPtr valueCallbacks = NativeLibrary.GetExport(cf, "kCFTypeDictionaryValueCallBacks");

        // Фільтр: датчики виробника (usage page 0xff00), usage 5 = температура
        IntPtr keyPage = CreateString("PrimaryUsagePage");
        IntPtr keyUsage = CreateString("PrimaryUsage");
        IntPtr valPage = CreateNumber(0xff00);
        IntPtr valUsage = CreateNumber(5);

        IntPtr matching = CFDictionaryCreate(
            IntPtr.Zero,
            new[] { keyPage, keyUsage },
            new[] { valPage, valUsage },
            2, keyCallbacks, valueCallbacks);

        _client = IOHIDEventSystemClientCreate(IntPtr.Zero);
        if (_client == IntPtr.Zero) throw new InvalidOperationException("IOHIDEventSystemClientCreate failed.");

        IOHIDEventSystemClientSetMatching(_client, matching);
        _services = IOHIDEventSystemClientCopyServices(_client);

        foreach (var obj in new[] { matching, keyPage, keyUsage, valPage, valUsage })
            if (obj != IntPtr.Zero) CFRelease(obj);
    }

    /// <summary>Повертає (назва, °C) усіх доступних датчиків.</summary>
    public List<(string Name, double Celsius)> Read()
    {
        var result = new List<(string, double)>();
        if (_services == IntPtr.Zero) return result;

        nint count = CFArrayGetCount(_services);
        for (nint i = 0; i < count; i++)
        {
            IntPtr service = CFArrayGetValueAtIndex(_services, i);
            IntPtr evt = IOHIDServiceClientCopyEvent(service, TemperatureEventType, 0, 0);
            if (evt == IntPtr.Zero) continue;

            double value = IOHIDEventGetFloatValue(evt, TemperatureField);
            CFRelease(evt);

            if (value is > 0 and < 150)
                result.Add((ProductName(service) ?? $"Sensor {i}", value));
        }
        return result;
    }

    private static string? ProductName(IntPtr service)
    {
        IntPtr key = CreateString("Product");
        IntPtr value = IOHIDServiceClientCopyProperty(service, key);
        CFRelease(key);
        if (value == IntPtr.Zero) return null;

        try
        {
            if (CFGetTypeID(value) != CFStringGetTypeID()) return null;

            var buffer = new byte[256];
            if (!CFStringGetCString(value, buffer, buffer.Length, Utf8)) return null;

            int length = Array.IndexOf(buffer, (byte)0);
            return Encoding.UTF8.GetString(buffer, 0, length < 0 ? buffer.Length : length);
        }
        finally
        {
            CFRelease(value);
        }
    }

    private static IntPtr CreateString(string text) => CFStringCreateWithCString(IntPtr.Zero, text, Utf8);

    private static IntPtr CreateNumber(int number) => CFNumberCreate(IntPtr.Zero, NumberSInt32, ref number);

    public void Dispose()
    {
        if (_services != IntPtr.Zero) { CFRelease(_services); _services = IntPtr.Zero; }
        if (_client != IntPtr.Zero) { CFRelease(_client); _client = IntPtr.Zero; }
    }

    // ---------- CoreFoundation ----------
    [DllImport(CoreFoundation)]
    private static extern IntPtr CFStringCreateWithCString(
        IntPtr allocator, [MarshalAs(UnmanagedType.LPUTF8Str)] string text, uint encoding);

    [DllImport(CoreFoundation)]
    private static extern IntPtr CFNumberCreate(IntPtr allocator, int type, ref int value);

    [DllImport(CoreFoundation)]
    private static extern IntPtr CFDictionaryCreate(
        IntPtr allocator, IntPtr[] keys, IntPtr[] values, nint count, IntPtr keyCallbacks, IntPtr valueCallbacks);

    [DllImport(CoreFoundation)] private static extern nint CFArrayGetCount(IntPtr array);
    [DllImport(CoreFoundation)] private static extern IntPtr CFArrayGetValueAtIndex(IntPtr array, nint index);
    [DllImport(CoreFoundation)] private static extern void CFRelease(IntPtr obj);
    [DllImport(CoreFoundation)] private static extern nint CFGetTypeID(IntPtr obj);
    [DllImport(CoreFoundation)] private static extern nint CFStringGetTypeID();

    [DllImport(CoreFoundation)]
    [return: MarshalAs(UnmanagedType.U1)]
    private static extern bool CFStringGetCString(IntPtr str, byte[] buffer, nint bufferSize, uint encoding);

    // ---------- IOKit (HID event system) ----------
    [DllImport(IOKit)] private static extern IntPtr IOHIDEventSystemClientCreate(IntPtr allocator);
    [DllImport(IOKit)] private static extern int IOHIDEventSystemClientSetMatching(IntPtr client, IntPtr matching);
    [DllImport(IOKit)] private static extern IntPtr IOHIDEventSystemClientCopyServices(IntPtr client);
    [DllImport(IOKit)] private static extern IntPtr IOHIDServiceClientCopyProperty(IntPtr service, IntPtr key);
    [DllImport(IOKit)] private static extern IntPtr IOHIDServiceClientCopyEvent(IntPtr service, long type, int options, long timestamp);
    [DllImport(IOKit)] private static extern double IOHIDEventGetFloatValue(IntPtr evt, int field);
}
