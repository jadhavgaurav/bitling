import AppKit

/// One reminder. `repeatKind` is "once" (fires a single time, then switches itself off),
/// "daily", or "days" (only on the weekdays in `days`, numbered like Calendar: 1 = Sunday).
struct Alarm: Codable, Equatable {
    var id: String
    var label: String
    var hour: Int
    var minute: Int
    var repeatKind: String
    var days: [Int]
    var enabled: Bool
    /// How the screen takeover looks: one of `styles`, where "surprise" picks a different one each ring.
    var style: String = "glow"
    /// An optional emoji that rains down, rides the banner and sits in the card title.
    var icon: String = ""

    static let styles = ["glow", "confetti", "ripple", "banner", "surprise"]

    enum CodingKeys: String, CodingKey {
        case id, label, hour, minute, days, enabled, style, icon
        case repeatKind = "repeat"
    }

    /// The alarm as the control room is allowed to store it, or nil when it cannot be scheduled.
    var sanitized: Alarm? {
        guard (0...23).contains(hour), (0...59).contains(minute),
              ["once", "daily", "days"].contains(repeatKind) else { return nil }
        var copy = self
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.label = String((trimmed.isEmpty ? "Alarm" : trimmed).prefix(60))
        copy.days = Array(Set(days.filter { (1...7).contains($0) })).sorted()
        if !Self.styles.contains(copy.style) { copy.style = "glow" }
        copy.icon = icon.trimmingCharacters(in: .whitespacesAndNewlines).first.map(String.init) ?? ""
        if copy.id.isEmpty { copy.id = UUID().uuidString }
        return copy
    }
}

extension Alarm {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        label = try c.decode(String.self, forKey: .label)
        hour = try c.decode(Int.self, forKey: .hour)
        minute = try c.decode(Int.self, forKey: .minute)
        repeatKind = try c.decode(String.self, forKey: .repeatKind)
        days = try c.decode([Int].self, forKey: .days)
        enabled = try c.decode(Bool.self, forKey: .enabled)
        style = try c.decodeIfPresent(String.self, forKey: .style) ?? "glow"
        icon = try c.decodeIfPresent(String.self, forKey: .icon) ?? ""
    }
}

enum AlarmSchedule {
    /// The first moment strictly after `date` at which the alarm should ring, or nil if it never will.
    static func next(after date: Date, for alarm: Alarm, calendar: Calendar = .current) -> Date? {
        guard alarm.enabled, alarm.sanitized != nil else { return nil }
        if alarm.repeatKind == "days" && alarm.days.isEmpty { return nil }
        let today = calendar.startOfDay(for: date)
        for offset in 0...7 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: today),
                  let candidate = calendar.date(bySettingHour: alarm.hour, minute: alarm.minute, second: 0, of: day),
                  candidate > date else { continue }
            if alarm.repeatKind == "days" && !alarm.days.contains(calendar.component(.weekday, from: candidate)) { continue }
            return candidate
        }
        return nil
    }
}

/// Keeps the list, saves it, and rings each alarm on time. One timer is armed for the earliest
/// upcoming alarm; waking from sleep or changing the clock re-checks, and an alarm that came due
/// while the Mac slept still rings if it is under ten minutes late.
final class AlarmCenter {
    private static let key = "alarms"
    private static let grace: TimeInterval = 600

    private(set) var alarms: [Alarm]
    var onFire: ((Alarm) -> Void)?
    private var lastChecked = Date()
    private var timer: Timer?
    private var snoozes: [String: Timer] = [:]

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode([Alarm].self, from: data) {
            alarms = saved.compactMap(\.sanitized)
        } else {
            alarms = []
        }
    }

    var dictionaries: [[String: Any]] {
        guard let data = try? JSONEncoder().encode(alarms),
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return list
    }

    func start() {
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(clockMayHaveJumped), name: NSWorkspace.didWakeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(clockMayHaveJumped), name: .NSSystemClockDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(clockMayHaveJumped), name: .NSSystemTimeZoneDidChange, object: nil)
        check(now: Date())
    }

    /// Replaces the whole list with what the control room sent. Malformed input is ignored.
    func replace(fromJSON json: String) {
        guard let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([Alarm].self, from: data) else { return }
        alarms = Array(decoded.prefix(50)).compactMap(\.sanitized)
        save()
        lastChecked = Date()   // an edit never rings for a time that has already passed
        arm()
    }

    func snooze(_ alarm: Alarm, minutes: Int) {
        snoozes[alarm.id]?.invalidate()
        let t = Timer(timeInterval: TimeInterval(minutes * 60), repeats: false) { [weak self] _ in
            self?.snoozes[alarm.id] = nil
            self?.onFire?(alarm)
        }
        RunLoop.main.add(t, forMode: .common)
        snoozes[alarm.id] = t
    }

    @objc private func clockMayHaveJumped() { check(now: Date()) }

    private func check(now: Date) {
        var changed = false
        for index in alarms.indices {
            let alarm = alarms[index]
            guard let due = AlarmSchedule.next(after: lastChecked, for: alarm), due <= now else { continue }
            if now.timeIntervalSince(due) <= Self.grace { onFire?(alarm) }
            if alarm.repeatKind == "once" { alarms[index].enabled = false; changed = true }
        }
        lastChecked = now
        if changed { save() }
        arm()
    }

    private func arm() {
        timer?.invalidate()
        timer = nil
        let now = Date()
        guard let soonest = alarms.compactMap({ AlarmSchedule.next(after: now, for: $0) }).min() else { return }
        let t = Timer(fire: soonest.addingTimeInterval(0.25), interval: 0, repeats: false) { [weak self] _ in
            self?.check(now: Date())
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(alarms) else { return }
        UserDefaults.standard.set(data, forKey: Self.key)
    }
}

/// The screen takeover: a pulsing edge glow that lets clicks through, and a small card with
/// Dismiss and Snooze. Neither window takes keyboard focus, so a ringing alarm cannot swallow
/// what you are typing.
final class AlarmFlash: NSObject {
    static let snoozeMinutes = 5
    private static let accent = NSColor(red: 0.494, green: 0.906, blue: 0.843, alpha: 1)

    private var glow: NSWindow?
    private var card: NSPanel?
    private var chime: Timer?
    private var giveUp: Timer?
    private var onSnooze: (() -> Void)?

    func show(title: String, time: String, style: String, icon: String, onSnooze: @escaping () -> Void) {
        close()
        self.onSnooze = onSnooze
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
        let chosen = style == "surprise" ? ["glow", "confetti", "ripple", "banner"].randomElement()! : style
        glow = makeEffect(chosen, title: title, icon: icon, on: screen)
        card = makeCard(title: icon.isEmpty ? title : "\(icon) \(title)", time: time, on: screen)
        glow?.orderFrontRegardless()
        card?.alphaValue = 0
        card?.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.3
            card?.animator().alphaValue = 1
        }

        ring()
        let c = Timer(timeInterval: 12, repeats: true) { [weak self] _ in self?.ring() }
        RunLoop.main.add(c, forMode: .common)
        chime = c
        let g = Timer(timeInterval: 180, repeats: false) { [weak self] _ in self?.close() }
        RunLoop.main.add(g, forMode: .common)
        giveUp = g
    }

    func close() {
        chime?.invalidate(); chime = nil
        giveUp?.invalidate(); giveUp = nil
        glow?.orderOut(nil); glow = nil
        card?.orderOut(nil); card = nil
        onSnooze = nil
    }

    @objc private func dismissTapped() { close() }

    @objc private func snoozeTapped() {
        let action = onSnooze
        close()
        action?()
    }

    private func ring() { NSSound(named: "Glass")?.play() }

    private func overlayWindow(frame: NSRect) -> NSPanel {
        let w = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.level = .screenSaver
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        w.isReleasedWhenClosed = false
        return w
    }

    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// The click-through window that carries the animation. Each style is a handful of Core
    /// Animation layers, so it costs nothing while idle and nothing once dismissed.
    private func makeEffect(_ style: String, title: String, icon: String, on screen: NSScreen) -> NSWindow {
        let w = overlayWindow(frame: screen.frame)
        w.ignoresMouseEvents = true
        let size = screen.frame.size
        let view = NSView(frame: NSRect(origin: .zero, size: size))
        view.wantsLayer = true
        let root = view.layer!
        switch style {
        case "confetti": addConfetti(to: root, size: size, icon: icon)
        case "ripple": addRipples(to: root, size: size)
        case "banner": addBanner(to: root, size: size, text: icon.isEmpty ? title : "\(icon)  \(title)  \(icon)")
        default: addGlow(to: root, size: size)
        }
        w.contentView = view
        return w
    }

    private func addGlow(to root: CALayer, size: CGSize) {
        let layer = CAGradientLayer()
        layer.type = .radial
        layer.frame = CGRect(origin: .zero, size: size)
        layer.colors = [NSColor.clear.cgColor, NSColor.clear.cgColor, Self.accent.withAlphaComponent(0.6).cgColor]
        layer.locations = [0, 0.6, 1]
        layer.startPoint = CGPoint(x: 0.5, y: 0.5)
        layer.endPoint = CGPoint(x: 1, y: 1)
        root.addSublayer(layer)
        guard !reduceMotion else { return }
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 0.35
        pulse.toValue = 1
        pulse.duration = 0.9
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(pulse, forKey: "pulse")
    }

    /// Paper confetti in the pet's palette falls from the top edge; the alarm's emoji tumbles down with it.
    private func addConfetti(to root: CALayer, size: CGSize, icon: String) {
        guard !reduceMotion else { addGlow(to: root, size: size); return }
        let palette: [NSColor] = [Self.accent, NSColor(red: 1, green: 0.78, blue: 0.36, alpha: 1),
                                  NSColor(red: 1, green: 0.48, blue: 0.48, alpha: 1), NSColor(red: 0.62, green: 0.58, blue: 1, alpha: 1),
                                  NSColor(red: 0.37, green: 0.83, blue: 0.58, alpha: 1)]
        var cells: [CAEmitterCell] = palette.compactMap { color in
            guard let image = Self.image(size: NSSize(width: 14, height: 8), draw: {
                color.setFill(); NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: 14, height: 8), xRadius: 2, yRadius: 2).fill()
            }) else { return nil }
            return Self.fallingCell(image, birthRate: 9, scale: 1)
        }
        if !icon.isEmpty, let emoji = Self.emojiImage(icon, points: 44) {
            cells.append(Self.fallingCell(emoji, birthRate: 2.5, scale: 1))
        }
        let emitter = CAEmitterLayer()
        emitter.frame = CGRect(origin: .zero, size: size)
        emitter.emitterShape = .line
        emitter.emitterPosition = CGPoint(x: size.width / 2, y: size.height + 20)
        emitter.emitterSize = CGSize(width: size.width, height: 1)
        emitter.emitterCells = cells
        root.addSublayer(emitter)
    }

    private static func fallingCell(_ image: CGImage, birthRate: Float, scale: CGFloat) -> CAEmitterCell {
        let cell = CAEmitterCell()
        cell.contents = image
        cell.birthRate = birthRate
        cell.lifetime = 9
        cell.velocity = 170
        cell.velocityRange = 90
        cell.emissionLongitude = -.pi / 2
        cell.emissionRange = .pi / 7
        cell.spin = 2.5
        cell.spinRange = 5
        cell.scale = scale
        cell.scaleRange = 0.4
        return cell
    }

    /// Rings leave the card and sweep out to the screen edges, one after another.
    private func addRipples(to root: CALayer, size: CGSize) {
        let center = CGPoint(x: size.width / 2, y: size.height / 2 + 60)
        let diameter: CGFloat = 220
        let count = reduceMotion ? 1 : 4
        for index in 0..<count {
            let ring = CAShapeLayer()
            ring.path = CGPath(ellipseIn: CGRect(x: -diameter / 2, y: -diameter / 2, width: diameter, height: diameter), transform: nil)
            ring.position = center
            ring.fillColor = nil
            ring.strokeColor = Self.accent.cgColor
            ring.lineWidth = 4
            ring.opacity = reduceMotion ? 0.7 : 0
            root.addSublayer(ring)
            guard !reduceMotion else { continue }
            let grow = CABasicAnimation(keyPath: "transform.scale")
            grow.fromValue = 0.5
            grow.toValue = max(size.width, size.height) / diameter * 1.6
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [0.9, 0.5, 0]
            fade.keyTimes = [0, 0.5, 1]
            let group = CAAnimationGroup()
            group.animations = [grow, fade]
            group.duration = 3.2
            group.beginTime = CACurrentMediaTime() + Double(index) * 0.8
            group.repeatCount = .infinity
            group.timingFunction = CAMediaTimingFunction(name: .easeOut)
            ring.add(group, forKey: "ripple")
        }
    }

    /// The message in giant type, sweeping across a dark band like a station departure board.
    private func addBanner(to root: CALayer, size: CGSize, text: String) {
        let height: CGFloat = 190
        let band = CALayer()
        band.frame = CGRect(x: 0, y: size.height * 0.68 - height / 2, width: size.width, height: height)
        band.backgroundColor = NSColor(white: 0.05, alpha: 0.82).cgColor
        band.masksToBounds = true
        let edge = CALayer()
        edge.backgroundColor = Self.accent.cgColor
        edge.frame = CGRect(x: 0, y: 0, width: size.width, height: 3)
        band.addSublayer(edge)
        let top = CALayer()
        top.backgroundColor = Self.accent.cgColor
        top.frame = CGRect(x: 0, y: height - 3, width: size.width, height: 3)
        band.addSublayer(top)

        let font = NSFont.systemFont(ofSize: 110, weight: .heavy)
        let upper = text.uppercased()
        let textWidth = (upper as NSString).size(withAttributes: [.font: font]).width + 120
        let label = CATextLayer()
        label.string = NSAttributedString(string: upper, attributes: [.font: font, .foregroundColor: Self.accent])
        label.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
        label.alignmentMode = .left
        label.frame = CGRect(x: reduceMotion ? max(40, (size.width - textWidth) / 2) : size.width, y: 24, width: textWidth, height: 140)
        band.addSublayer(label)
        root.addSublayer(band)
        guard !reduceMotion else { return }
        let sweep = CABasicAnimation(keyPath: "position.x")
        sweep.fromValue = size.width + textWidth / 2
        sweep.toValue = -textWidth / 2
        sweep.duration = Double(size.width + textWidth) / 260
        sweep.repeatCount = .infinity
        label.add(sweep, forKey: "sweep")
    }

    private static func image(size: NSSize, draw: @escaping () -> Void) -> CGImage? {
        NSImage(size: size, flipped: false) { _ in draw(); return true }
            .cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    private static func emojiImage(_ emoji: String, points: CGFloat) -> CGImage? {
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: points)]
        let size = (emoji as NSString).size(withAttributes: attributes)
        return image(size: size) { (emoji as NSString).draw(at: .zero, withAttributes: attributes) }
    }

    private func makeCard(title: String, time: String, on screen: NSScreen) -> NSPanel {
        let size = NSSize(width: 460, height: 210)
        let origin = NSPoint(x: screen.frame.midX - size.width / 2, y: screen.frame.midY - size.height / 2 + 60)
        let w = overlayWindow(frame: NSRect(origin: origin, size: size))
        w.ignoresMouseEvents = false
        w.isMovableByWindowBackground = true

        let blur = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        blur.material = .hudWindow
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.appearance = NSAppearance(named: .darkAqua)
        blur.wantsLayer = true
        blur.layer?.cornerRadius = 22
        blur.layer?.masksToBounds = true
        blur.layer?.borderWidth = 1
        blur.layer?.borderColor = Self.accent.withAlphaComponent(0.45).cgColor

        let heading = NSTextField(wrappingLabelWithString: title)
        heading.font = .systemFont(ofSize: 28, weight: .semibold)
        heading.textColor = .white
        heading.alignment = .center
        heading.maximumNumberOfLines = 2
        heading.frame = NSRect(x: 28, y: 100, width: size.width - 56, height: 80)

        let when = NSTextField(labelWithString: time)
        when.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        when.textColor = NSColor.white.withAlphaComponent(0.6)
        when.alignment = .center
        when.frame = NSRect(x: 28, y: 72, width: size.width - 56, height: 18)

        let snooze = makeButton("Snooze \(Self.snoozeMinutes) min", primary: false, action: #selector(snoozeTapped))
        snooze.frame = NSRect(x: 64, y: 24, width: 160, height: 34)
        let dismiss = makeButton("Dismiss", primary: true, action: #selector(dismissTapped))
        dismiss.frame = NSRect(x: 236, y: 24, width: 160, height: 34)

        [heading, when, snooze, dismiss].forEach(blur.addSubview)
        w.contentView = blur
        return w
    }

    private func makeButton(_ title: String, primary: Bool, action: Selector) -> NSButton {
        let b = NSButton(title: title, target: self, action: action)
        b.isBordered = false
        b.wantsLayer = true
        b.layer?.cornerRadius = 10
        b.layer?.backgroundColor = primary ? Self.accent.cgColor : NSColor.white.withAlphaComponent(0.12).cgColor
        b.attributedTitle = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium),
            .foregroundColor: primary ? NSColor(white: 0.05, alpha: 1) : NSColor.white,
        ])
        return b
    }
}
