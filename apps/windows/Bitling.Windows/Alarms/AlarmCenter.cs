// Keeps the alarm list, saves it, and rings each alarm on time. One timer is armed for the
// earliest upcoming alarm. Waking from sleep or changing the clock re-checks, and an alarm that
// came due while the PC slept still rings if it is under ten minutes late.
//
// Ported from AlarmCenter in apps/macos/Sources/Alarms.swift.
using System.Text.Json.Nodes;
using System.Windows.Threading;
using Bitling.Settings;
using Microsoft.Win32;

namespace Bitling.Alarms;

sealed class AlarmCenter : IDisposable
{
    private const string Key = "alarms";
    private static readonly TimeSpan Grace = TimeSpan.FromMinutes(10);
    /// The timer wakes at least this often, so a long sleep or a clock change cannot strand it.
    private static readonly TimeSpan LongestWait = TimeSpan.FromHours(1);

    private List<Alarm> _alarms;
    private DateTime _lastChecked = DateTime.Now;
    private readonly DispatcherTimer _timer = new();
    private readonly Dictionary<string, DispatcherTimer> _snoozes = new();

    public event Action<Alarm>? Fired;

    public AlarmCenter()
    {
        _alarms = (Alarm.ParseList(AppSettings.GetString(Key)) ?? new List<Alarm>())
            .Select(a => a.Sanitized()).OfType<Alarm>().ToList();
        _timer.Tick += (_, _) => Check(DateTime.Now);
    }

    public JsonArray ToJsonArray() => (JsonNode.Parse(Alarm.ToJson(_alarms)) as JsonArray) ?? new JsonArray();

    public void Start()
    {
        SystemEvents.PowerModeChanged += OnPowerModeChanged;
        SystemEvents.TimeChanged += OnClockChanged;
        Check(DateTime.Now);
    }

    /// Replaces the whole list with what the control room sent. Malformed input is ignored.
    public void Replace(string json)
    {
        if (Alarm.ParseList(json) is not { } list) return;
        _alarms = list.Take(50).Select(a => a.Sanitized()).OfType<Alarm>().ToList();
        Save();
        _lastChecked = DateTime.Now;   // an edit never rings for a time that has already passed
        Arm();
    }

    public void Snooze(Alarm alarm, int minutes)
    {
        if (_snoozes.TryGetValue(alarm.Id, out var existing)) existing.Stop();
        var timer = new DispatcherTimer { Interval = TimeSpan.FromMinutes(minutes) };
        timer.Tick += (_, _) =>
        {
            timer.Stop();
            _snoozes.Remove(alarm.Id);
            Fired?.Invoke(alarm);
        };
        _snoozes[alarm.Id] = timer;
        timer.Start();
    }

    private void OnPowerModeChanged(object? sender, PowerModeChangedEventArgs e)
    {
        if (e.Mode == PowerModes.Resume) Dispatch(() => Check(DateTime.Now));
    }

    private void OnClockChanged(object? sender, EventArgs e) => Dispatch(() => Check(DateTime.Now));

    private static void Dispatch(Action action) =>
        System.Windows.Application.Current?.Dispatcher.BeginInvoke(action);

    private void Check(DateTime now)
    {
        var changed = false;
        for (var i = 0; i < _alarms.Count; i++)
        {
            var alarm = _alarms[i];
            if (AlarmSchedule.Next(_lastChecked, alarm) is not { } due || due > now) continue;
            if (now - due <= Grace) Fired?.Invoke(alarm);
            if (alarm.Repeat == "once") { _alarms[i] = alarm with { Enabled = false }; changed = true; }
        }
        _lastChecked = now;
        if (changed) Save();
        Arm();
    }

    private void Arm()
    {
        _timer.Stop();
        var now = DateTime.Now;
        var soonest = _alarms.Select(a => AlarmSchedule.Next(now, a)).Where(d => d.HasValue).Select(d => d!.Value).DefaultIfEmpty().Min();
        if (soonest == default) return;
        var wait = soonest - now + TimeSpan.FromMilliseconds(250);
        _timer.Interval = wait > LongestWait ? LongestWait : (wait < TimeSpan.FromMilliseconds(50) ? TimeSpan.FromMilliseconds(50) : wait);
        _timer.Start();
    }

    private void Save() => AppSettings.Set(Key, Alarm.ToJson(_alarms));

    public void Dispose()
    {
        SystemEvents.PowerModeChanged -= OnPowerModeChanged;
        SystemEvents.TimeChanged -= OnClockChanged;
        _timer.Stop();
        foreach (var t in _snoozes.Values) t.Stop();
    }
}
