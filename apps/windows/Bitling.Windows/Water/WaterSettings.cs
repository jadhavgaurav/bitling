// The water reminder's switches. The pet page does the thirsting: it shows a drop on the pet and
// builds the need up over time. The host only says whether the reminder is on, how fast it builds,
// and whether the person is at the computer right now.
//
// Ported from WaterSettings in apps/macos/Sources/Water.swift.
using System.Text.Json.Nodes;
using Bitling.Settings;

namespace Bitling.Water;

sealed class WaterSettings
{
    private static readonly int[] MinuteChoices = { 60, 90, 120 };
    /// Whole hours the reminder may run between, as "start-end" ("0-24" is all day).
    private static readonly string[] HourChoices = { "8-18", "9-19", "10-20", "0-24" };

    public bool IsOn { get; private set; } = true;
    public int Minutes { get; private set; } = 90;
    public int StartHour { get; private set; } = 9;
    public int EndHour { get; private set; } = 19;

    public static WaterSettings Load()
    {
        var settings = new WaterSettings
        {
            IsOn = AppSettings.GetBool("water.on", true),
        };
        var minutes = AppSettings.GetInt("water.minutes", 90);
        if (MinuteChoices.Contains(minutes)) settings.Minutes = minutes;
        if (AppSettings.GetString("water.hours") is { } hours) settings.Apply($"hours:{hours}");
        return settings;
    }

    public void Save()
    {
        AppSettings.Set("water.on", IsOn);
        AppSettings.Set("water.minutes", Minutes);
        AppSettings.Set("water.hours", $"{StartHour}-{EndHour}");
    }

    /// Applies a control panel action: "on" (toggle), "minutes:90", "hours:9-19".
    /// Returns false, and changes nothing, for anything else.
    public bool Apply(string action)
    {
        var parts = action.Split(':');
        switch (parts[0], parts.Length)
        {
            case ("on", 1):
                IsOn = !IsOn;
                return true;
            case ("minutes", 2):
                if (!int.TryParse(parts[1], out var minutes) || !MinuteChoices.Contains(minutes)) return false;
                Minutes = minutes;
                return true;
            case ("hours", 2):
                if (!HourChoices.Contains(parts[1])) return false;
                var bounds = parts[1].Split('-').Select(int.Parse).ToArray();
                StartHour = bounds[0];
                EndHour = bounds[1];
                return true;
            default:
                return false;
        }
    }

    public bool IsWorkTime(DateTime time) => time.Hour >= StartHour && time.Hour < EndHour;

    /// What the control panel shows.
    public JsonObject ToJson() => new() { ["on"] = IsOn, ["minutes"] = Minutes, ["hours"] = $"{StartHour}-{EndHour}" };
}
