// Whether the person is at the computer, from how long it has been since the last key or click.
//
// Ported from WaterPresence in apps/macos/Sources/Water.swift.
using System.Runtime.InteropServices;
using Microsoft.Win32;

namespace Bitling.Water;

static class WaterPresence
{
    /// Quiet for this long and the pet stops getting thirsty (reading or thinking is not "away").
    private static readonly TimeSpan IdleAfter = TimeSpan.FromMinutes(10);
    /// Quiet for this long and the count starts again on return: the person has had a break.
    private static readonly TimeSpan AwayAfter = TimeSpan.FromMinutes(20);

    private static bool _locked;

    [StructLayout(LayoutKind.Sequential)]
    private struct LastInputInfo
    {
        public uint Size;
        public uint Time;
    }

    [DllImport("user32.dll")]
    private static extern bool GetLastInputInfo(ref LastInputInfo info);

    /// Starts listening for the screen locking and unlocking. Call once, on startup.
    public static void Watch()
    {
        SystemEvents.SessionSwitch += (_, e) =>
        {
            if (e.Reason == SessionSwitchReason.SessionLock) _locked = true;
            else if (e.Reason == SessionSwitchReason.SessionUnlock) _locked = false;
        };
    }

    public static (bool Active, bool Away) State(TimeSpan idle, bool locked) => (!locked && idle < IdleAfter, idle >= AwayAfter);

    public static (bool Active, bool Away) Current() => State(IdleTime(), _locked);

    private static TimeSpan IdleTime()
    {
        var info = new LastInputInfo { Size = (uint)Marshal.SizeOf<LastInputInfo>() };
        if (!GetLastInputInfo(ref info)) return TimeSpan.Zero;
        // Both counters are milliseconds since boot and wrap together, so the difference stays right.
        return TimeSpan.FromMilliseconds(unchecked((uint)Environment.TickCount - info.Time));
    }
}
