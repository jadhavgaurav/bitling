import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import { mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { promisify } from 'node:util';
import test from 'node:test';
const run = promisify(execFile);

test('alarms ring once, daily or on chosen weekdays, and never for bad input', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'bitling-alarm-'));
  try {
    const probe = join(directory, 'main.swift');
    await writeFile(probe, `
import Foundation
var cal = Calendar(identifier: .gregorian)
cal.timeZone = TimeZone(identifier: "UTC")!
func at(_ day: Int, _ h: Int, _ m: Int) -> Date {
    // 2026-12-14 is a Monday
    cal.date(from: DateComponents(timeZone: cal.timeZone, year: 2026, month: 12, day: day, hour: h, minute: m))!
}
func alarm(_ kind: String, days: [Int] = [], hour: Int = 12, minute: Int = 30, enabled: Bool = true) -> Alarm {
    Alarm(id: "a", label: "Lunch", hour: hour, minute: minute, repeatKind: kind, days: days, enabled: enabled)
}
func show(_ name: String, _ date: Date?) {
    guard let date else { print(name, "none"); return }
    let c = cal.dateComponents([.day, .hour, .minute], from: date)
    print(name, "\\(c.day!)-\\(c.hour!):\\(c.minute!)")
}
show("onceBefore", AlarmSchedule.next(after: at(14, 12, 0), for: alarm("once"), calendar: cal))
show("onceAfter", AlarmSchedule.next(after: at(14, 12, 31), for: alarm("once"), calendar: cal))
show("onceExact", AlarmSchedule.next(after: at(14, 12, 30), for: alarm("once"), calendar: cal))
show("daily", AlarmSchedule.next(after: at(14, 13, 0), for: alarm("daily"), calendar: cal))
show("mondayFromWed", AlarmSchedule.next(after: at(16, 9, 0), for: alarm("days", days: [2]), calendar: cal))
show("weekdaysFromFriNight", AlarmSchedule.next(after: at(18, 20, 0), for: alarm("days", days: [2, 3, 4, 5, 6]), calendar: cal))
show("noDays", AlarmSchedule.next(after: at(14, 9, 0), for: alarm("days"), calendar: cal))
show("disabled", AlarmSchedule.next(after: at(14, 9, 0), for: alarm("daily", enabled: false), calendar: cal))
show("badHour", AlarmSchedule.next(after: at(14, 9, 0), for: alarm("daily", hour: 25), calendar: cal))
show("badKind", AlarmSchedule.next(after: at(14, 9, 0), for: alarm("hourly"), calendar: cal))
let messy = Alarm(id: "", label: "   ", hour: 9, minute: 5, repeatKind: "days", days: [9, 3, 3, 0], enabled: true).sanitized!
let old = try! JSONDecoder().decode(Alarm.self, from: #"{"id":"x","label":"Old","hour":8,"minute":0,"repeat":"daily","days":[],"enabled":true}"#.data(using: .utf8)!)
print("legacy", old.style, old.icon.isEmpty ? "noIcon" : "icon")
let styled = Alarm(id: "s", label: "L", hour: 8, minute: 0, repeatKind: "once", days: [], enabled: true, style: "disco", icon: "  🍽️x ").sanitized!
print("styled", styled.style, styled.icon)
print("sanitized", messy.label, messy.days.map(String.init).joined(separator: ","), messy.id.isEmpty ? "noId" : "hasId")
`);
    const binary = join(directory, 'probe');
    await run('swiftc', ['-swift-version', '5', '-framework', 'AppKit', 'apps/macos/Sources/Alarms.swift', probe, '-o', binary]);
    const out = Object.fromEntries((await run(binary)).stdout.trim().split('\n').map(line => {
      const [key, ...rest] = line.split(' ');
      return [key, rest.join(' ')];
    }));
    assert.deepEqual(out, {
      onceBefore: '14-12:30',
      onceAfter: '15-12:30',
      onceExact: '15-12:30',
      daily: '15-12:30',
      mondayFromWed: '21-12:30',
      weekdaysFromFriNight: '21-12:30',
      noDays: 'none',
      disabled: 'none',
      badHour: 'none',
      badKind: 'none',
      legacy: 'glow noIcon',
      styled: 'glow 🍽️',
      sanitized: 'Alarm 3 hasId',
    });
  } finally {
    await rm(directory, { recursive: true, force: true });
  }
});
