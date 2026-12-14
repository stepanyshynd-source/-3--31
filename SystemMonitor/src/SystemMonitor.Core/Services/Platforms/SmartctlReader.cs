using System.Text.Json;
using SystemMonitor.Core.Models;

namespace SystemMonitor.Core.Services.Platforms;

/// <summary>
/// Читає S.M.A.R.T. через утиліту smartctl (smartmontools) у JSON-форматі —
/// єдиний кросплатформовий спосіб отримати повні дані (як у CrystalDiskInfo).
/// Зазвичай потребує прав адміністратора.
/// </summary>
internal static class SmartctlReader
{
    public static string? FindExecutable()
    {
        string exe = OperatingSystem.IsWindows() ? "smartctl.exe" : "smartctl";
        var candidates = new List<string>();

        // Програма, запущена з Finder/меню, має куцу змінну PATH — тому перевіряємо відомі місця.
        var path = Environment.GetEnvironmentVariable("PATH");
        if (path is not null)
            foreach (var dir in path.Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries))
                candidates.Add(Path.Combine(dir, exe));

        candidates.AddRange(new[]
        {
            "/opt/homebrew/bin/smartctl", "/opt/homebrew/sbin/smartctl",
            "/usr/local/bin/smartctl", "/usr/local/sbin/smartctl",
            "/usr/sbin/smartctl", "/usr/bin/smartctl",
            @"C:\Program Files\smartmontools\bin\smartctl.exe"
        });

        return candidates.FirstOrDefault(File.Exists);
    }

    /// <summary>Повертає всі диски, які вдалося прочитати; у note — причина, якщо жодного.</summary>
    public static List<DiskHealthInfo> ReadAll(out string? note)
    {
        note = null;
        var result = new List<DiskHealthInfo>();

        var exe = FindExecutable();
        if (exe is null)
        {
            note = "smartctl не знайдено";
            return result;
        }

        var scan = ProcessRunner.Run(exe, new[] { "--scan", "--json" }, 8000);
        if (scan is null)
        {
            note = "smartctl не відповів";
            return result;
        }

        var devices = new List<(string Name, string? Type)>();
        try
        {
            using var doc = JsonDocument.Parse(scan.Value.Output);
            if (doc.RootElement.TryGetProperty("devices", out var array))
                foreach (var d in array.EnumerateArray())
                    devices.Add((Str(d, "name") ?? "", Str(d, "type")));
        }
        catch
        {
            note = "некоректна відповідь smartctl --scan";
            return result;
        }

        var errors = new List<string>();
        foreach (var (name, type) in devices)
        {
            if (name.Length == 0) continue;

            var args = new List<string> { "-a", "--json" };
            if (type is not null) { args.Add("-d"); args.Add(type); }
            args.Add(name);

            // smartctl повертає ненульовий код навіть за успішного читання (бітова маска), тож дивимось на JSON
            var run = ProcessRunner.Run(exe, args, 20000);
            if (run is null) continue;

            var info = Parse(run.Value.Output, name, out var error);
            if (info is not null) result.Add(info);
            else if (error is not null) errors.Add(error);
        }

        if (result.Count == 0 && errors.Count > 0) note = errors[0];
        return result;
    }

    /// <summary>Розбирає JSON одного диска (вивід smartctl -a --json).</summary>
    internal static DiskHealthInfo? Parse(string json, string deviceName, out string? error)
    {
        error = null;

        JsonDocument doc;
        try { doc = JsonDocument.Parse(json); }
        catch
        {
            error = "Некоректна відповідь smartctl";
            return null;
        }

        using (doc)
        {
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return null;

            error = FirstError(root);

            string? model = Str(root, "model_name") ?? Str(root, "scsi_model_name") ?? Str(root, "product");
            if (model is null) return null;

            root.TryGetProperty("device", out var device);
            string? protocol = Str(device, "protocol");

            root.TryGetProperty("nvme_smart_health_information_log", out var nvme);
            bool isNvme = nvme.ValueKind == JsonValueKind.Object;

            // ---- Атрибути ATA ----
            var attributes = new List<SmartAttribute>();
            if (root.TryGetProperty("ata_smart_attributes", out var ata) &&
                ata.TryGetProperty("table", out var table) &&
                table.ValueKind == JsonValueKind.Array)
            {
                foreach (var a in table.EnumerateArray())
                {
                    int id = (int)(Num(a, "id") ?? 0);
                    a.TryGetProperty("raw", out var raw);
                    string rawText = Str(raw, "string") ?? Num(raw, "value")?.ToString() ?? "";

                    attributes.Add(new SmartAttribute(
                        id,
                        Str(a, "name") ?? $"Attribute {id}",
                        (int?)Num(a, "value"),
                        (int?)Num(a, "worst"),
                        (int?)Num(a, "thresh"),
                        rawText));
                }
            }

            // ---- Стан здоров'я ----
            bool? passed = Bool(root, "smart_status", "passed");
            bool bad = passed == false;
            bool caution = false;

            double? percentUsed = isNvme ? Num(nvme, "percentage_used") : null;
            if (isNvme)
            {
                long critical = Num(nvme, "critical_warning") ?? 0;
                long? spare = Num(nvme, "available_spare");
                long? spareThreshold = Num(nvme, "available_spare_threshold");

                if (critical != 0 || (spare is not null && spareThreshold is not null && spare < spareThreshold)) bad = true;
                if (percentUsed >= 80 || Num(nvme, "media_errors") > 0) caution = true;
            }

            foreach (var a in attributes)
            {
                // 5 — перепризначені сектори, 197 — очікують перепризначення, 198 — невиправні
                if (a.Id is 5 or 197 or 198 && long.TryParse(a.Raw.Split(' ')[0], out var rawValue) && rawValue > 0)
                    caution = true;
                if (a.Threshold is > 0 && a.Value is not null && a.Value <= a.Threshold) bad = true;
            }

            var status = bad ? DiskHealthStatus.Bad
                       : caution ? DiskHealthStatus.Caution
                       : passed == true ? DiskHealthStatus.Good
                       : DiskHealthStatus.Unknown;

            // ---- Тип носія ----
            long? rotation = Num(root, "rotation_rate");
            string? media = rotation switch
            {
                0 => "SSD",
                > 0 => $"HDD ({rotation} об/хв)",
                _ => isNvme ? "SSD" : null
            };

            const long NvmeUnitBytes = 512_000; // одиниця «data units» у NVMe

            return new DiskHealthInfo(
                Device: Str(device, "name") ?? deviceName,
                Model: model,
                Serial: Str(root, "serial_number"),
                Firmware: Str(root, "firmware_version"),
                Interface: protocol,
                MediaType: media,
                SizeBytes: Num(root, "user_capacity", "bytes") ?? 0,
                Status: status,
                TemperatureC: Num(root, "temperature", "current") ?? (isNvme ? Num(nvme, "temperature") : null),
                PowerOnHours: Num(root, "power_on_time", "hours") ?? (isNvme ? Num(nvme, "power_on_hours") : null),
                PowerCycles: Num(root, "power_cycle_count") ?? (isNvme ? Num(nvme, "power_cycles") : null),
                UnsafeShutdowns: isNvme ? Num(nvme, "unsafe_shutdowns") : null,
                PercentUsed: percentUsed,
                TotalBytesRead: isNvme && Num(nvme, "data_units_read") is { } r ? r * NvmeUnitBytes : null,
                TotalBytesWritten: isNvme && Num(nvme, "data_units_written") is { } w ? w * NvmeUnitBytes : null,
                Attributes: attributes,
                Source: "smartctl",
                Note: null);
        }
    }

    // ---------- JSON-помічники ----------
    private static string? Str(JsonElement e, string name) =>
        e.ValueKind == JsonValueKind.Object && e.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.String
            ? v.GetString()
            : null;

    private static long? Num(JsonElement e, params string[] path)
    {
        var current = e;
        foreach (var name in path)
        {
            if (current.ValueKind != JsonValueKind.Object || !current.TryGetProperty(name, out var next)) return null;
            current = next;
        }
        return current.ValueKind == JsonValueKind.Number && current.TryGetInt64(out var value) ? value : null;
    }

    private static bool? Bool(JsonElement e, params string[] path)
    {
        var current = e;
        foreach (var name in path)
        {
            if (current.ValueKind != JsonValueKind.Object || !current.TryGetProperty(name, out var next)) return null;
            current = next;
        }
        return current.ValueKind is JsonValueKind.True or JsonValueKind.False ? current.GetBoolean() : null;
    }

    private static string? FirstError(JsonElement root)
    {
        if (root.TryGetProperty("smartctl", out var smartctl) &&
            smartctl.ValueKind == JsonValueKind.Object &&
            smartctl.TryGetProperty("messages", out var messages) &&
            messages.ValueKind == JsonValueKind.Array)
        {
            foreach (var m in messages.EnumerateArray())
                if (Str(m, "severity") == "error") return Str(m, "string");
        }
        return null;
    }
}
