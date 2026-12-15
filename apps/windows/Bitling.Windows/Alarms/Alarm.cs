// One reminder and the rule for when it next rings. Pure logic with no windows or timers, so
// it is checked from Bitling.Windows.Checks on any machine with the .NET SDK. The JSON shape
// is the one apps/macos/web/panel.html sends, so both ports share the control room tab.
using System.Text.Json;
using System.Text.Json.Serialization;

namespace Bitling.Alarms;

public sealed record Alarm
{
    public static readonly string[] Styles = { "glow", "confetti", "ripple", "banner", "surprise" };

    [JsonPropertyName("id")] public string Id { get; init; } = "";
    [JsonPropertyName("label")] public string Label { get; init; } = "";
    [JsonPropertyName("hour")] public int Hour { get; init; }
    [JsonPropertyName("minute")] public int Minute { get; init; }
    /// "once" (rings a single time, then switches itself off), "daily", or "days".
    [JsonPropertyName("repeat")] public string Repeat { get; init; } = "once";
    /// For "days": weekdays numbered like the macOS app, 1 = Sunday through 7 = Saturday.
    [JsonPropertyName("days")] public int[] Days { get; init; } = Array.Empty<int>();
    [JsonPropertyName("enabled")] public bool Enabled { get; init; } = true;
    [JsonPropertyName("style")] public string Style { get; init; } = "glow";
    [JsonPropertyName("icon")] public string Icon { get; init; } = "";

    /// The alarm as the control room is allowed to store it, or null when it cannot be scheduled.
    public Alarm? Sanitized()
    {
        if (Hour is < 0 or > 23 || Minute is < 0 or > 59) return null;
        if (Repeat is not ("once" or "daily" or "days")) return null;
        var label = (Label ?? "").Trim();
        if (label.Length == 0) label = "Alarm";
        if (label.Length > 60) label = label[..60];
        var icon = (Icon ?? "").Trim();
        var firstGlyph = icon.Length == 0 ? "" : new System.Globalization.StringInfo(icon).SubstringByTextElements(0, 1);
        return this with
        {
            Id = string.IsNullOrEmpty(Id) ? Guid.NewGuid().ToString() : Id,
            Label = label,
            Days = (Days ?? Array.Empty<int>()).Where(d => d is >= 1 and <= 7).Distinct().OrderBy(d => d).ToArray(),
            Style = Array.IndexOf(Styles, Style) >= 0 ? Style : "glow",
            Icon = firstGlyph,
        };
    }

    private static readonly JsonSerializerOptions Options = new() { PropertyNameCaseInsensitive = true };

    /// A list from the control room or from disk; null when the text is not a valid list.
    public static List<Alarm>? ParseList(string? json)
    {
        if (string.IsNullOrWhiteSpace(json)) return null;
        try { return JsonSerializer.Deserialize<List<Alarm>>(json, Options); }
        catch (JsonException) { return null; }
    }

    public static Alarm? ParseOne(string? json)
    {
        if (string.IsNullOrWhiteSpace(json)) return null;
        try { return JsonSerializer.Deserialize<Alarm>(json, Options)?.Sanitized(); }
        catch (JsonException) { return null; }
    }

    public static string ToJson(IEnumerable<Alarm> alarms) => JsonSerializer.Serialize(alarms);
}

public static class AlarmSchedule
{
    /// The first moment strictly after `after` at which the alarm should ring, or null if it never will.
    // shortcut: a time that falls inside a spring-forward gap rings an hour late, fine for a reminder.
    public static DateTime? Next(DateTime after, Alarm alarm)
    {
        if (!alarm.Enabled || alarm.Sanitized() is null) return null;
        if (alarm.Repeat == "days" && alarm.Days.Length == 0) return null;
        for (var offset = 0; offset <= 7; offset++)
        {
            var candidate = after.Date.AddDays(offset).AddHours(alarm.Hour).AddMinutes(alarm.Minute);
            if (candidate <= after) continue;
            if (alarm.Repeat == "days" && Array.IndexOf(alarm.Days, (int)candidate.DayOfWeek + 1) < 0) continue;
            return candidate;
        }
        return null;
    }
}
