import Foundation
import CoreGraphics

/// The water reminder's switches. The pet page does the thirsting: it shows a drop on the pet
/// and builds the need up over time. The host only says whether the reminder is on, how fast it
/// builds, and whether the person is at the computer right now.
struct WaterSettings: Equatable {
    static let minuteChoices = [60, 90, 120]
    /// Whole hours the reminder may run between, as `start...end` ("0-24" is all day).
    static let hourChoices = ["8-18", "9-19", "10-20", "0-24"]

    var isOn = true
    var minutes = 90
    var startHour = 9
    var endHour = 19

    private enum Key {
        static let on = "water.on"
        static let minutes = "water.minutes"
        static let hours = "water.hours"
    }

    static func load(from defaults: UserDefaults = .standard) -> WaterSettings {
        var settings = WaterSettings()
        if let on = defaults.object(forKey: Key.on) as? Bool { settings.isOn = on }
        let minutes = defaults.integer(forKey: Key.minutes)
        if minuteChoices.contains(minutes) { settings.minutes = minutes }
        if let hours = defaults.string(forKey: Key.hours) { _ = settings.apply("hours:\(hours)") }
        return settings
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(isOn, forKey: Key.on)
        defaults.set(minutes, forKey: Key.minutes)
        defaults.set("\(startHour)-\(endHour)", forKey: Key.hours)
    }

    /// Applies a control panel action: `on` (toggle), `minutes:90`, `hours:9-19`.
    /// Returns false, and changes nothing, for anything else.
    @discardableResult
    mutating func apply(_ action: String) -> Bool {
        let parts = action.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        switch (parts.first, parts.count) {
        case ("on", 1):
            isOn.toggle()
        case ("minutes", 2):
            guard let value = Int(parts[1]), Self.minuteChoices.contains(value) else { return false }
            minutes = value
        case ("hours", 2):
            guard Self.hourChoices.contains(parts[1]) else { return false }
            let bounds = parts[1].split(separator: "-").compactMap { Int($0) }
            startHour = bounds[0]
            endHour = bounds[1]
        default:
            return false
        }
        return true
    }

    func isWorkTime(_ date: Date, calendar: Calendar = .current) -> Bool {
        let hour = calendar.component(.hour, from: date)
        return hour >= startHour && hour < endHour
    }

    /// What the control panel shows.
    var panelDictionary: [String: Any] {
        ["on": isOn, "minutes": minutes, "hours": "\(startHour)-\(endHour)"]
    }
}

/// Whether the person is at the computer, from how long it has been since the last key or click.
enum WaterPresence {
    /// Quiet for this long and the pet stops getting thirsty (reading or thinking is not "away").
    static let idleAfter: TimeInterval = 10 * 60
    /// Quiet for this long and the count starts again on return: the person has had a break.
    static let awayAfter: TimeInterval = 20 * 60

    static func state(idle: TimeInterval, locked: Bool) -> (active: Bool, away: Bool) {
        (active: !locked && idle < idleAfter, away: idle >= awayAfter)
    }

    static func idleSeconds() -> TimeInterval {
        // The "any input" event type: all bits set, the documented way to ask for the shortest wait.
        guard let any = CGEventType(rawValue: ~0) else { return 0 }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: any)
    }

    static func screenIsLocked() -> Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }
}
