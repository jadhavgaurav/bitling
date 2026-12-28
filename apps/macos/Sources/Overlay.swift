// A full-screen, click-through stage for the pet's effects.
//
// The pet lives in a small window, which crops anything dramatic. This overlay sits above
// the desktop across the whole screen and draws the things that need room: beetles that
// crawl over your other apps, the laser beams that vaporise them, scorch marks, and the
// rocket that launches on a push.
//
// It never accepts a click (`ignoresMouseEvents`), so it cannot steal input from whatever
// you are working in, and it hides itself entirely whenever there is nothing to draw.

import Cocoa

struct Beetle {
    let id: Int
    var x: CGFloat            // screen coordinates, origin bottom left
    var y: CGFloat
    var vx: CGFloat
    var vy: CGFloat = 0       // 2D velocity for screen-wide crawling
    var angle: CGFloat = 0    // crawling heading angle (radians)
    var dart: CGFloat
    var wiggle: CGFloat
    var label: String
    var boss: Bool
    var hp: Int
    var maxHP: Int
    var persistent = false    // a test-backed beetle: it stays until that test passes
    var doomed = false        // the test was fixed, so the pet may now shoot it
    var dead = false          // set once, never unset: a corpse must not become a target again
    var dying: CGFloat        // counts down while the corpse fades
    var born: Date

    var size: CGFloat { boss ? 20 : 11 }
    var alive: Bool { !dead }
}

private struct Beam {
    var from: CGPoint
    var to: CGPoint
    var life: CGFloat
    var style: String = "beam"      // how the current species kills a bug
}

private struct Scorch {
    var at: CGPoint
    var life: CGFloat
    var big: Bool
}

private struct OverlayRocket {
    var x: CGFloat
    var y: CGFloat
    var vy: CGFloat
    var wobble: CGFloat
    var label: String
}

/// Lays each label out once and keeps the result. Laying text out again for every beetle on every
/// frame was slow, and now and then CoreText threw from inside it, which took the whole app down.
private final class LabelCache {
    struct Line {
        let line: CTLine
        let size: CGSize
        let descent: CGFloat

        func draw(at origin: CGPoint, in ctx: CGContext) {
            ctx.textMatrix = .identity
            ctx.textPosition = CGPoint(x: origin.x, y: origin.y + descent)
            CTLineDraw(line, ctx)
        }
    }
    private var lines: [String: Line] = [:]

    func line(_ text: String, font: @autoclosure () -> NSFont, alpha: CGFloat, key: String) -> Line {
        if let known = lines[key] { return known }
        if lines.count > 200 { lines.removeAll() }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            .font: font(), .foregroundColor: NSColor(calibratedWhite: 1, alpha: alpha),
        ]))
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        let width = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
        let made = Line(line: line, size: CGSize(width: ceil(width), height: ceil(ascent + descent)), descent: descent)
        lines[key] = made
        return made
    }
}

/// Thrown attacks of the original pets. Raw values are the `style` the page sends with a zap.
private enum PetShot: String {
    case gear, seedpod, ember, bubble, dart, thunderring, windpalm, hotbolt, ribbon, paperstar, volley

    var spins: Bool { self == .gear || self == .seedpod || self == .paperstar || self == .volley }
    /// Only the ember and hotbolt leave a scorch mark behind.
    var burns: Bool { self == .ember || self == .hotbolt }

    /// Fill, accent and outline, the same values as the pet that throws it.
    var colors: (CGColor, CGColor, CGColor) {
        func rgb(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
            CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
        }
        switch self {
        case .gear: return (rgb(0xdba63e), rgb(0xad7a2b), rgb(0x33261f))
        case .seedpod: return (rgb(0x4a7a3a), rgb(0xf6c94f), rgb(0x28332b))
        case .ember: return (rgb(0x4b4753), rgb(0xf07f34), rgb(0x1d1a22))
        case .bubble: return (rgb(0xbee2ee, 0.62), rgb(0xf6fbfa), rgb(0x1f3242))
        case .dart: return (rgb(0xf4f6f5), rgb(0xd3dce2), rgb(0x2c3a4d))
        case .thunderring: return (rgb(0x78b7e8), rgb(0xf5d263), rgb(0x1e2833))
        case .windpalm: return (rgb(0xb8e0d8), rgb(0x6aaea3), rgb(0x2c1e2e))
        case .hotbolt: return (rgb(0xf07f34), rgb(0xffd36b), rgb(0x1b2621))
        case .ribbon: return (rgb(0xd9534f), rgb(0xd9a536), rgb(0x1e1c24))
        case .paperstar: return (rgb(0xece6f2), rgb(0x9b86ad), rgb(0x221c2c))
        case .volley: return (rgb(0xf4f6f2), rgb(0x2b3238), rgb(0x1a282c))
        }
    }
}

final class OverlayView: NSView {
    private let labels = LabelCache()
    var beetles: [Beetle] = []
    fileprivate var beams: [Beam] = []
    fileprivate var scorches: [Scorch] = []
    fileprivate var rocket: OverlayRocket?

    override var isFlipped: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Fills the view with one of each entity so the drawing can be checked offscreen.
    /// Used by Tools/renderoverlay.swift; the app never calls it.
    func loadDemoScene() {
        let h = bounds.height, floor = h * 0.22
        beetles = [
            Beetle(id: 1, x: bounds.width * 0.16, y: floor, vx: 70, vy: 0, angle: 0, dart: 1, wiggle: 0.7,
                   label: "test_webhook_signature", boss: false, hp: 1, maxHP: 1, dead: false, dying: 0, born: Date()),
            Beetle(id: 2, x: bounds.width * 0.42, y: floor, vx: -70, vy: 0, angle: .pi, dart: 1, wiggle: 2.1,
                   label: "test_invoice_total", boss: false, hp: 1, maxHP: 1, dead: false, dying: 0, born: Date()),
            Beetle(id: 3, x: bounds.width * 0.72, y: floor, vx: 30, vy: 0, angle: 0, dart: 1, wiggle: 0.2,
                   label: "the suite", boss: true, hp: 5, maxHP: 8, dead: false, dying: 0, born: Date()),
            Beetle(id: 4, x: bounds.width * 0.56, y: floor, vx: 0, vy: 0, angle: 0, dart: 1, wiggle: 0,
                   label: "", boss: false, hp: 0, maxHP: 1, dead: true, dying: 0.4, born: Date()),
        ]
        let eyes = CGPoint(x: bounds.width * 0.5, y: floor + 120)
        beams = [
            Beam(from: CGPoint(x: eyes.x - 14, y: eyes.y), to: CGPoint(x: bounds.width * 0.16, y: floor + 7), life: 0.16),
            Beam(from: CGPoint(x: eyes.x + 14, y: eyes.y), to: CGPoint(x: bounds.width * 0.16, y: floor + 7), life: 0.16),
        ]
        scorches = [Scorch(at: CGPoint(x: bounds.width * 0.56, y: floor), life: 2.0, big: false)]
        rocket = OverlayRocket(x: bounds.width * 0.86, y: h * 0.55, vy: 200, wobble: 0.4, label: "shipped main!")
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setShouldAntialias(true)
        for s in scorches { drawScorch(ctx, s) }
        for b in beetles { drawBeetle(ctx, b) }
        for b in beams { drawBeam(ctx, b) }
        if let r = rocket { drawRocket(ctx, r) }
    }

    // MARK: drawing

    private func drawScorch(_ ctx: CGContext, _ s: Scorch) {
        let a = max(0, min(1, s.life / 2.5))
        let r: CGFloat = s.big ? 26 : 15
        ctx.setFillColor(NSColor(calibratedWhite: 0.05, alpha: 0.32 * a).cgColor)
        ctx.fillEllipse(in: CGRect(x: s.at.x - r, y: s.at.y - r * 0.32, width: r * 2, height: r * 0.64))
    }

    private func drawStaffJab(_ ctx: CGContext, _ b: Beam) {
        let progress = 1 - max(0, min(1, b.life / 0.2))
        let reach = progress < 0.7 ? sin(progress * .pi / 1.4) : (1 - progress) / 0.3
        let tip = CGPoint(x: b.from.x + (b.to.x - b.from.x) * reach,
                          y: b.from.y + (b.to.y - b.from.y) * reach)
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setLineCap(.round)
        let ink = CGColor(red: 0.13, green: 0.08, blue: 0.09, alpha: 1)
        let iron = CGColor(red: 0.2, green: 0.22, blue: 0.26, alpha: 1)
        for (color, width) in [(ink, CGFloat(9)), (iron, CGFloat(5))] {
            ctx.setStrokeColor(color)
            ctx.setLineWidth(width)
            ctx.move(to: b.from)
            ctx.addLine(to: tip)
            ctx.strokePath()
        }
        ctx.setFillColor(CGColor(red: 0.95, green: 0.76, blue: 0.31, alpha: 1))
        ctx.setStrokeColor(ink)
        ctx.setLineWidth(2)
        ctx.addEllipse(in: CGRect(x: tip.x - 5, y: tip.y - 5, width: 10, height: 10))
        ctx.drawPath(using: .fillStroke)
    }

    private func drawBeam(_ ctx: CGContext, _ b: Beam) {
        if b.style == "staffjab" { drawStaffJab(ctx, b); return }
        if b.style == "thunderbolt" { drawThunderbolt(ctx, b); return }
        if b.style == "electroball" { drawElectroBall(ctx, b); return }
        if b.style == "kamehameha" { drawKamehameha(ctx, b); return }
        if b.style == "kiball" || b.style == "energyball" { drawEnergyBall(ctx, b); return }
        if b.style == "flame" { drawFlame(ctx, b, spread: 1); return }
        if b.style == "blaze" { drawFlame(ctx, b, spread: 1.9); return }
        if b.style == "atomic" { drawAtomicBreath(ctx, b); return }
        if b.style == "blast" { drawBlast(ctx, b); return }
        if b.style == "unibeam" { drawUnibeam(ctx, b); return }
        if b.style == "repulsor" { drawRepulsor(ctx, b); return }
        if b.style == "rasenshuriken" { drawRasenshuriken(ctx, b); return }
        if b.style == "shuriken" { drawShuriken(ctx, b); return }
        if b.style == "knuckleball" { drawKnuckleball(ctx, b); return }
        if b.style == "siuuu" { drawSiuuu(ctx, b); return }
        if b.style == "fireball" { drawMarioFireball(ctx, b); return }
        if b.style == "stomp" { drawMarioStomp(ctx, b); return }
        if b.style == "snowball" { drawOlafSnowball(ctx, b, barrage: false); return }
        if b.style == "blizzard" { drawOlafSnowball(ctx, b, barrage: true); return }
        if let shot = PetShot(rawValue: b.style) { drawPetShot(ctx, b, shot); return }
        let k = max(0, min(1, b.life / 0.2))
        ctx.saveGState()
        ctx.setBlendMode(.plusLighter)
        ctx.setLineCap(.round)
        ctx.setStrokeColor(NSColor(calibratedRed: 1, green: 0.16, blue: 0.16, alpha: 0.8 * k).cgColor)
        ctx.setLineWidth(7 * k)
        ctx.move(to: b.from); ctx.addLine(to: b.to); ctx.strokePath()
        ctx.setStrokeColor(NSColor(calibratedRed: 1, green: 0.92, blue: 0.88, alpha: 0.95 * k).cgColor)
        ctx.setLineWidth(2.4 * k)
        ctx.move(to: b.from); ctx.addLine(to: b.to); ctx.strokePath()
        let flash = 13 * (1.25 - k)
        ctx.setFillColor(NSColor(calibratedRed: 1, green: 0.72, blue: 0.35, alpha: 0.85 * k).cgColor)
        ctx.fillEllipse(in: CGRect(x: b.to.x - flash, y: b.to.y - flash, width: flash * 2, height: flash * 2))
        ctx.restoreGState()
    }

    /// Godzilla's narrow ionized stream, shared in color and silhouette with its Canvas muzzle.
    private func drawAtomicBreath(_ ctx: CGContext, _ beam: Beam) {
        let strength = max(0, min(1, beam.life / 0.2))
        let dx = beam.to.x - beam.from.x, dy = beam.to.y - beam.from.y
        let length = hypot(dx, dy)
        ctx.saveGState()
        ctx.setBlendMode(.plusLighter)
        ctx.translateBy(x: beam.from.x, y: beam.from.y)
        ctx.rotate(by: atan2(dy, dx))
        let layers: [(CGFloat, NSColor)] = [
            (12, NSColor(calibratedRed: 0.09, green: 0.29, blue: 1, alpha: 0.25 * strength)),
            (8, NSColor(calibratedRed: 0, green: 0.92, blue: 1, alpha: 0.65 * strength)),
            (3.5, NSColor(calibratedRed: 0.84, green: 1, blue: 1, alpha: 0.95 * strength)),
        ]
        for (width, color) in layers {
            ctx.setFillColor(color.cgColor)
            ctx.setShadow(offset: .zero, blur: width, color: color.cgColor)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: 0, y: -width * 0.32))
            for index in 1...12 {
                let ripple = 1 + sin(CGFloat(index) * 2.3 - strength * 4.8) * 0.22
                ctx.addLine(to: CGPoint(x: length * CGFloat(index) / 12, y: -width * ripple))
            }
            for index in stride(from: 12, through: 1, by: -1) {
                let ripple = 1 + sin(CGFloat(index) * 2.3 + strength * 4.8) * 0.22
                ctx.addLine(to: CGPoint(x: length * CGFloat(index) / 12, y: width * ripple))
            }
            ctx.addLine(to: CGPoint(x: 0, y: width * 0.32))
            ctx.closePath()
            ctx.fillPath()
        }
        ctx.restoreGState()
    }

    /// DBZ Kamehameha wave: massive azure ki aura, surging cyan beam with electric ripples,
    /// intense white-hot core, giant muzzle bloom at the palms, and an explosive spherical impact burst.
    private func drawKamehameha(_ ctx: CGContext, _ b: Beam) {
        let k = max(0, min(1, b.life / 0.25))
        let dx = b.to.x - b.from.x, dy = b.to.y - b.from.y
        let len = max(1, hypot(dx, dy))
        let angle = atan2(dy, dx)
        ctx.saveGState()
        ctx.setBlendMode(.plusLighter)
        ctx.translateBy(x: b.from.x, y: b.from.y)
        ctx.rotate(by: angle)

        // Outer fluctuating blue ki aura
        let w = 28 * (0.75 + k * 0.5)
        ctx.setFillColor(NSColor(calibratedRed: 0.2, green: 0.65, blue: 1.0, alpha: 0.45 * k).cgColor)
        ctx.fill(CGRect(x: 0, y: -w, width: len, height: w * 2))

        // Vibrant cyan plasma layer with subtle ripple effect
        let wMid = w * 0.62
        ctx.setFillColor(NSColor(calibratedRed: 0.45, green: 0.95, blue: 1.0, alpha: 0.8 * k).cgColor)
        ctx.beginPath()
        ctx.move(to: CGPoint(x: 0, y: -wMid))
        let steps = 14
        for i in 1...steps {
            let x = len * CGFloat(i) / CGFloat(steps)
            let rip = 1.0 + sin(CGFloat(i) * 2.8 + (1 - k) * 12) * 0.15
            ctx.addLine(to: CGPoint(x: x, y: -wMid * rip))
        }
        for i in stride(from: steps, through: 1, by: -1) {
            let x = len * CGFloat(i) / CGFloat(steps)
            let rip = 1.0 + sin(CGFloat(i) * 2.8 - (1 - k) * 12) * 0.15
            ctx.addLine(to: CGPoint(x: x, y: wMid * rip))
        }
        ctx.addLine(to: CGPoint(x: 0, y: wMid))
        ctx.closePath()
        ctx.fillPath()

        // Brilliant pure white laser-hot core
        let wCore = w * 0.26
        ctx.setFillColor(NSColor(white: 1.0, alpha: 0.98 * k).cgColor)
        ctx.fill(CGRect(x: 0, y: -wCore, width: len, height: wCore * 2))

        // Muzzle bloom at Goku's cupped palms
        let bloom = w * 2.4
        ctx.setFillColor(NSColor(calibratedRed: 0.55, green: 0.9, blue: 1.0, alpha: 0.85 * k).cgColor)
        ctx.fillEllipse(in: CGRect(x: -bloom, y: -bloom, width: bloom * 2, height: bloom * 2))
        ctx.setFillColor(NSColor(white: 1.0, alpha: 0.95 * k).cgColor)
        ctx.fillEllipse(in: CGRect(x: -bloom * 0.45, y: -bloom * 0.45, width: bloom * 0.9, height: bloom * 0.9))

        // Electric shock rings along the beam
        ctx.setStrokeColor(NSColor(calibratedRed: 0.8, green: 1.0, blue: 1.0, alpha: 0.7 * k).cgColor)
        ctx.setLineWidth(2.5)
        for i in 1...4 {
            let rx = len * (CGFloat(i) / 4.5)
            let rw = w * 0.9 * (1.1 - k * 0.2)
            ctx.strokeEllipse(in: CGRect(x: rx - rw * 0.35, y: -rw, width: rw * 0.7, height: rw * 2))
        }

        ctx.restoreGState()

        // Devastating impact burst at target
        let flash = 36 * (1.35 - k)
        ctx.saveGState()
        ctx.setBlendMode(.plusLighter)
        ctx.setFillColor(NSColor(calibratedRed: 0.4, green: 0.88, blue: 1.0, alpha: 0.85 * k).cgColor)
        ctx.fillEllipse(in: CGRect(x: b.to.x - flash, y: b.to.y - flash, width: flash * 2, height: flash * 2))
        ctx.setFillColor(NSColor(white: 1.0, alpha: 0.95 * k).cgColor)
        ctx.fillEllipse(in: CGRect(x: b.to.x - flash * 0.5, y: b.to.y - flash * 0.5, width: flash, height: flash))
        ctx.restoreGState()
    }

    /// Iron Man Chest Arc Reactor Unibeam: massive blinding cyan photon beam with white-hot core,
    /// concentric pulse rings, Arc Reactor muzzle bloom, and huge target impact shockwave.
    private func drawUnibeam(_ ctx: CGContext, _ b: Beam) {
        let k = max(0, min(1, b.life / 0.30))
        let dx = b.to.x - b.from.x, dy = b.to.y - b.from.y
        let len = max(1, hypot(dx, dy))
        let angle = atan2(dy, dx)
        ctx.saveGState()
        ctx.setBlendMode(.plusLighter)
        ctx.translateBy(x: b.from.x, y: b.from.y)
        ctx.rotate(by: angle)

        // Outer fluctuating cyan plasma beam
        let w = 26 * (0.8 + k * 0.5)
        ctx.setFillColor(NSColor(calibratedRed: 0.0, green: 0.85, blue: 1.0, alpha: 0.55 * k).cgColor)
        ctx.fill(CGRect(x: 0, y: -w, width: len, height: w * 2))

        // Intense core white photon laser
        let wCore = w * 0.35
        ctx.setFillColor(NSColor(white: 1.0, alpha: 0.98 * k).cgColor)
        ctx.fill(CGRect(x: 0, y: -wCore, width: len, height: wCore * 2))

        // Arc Reactor muzzle bloom at chest
        let bloom = w * 2.2
        ctx.setFillColor(NSColor(calibratedRed: 0.0, green: 0.94, blue: 1.0, alpha: 0.9 * k).cgColor)
        ctx.fillEllipse(in: CGRect(x: -bloom, y: -bloom, width: bloom * 2, height: bloom * 2))
        ctx.setFillColor(NSColor(white: 1.0, alpha: 0.98 * k).cgColor)
        ctx.fillEllipse(in: CGRect(x: -bloom * 0.45, y: -bloom * 0.45, width: bloom * 0.9, height: bloom * 0.9))

        // Concentric high-tech pulse rings traveling along beam
        ctx.setStrokeColor(NSColor(calibratedRed: 0.7, green: 0.96, blue: 1.0, alpha: 0.85 * k).cgColor)
        ctx.setLineWidth(2.4)
        for i in 1...4 {
            let rx = len * (CGFloat(i) / 4.5)
            let rw = w * 0.85 * (1.1 - k * 0.2)
            ctx.strokeEllipse(in: CGRect(x: rx - rw * 0.35, y: -rw, width: rw * 0.7, height: rw * 2))
        }

        ctx.restoreGState()

        // Devastating spherical impact burst at target
        let flash = 34 * (1.35 - k)
        ctx.saveGState()
        ctx.setBlendMode(.plusLighter)
        ctx.setFillColor(NSColor(calibratedRed: 0.0, green: 0.9, blue: 1.0, alpha: 0.88 * k).cgColor)
        ctx.fillEllipse(in: CGRect(x: b.to.x - flash, y: b.to.y - flash, width: flash * 2, height: flash * 2))
        ctx.setFillColor(NSColor(white: 1.0, alpha: 0.98 * k).cgColor)
        ctx.fillEllipse(in: CGRect(x: b.to.x - flash * 0.5, y: b.to.y - flash * 0.5, width: flash, height: flash))
        ctx.restoreGState()
    }

    /// Iron Man Palm Repulsor Blast: focused high-velocity cyan particle ray,
    /// traveling plasma ring, palm muzzle flare, and electric impact spark burst.
    private func drawRepulsor(_ ctx: CGContext, _ b: Beam) {
        let k = max(0, min(1, b.life / 0.2))
        let dx = b.to.x - b.from.x, dy = b.to.y - b.from.y
        let len = max(1, hypot(dx, dy))
        let angle = atan2(dy, dx)
        ctx.saveGState()
        ctx.setBlendMode(.plusLighter)
        ctx.translateBy(x: b.from.x, y: b.from.y)
        ctx.rotate(by: angle)

        // Focused cyan repulsor ray
        ctx.setLineCap(.round)
        ctx.setStrokeColor(NSColor(calibratedRed: 0.0, green: 0.92, blue: 1.0, alpha: 0.92 * k).cgColor)
        ctx.setLineWidth(9 * k)
        ctx.move(to: .zero); ctx.addLine(to: CGPoint(x: len, y: 0)); ctx.strokePath()

        // Pure white core ray
        ctx.setStrokeColor(NSColor(white: 1.0, alpha: 0.98 * k).cgColor)
        ctx.setLineWidth(3 * k)
        ctx.move(to: .zero); ctx.addLine(to: CGPoint(x: len, y: 0)); ctx.strokePath()

        // Palm muzzle flare
        let flare: CGFloat = 16 * k
        ctx.setFillColor(NSColor(calibratedRed: 0.0, green: 0.94, blue: 1.0, alpha: 0.95 * k).cgColor)
        ctx.fillEllipse(in: CGRect(x: -flare, y: -flare, width: flare * 2, height: flare * 2))
        ctx.setFillColor(NSColor(white: 1.0, alpha: 0.98 * k).cgColor)
        ctx.fillEllipse(in: CGRect(x: -flare * 0.45, y: -flare * 0.45, width: flare * 0.9, height: flare * 0.9))

        // Traveling plasma ring
        let prog = CGFloat(1.0 - k)
        let ringX = len * (0.3 + 0.7 * prog)
        let ringR: CGFloat = 12 * (0.8 + 0.4 * k)
        ctx.setStrokeColor(NSColor(calibratedRed: 0.6, green: 0.96, blue: 1.0, alpha: 0.9 * k).cgColor)
        ctx.setLineWidth(2.0)
        ctx.strokeEllipse(in: CGRect(x: ringX - ringR * 0.4, y: -ringR, width: ringR * 0.8, height: ringR * 2))

        ctx.restoreGState()

        // Electric impact spark burst at target
        let flash = 20 * (1.25 - k)
        ctx.saveGState()
        ctx.setBlendMode(.plusLighter)
        ctx.setFillColor(NSColor(calibratedRed: 0.0, green: 0.9, blue: 1.0, alpha: 0.85 * k).cgColor)
        ctx.fillEllipse(in: CGRect(x: b.to.x - flash, y: b.to.y - flash, width: flash * 2, height: flash * 2))
        ctx.setFillColor(NSColor(white: 1.0, alpha: 0.95 * k).cgColor)
        ctx.fillEllipse(in: CGRect(x: b.to.x - flash * 0.45, y: b.to.y - flash * 0.45, width: flash * 0.9, height: flash * 0.9))
        ctx.restoreGState()
    }

    /// Naruto's spiraling Rasenshuriken: swirling double-helix cyan chakra beam with spinning 4-blade wind shuriken at target
    private func drawRasenshuriken(_ ctx: CGContext, _ b: Beam) {
        let k = max(0, min(1, b.life / 0.35))
        let dx = b.to.x - b.from.x, dy = b.to.y - b.from.y
        let len = max(1, hypot(dx, dy))
        let angle = atan2(dy, dx)
        ctx.saveGState()
        ctx.setBlendMode(.plusLighter)
        ctx.translateBy(x: b.from.x, y: b.from.y)
        ctx.rotate(by: angle)

        // Core cyan chakra beam
        let w: CGFloat = 18 * (0.8 + k * 0.5)
        ctx.setFillColor(NSColor(calibratedRed: 0.0, green: 0.85, blue: 1.0, alpha: 0.5 * k).cgColor)
        ctx.fill(CGRect(x: 0, y: -w / 2, width: len, height: w))

        // Inner pure white core
        ctx.setFillColor(NSColor(calibratedRed: 0.9, green: 1.0, blue: 1.0, alpha: 0.9 * k).cgColor)
        ctx.fill(CGRect(x: 0, y: -w * 0.22, width: len, height: w * 0.44))

        // Helical swirling chakra lines
        ctx.setStrokeColor(NSColor(calibratedRed: 0.2, green: 0.95, blue: 1.0, alpha: 0.85 * k).cgColor)
        ctx.setLineWidth(2.5)
        ctx.beginPath()
        let steps = 12
        for s in 0...steps {
            let u = CGFloat(s) / CGFloat(steps)
            let px = len * u
            let py = sin(u * .pi * 4 + b.life * 25) * w * 0.85
            if s == 0 { ctx.move(to: CGPoint(x: px, y: py)) }
            else { ctx.addLine(to: CGPoint(x: px, y: py)) }
        }
        ctx.strokePath()

        // Rotating 4-blade Rasenshuriken at target
        ctx.translateBy(x: len, y: 0)
        ctx.rotate(by: b.life * 35)

        let bladeLen: CGFloat = 32 * (0.8 + k * 0.5)
        let bladeW: CGFloat = bladeLen * 0.38
        ctx.setFillColor(NSColor(calibratedRed: 0.0, green: 0.92, blue: 1.0, alpha: 0.85 * k).cgColor)
        for i in 0..<4 {
            ctx.saveGState()
            ctx.rotate(by: CGFloat(i) * .pi / 2)
            ctx.beginPath()
            ctx.move(to: .zero)
            ctx.addQuadCurve(to: CGPoint(x: bladeLen, y: 0), control: CGPoint(x: bladeLen * 0.5, y: bladeW))
            ctx.addQuadCurve(to: .zero, control: CGPoint(x: bladeLen * 0.5, y: -bladeW * 0.3))
            ctx.fillPath()
            ctx.restoreGState()
        }

        // Central dense Rasengan sphere
        let coreR: CGFloat = 14 * (0.8 + k * 0.4)
        ctx.setFillColor(NSColor(calibratedRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.95 * k).cgColor)
        ctx.fillEllipse(in: CGRect(x: -coreR, y: -coreR, width: coreR * 2, height: coreR * 2))

        ctx.restoreGState()
    }

    /// Naruto's Chakra Shuriken: spinning 4-point ninja star slicing through the target
    private func drawShuriken(_ ctx: CGContext, _ b: Beam) {
        let k = max(0, min(1, b.life / 0.2))
        ctx.saveGState()
        ctx.setBlendMode(.plusLighter)

        // Trail line
        ctx.setStrokeColor(NSColor(calibratedRed: 1.0, green: 0.55, blue: 0.0, alpha: 0.6 * k).cgColor)
        ctx.setLineWidth(2.5 * k)
        ctx.beginPath()
        ctx.move(to: b.from)
        ctx.addLine(to: b.to)
        ctx.strokePath()

        // Spinning Shuriken at target
        ctx.translateBy(x: b.to.x, y: b.to.y)
        ctx.rotate(by: b.life * 45)

        let starR: CGFloat = 16 * (0.8 + k * 0.3)
        ctx.setFillColor(NSColor(calibratedRed: 0.15, green: 0.15, blue: 0.2, alpha: 0.95 * k).cgColor)
        ctx.setStrokeColor(NSColor(calibratedRed: 0.0, green: 0.9, blue: 1.0, alpha: 0.95 * k).cgColor)
        ctx.setLineWidth(1.5)

        ctx.beginPath()
        for i in 0..<4 {
            let a1 = CGFloat(i) * .pi / 2
            let a2 = a1 + .pi / 4
            let p1 = CGPoint(x: cos(a1) * starR, y: sin(a1) * starR)
            let p2 = CGPoint(x: cos(a2) * (starR * 0.35), y: sin(a2) * (starR * 0.35))
            if i == 0 { ctx.move(to: p1) } else { ctx.addLine(to: p1) }
            ctx.addLine(to: p2)
        }
        ctx.closePath()
        ctx.drawPath(using: .fillStroke)

        // Spark flash
        let spark: CGFloat = 14 * (1.2 - k)
        ctx.setFillColor(NSColor(calibratedRed: 1.0, green: 0.85, blue: 0.2, alpha: 0.85 * k).cgColor)
        ctx.fillEllipse(in: CGRect(x: -spark, y: -spark, width: spark * 2, height: spark * 2))

        ctx.restoreGState()
    }

    /// CR7's Knuckleball: high-speed curving soccer ball with aerodynamic flame trail and goal-corner spark explosion
    private func drawKnuckleball(_ ctx: CGContext, _ b: Beam) {
        let k = max(0, min(1, b.life / 0.2))
        ctx.saveGState()
        ctx.setBlendMode(.plusLighter)

        // Trajectory with slight aerodynamic curve
        let dx = b.to.x - b.from.x, dy = b.to.y - b.from.y
        let midX = (b.from.x + b.to.x) * 0.5 - dy * 0.12 * sin(b.life * 30)
        let midY = (b.from.y + b.to.y) * 0.5 + dx * 0.12 * sin(b.life * 30)

        // Outer green/gold turf trail
        ctx.setStrokeColor(NSColor(calibratedRed: 0.0, green: 0.9, blue: 0.45, alpha: 0.65 * k).cgColor)
        ctx.setLineWidth(4.0 * k)
        ctx.beginPath()
        ctx.move(to: b.from)
        ctx.addQuadCurve(to: b.to, control: CGPoint(x: midX, y: midY))
        ctx.strokePath()

        // Inner white blazing trail
        ctx.setStrokeColor(NSColor(calibratedRed: 1.0, green: 1.0, blue: 0.95, alpha: 0.9 * k).cgColor)
        ctx.setLineWidth(1.8 * k)
        ctx.beginPath()
        ctx.move(to: b.from)
        ctx.addQuadCurve(to: b.to, control: CGPoint(x: midX, y: midY))
        ctx.strokePath()

        // Spinning Soccer Ball at target
        ctx.translateBy(x: b.to.x, y: b.to.y)
        ctx.rotate(by: b.life * 40)

        let ballR: CGFloat = 13 * (0.85 + k * 0.35)
        // White ball base
        ctx.setFillColor(NSColor(calibratedRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.95 * k).cgColor)
        ctx.fillEllipse(in: CGRect(x: -ballR, y: -ballR, width: ballR * 2, height: ballR * 2))

        // Hexagonal black pentagon patches
        ctx.setFillColor(NSColor(calibratedRed: 0.1, green: 0.1, blue: 0.15, alpha: 0.95 * k).cgColor)
        let patchR = ballR * 0.38
        ctx.fillEllipse(in: CGRect(x: -patchR, y: -patchR, width: patchR * 2, height: patchR * 2))
        for i in 0..<5 {
            let a = CGFloat(i) * .pi * 2 / 5
            let px = cos(a) * (ballR * 0.65)
            let py = sin(a) * (ballR * 0.65)
            ctx.fillEllipse(in: CGRect(x: px - patchR * 0.5, y: py - patchR * 0.5, width: patchR, height: patchR))
        }

        // Impact spark ring
        let spark: CGFloat = 16 * (1.2 - k)
        ctx.setStrokeColor(NSColor(calibratedRed: 0.0, green: 1.0, blue: 0.5, alpha: 0.85 * k).cgColor)
        ctx.setLineWidth(1.5)
        ctx.strokeEllipse(in: CGRect(x: -spark, y: -spark, width: spark * 2, height: spark * 2))

        ctx.restoreGState()
    }

    /// CR7's SIUUU Strike: supersonic golden comet soccer ball with goal-net geometry, concentric golden shockwaves, and confetti sparks
    private func drawSiuuu(_ ctx: CGContext, _ b: Beam) {
        let k = max(0, min(1, b.life / 0.35))
        let dx = b.to.x - b.from.x, dy = b.to.y - b.from.y
        let len = max(1, hypot(dx, dy))
        let angle = atan2(dy, dx)
        ctx.saveGState()
        ctx.setBlendMode(.plusLighter)
        ctx.translateBy(x: b.from.x, y: b.from.y)
        ctx.rotate(by: angle)

        // Golden fiery energy beam
        let w: CGFloat = 16 * (0.8 + k * 0.6)
        ctx.setFillColor(NSColor(calibratedRed: 1.0, green: 0.8, blue: 0.1, alpha: 0.45 * k).cgColor)
        ctx.fill(CGRect(x: 0, y: -w / 2, width: len, height: w))

        // Intense emerald-gold core beam
        ctx.setFillColor(NSColor(calibratedRed: 0.2, green: 1.0, blue: 0.5, alpha: 0.85 * k).cgColor)
        ctx.fill(CGRect(x: 0, y: -w * 0.22, width: len, height: w * 0.44))

        // Traveling golden energy pulses along trajectory
        ctx.setStrokeColor(NSColor(calibratedRed: 1.0, green: 0.95, blue: 0.4, alpha: 0.9 * k).cgColor)
        ctx.setLineWidth(2.0)
        let ringCount = 4
        for r in 1...ringCount {
            let pos = ((CGFloat(r) / CGFloat(ringCount)) * len + b.life * 400).truncatingRemainder(dividingBy: len)
            ctx.strokeEllipse(in: CGRect(x: pos - 4, y: -w * 0.7, width: 8, height: w * 1.4))
        }

        // At target: Goal net geometry + explosive golden SIUUU shockwave
        ctx.translateBy(x: len, y: 0)

        // Expanding concentric golden shockwaves
        let burstR = 36 * (1.3 - k * 0.5)
        ctx.setStrokeColor(NSColor(calibratedRed: 1.0, green: 0.85, blue: 0.2, alpha: 0.9 * k).cgColor)
        ctx.setLineWidth(2.5)
        ctx.strokeEllipse(in: CGRect(x: -burstR, y: -burstR, width: burstR * 2, height: burstR * 2))

        // Goal net lattice grid at impact
        let netSize: CGFloat = 26 * (0.8 + k * 0.4)
        ctx.setStrokeColor(NSColor(calibratedRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.75 * k).cgColor)
        ctx.setLineWidth(1.2)
        ctx.beginPath()
        for i in -2...2 {
            let offset = CGFloat(i) * (netSize * 0.35)
            ctx.move(to: CGPoint(x: offset, y: -netSize))
            ctx.addLine(to: CGPoint(x: offset, y: netSize))
            ctx.move(to: CGPoint(x: -netSize, y: offset))
            ctx.addLine(to: CGPoint(x: netSize, y: offset))
        }
        ctx.strokePath()

        // Rotating golden soccer ball core
        ctx.rotate(by: b.life * 50)
        let ballR: CGFloat = 16 * (0.85 + k * 0.4)
        ctx.setFillColor(NSColor(calibratedRed: 1.0, green: 0.92, blue: 0.3, alpha: 0.98 * k).cgColor)
        ctx.fillEllipse(in: CGRect(x: -ballR, y: -ballR, width: ballR * 2, height: ballR * 2))

        // White core center
        let whiteCore = ballR * 0.45
        ctx.setFillColor(NSColor(calibratedRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.98 * k).cgColor)
        ctx.fillEllipse(in: CGRect(x: -whiteCore, y: -whiteCore, width: whiteCore * 2, height: whiteCore * 2))

        ctx.restoreGState()
    }

    /// Olaf's Snowball & Blizzard volley: arcing snowballs with powdery frost trails and snow-puff impacts (never a laser!).
    private func drawOlafSnowball(_ ctx: CGContext, _ b: Beam, barrage: Bool) {
        let total: CGFloat = barrage ? 0.42 : 0.35
        let k = max(0, min(1, b.life / total))
        let count = barrage ? 3 : 1
        let dist = hypot(b.to.x - b.from.x, b.to.y - b.from.y)
        let baseArch = min(64, max(22, dist * 0.18))

        ctx.saveGState()
        for i in 0..<count {
            let delay = CGFloat(i) * 0.16
            let prog = max(0, min(1, (1.0 - k - delay) / (1.0 - delay)))
            if prog <= 0 { continue }
            let arch = baseArch + CGFloat(i) * 14
            let cx = b.from.x + (b.to.x - b.from.x) * prog
            let cy = b.from.y + (b.to.y - b.from.y) * prog + sin(prog * .pi) * arch

            // Soft powdery frost trail
            for s in 1...5 {
                let u = CGFloat(s) / 5.0
                let tp = max(0, prog - u * 0.14)
                let tx = b.from.x + (b.to.x - b.from.x) * tp
                let ty = b.from.y + (b.to.y - b.from.y) * tp + sin(tp * .pi) * arch
                let tr: CGFloat = (barrage ? 7.5 : 6.5) * (1.0 - u * 0.65)
                ctx.setFillColor(NSColor(calibratedRed: 0.88, green: 0.96, blue: 1.0, alpha: 0.48 * k * (1.0 - u)).cgColor)
                ctx.fillEllipse(in: CGRect(x: tx - tr, y: ty - tr, width: tr * 2, height: tr * 2))
            }

            // Crisp shaded snowball sphere
            let ballR: CGFloat = barrage ? 11.5 - CGFloat(i) * 1.2 : 10.5
            ctx.setFillColor(NSColor(calibratedRed: 0.72, green: 0.88, blue: 0.98, alpha: 0.96).cgColor)
            ctx.fillEllipse(in: CGRect(x: cx - ballR, y: cy - ballR, width: ballR * 2, height: ballR * 2))
            ctx.setFillColor(NSColor(calibratedRed: 0.97, green: 0.99, blue: 1.0, alpha: 0.98).cgColor)
            ctx.fillEllipse(in: CGRect(x: cx - ballR * 0.82, y: cy - ballR * 0.66, width: ballR * 1.56, height: ballR * 1.56))
            ctx.setStrokeColor(NSColor(calibratedRed: 0.46, green: 0.70, blue: 0.88, alpha: 0.62).cgColor)
            ctx.setLineWidth(1.2)
            ctx.strokeEllipse(in: CGRect(x: cx - ballR, y: cy - ballR, width: ballR * 2, height: ballR * 2))
        }

        // Fluffy snow-puff burst on impact
        if k < 0.42 {
            let burst = 1.0 - (k / 0.42)
            let puffs = barrage ? 8 : 5
            for i in 0..<puffs {
                let ang = (CGFloat(i) / CGFloat(puffs)) * .pi * 2
                let d = (barrage ? 34 : 20) * burst
                let pr = (barrage ? 10 : 7) * (1.0 - burst * 0.6)
                let px = b.to.x + cos(ang) * d
                let py = b.to.y + sin(ang) * d
                ctx.setFillColor(NSColor(calibratedRed: 0.95, green: 0.99, blue: 1.0, alpha: (1.0 - burst) * 0.9).cgColor)
                ctx.fillEllipse(in: CGRect(x: px - pr, y: py - pr, width: pr * 2, height: pr * 2))
            }
        }
        ctx.restoreGState()
    }

    /// What Tock, Bramble, Cinder, Marrow and Pip throw. Matches the shapes in bitling.html:
    /// the thing arcs over, then breaks into pieces where it lands.
    private func drawPetShot(_ ctx: CGContext, _ b: Beam, _ shot: PetShot) {
        let progress = 1 - max(0, min(1, b.life / 0.35))
        let go = min(1, progress / 0.6), burst = max(0, (progress - 0.6) / 0.4)
        let dx = b.to.x - b.from.x, dy = b.to.y - b.from.y
        let arch = min(60, max(18, hypot(dx, dy) * 0.16))
        let (fill, accent, ink) = shot.colors
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        ctx.setStrokeColor(ink)
        ctx.setLineWidth(2)
        if go < 1 {
            ctx.translateBy(x: b.from.x + dx * go, y: b.from.y + dy * go + sin(go * .pi) * arch)
            // Spinners turn; the ember and the dart point where they are heading.
            ctx.rotate(by: shot.spins ? -go * 9 : atan2(dy + cos(go * .pi) * .pi * arch, dx))
            drawPetShotBody(ctx, shot, fill: fill, accent: accent)
            return
        }
        ctx.setAlpha(1 - burst * burst)
        for i in 0..<8 {
            let angle = CGFloat(i) / 8 * .pi * 2 + 0.4
            let reach = (8 + 24 * burst) * (i % 2 == 0 ? 1 : 0.65), size = 4.5 * (1 - 0.6 * burst)
            ctx.setFillColor(i % 2 == 0 ? fill : accent)
            ctx.addEllipse(in: CGRect(x: b.to.x + cos(angle) * reach - size, y: b.to.y + sin(angle) * reach - size, width: size * 2, height: size * 2))
            ctx.drawPath(using: .fillStroke)
        }
    }

    private func drawPetShotBody(_ ctx: CGContext, _ shot: PetShot, fill: CGColor, accent: CGColor) {
        func polygon(_ points: [CGPoint], _ color: CGColor) {
            ctx.setFillColor(color)
            ctx.addLines(between: points)
            ctx.closePath()
            ctx.drawPath(using: .fillStroke)
        }
        func disc(_ radius: CGFloat, _ color: CGColor) {
            ctx.setFillColor(color)
            ctx.addEllipse(in: CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2))
            ctx.drawPath(using: .fillStroke)
        }
        func spiked(_ steps: Int, _ radius: (Int) -> CGFloat) -> [CGPoint] {
            (0..<steps).map { i in
                let angle = CGFloat(i) / CGFloat(steps) * .pi * 2
                return CGPoint(x: cos(angle) * radius(i), y: sin(angle) * radius(i))
            }
        }
        switch shot {
        case .gear:
            polygon(spiked(32) { $0 % 4 < 2 ? 13 : 9.5 }, fill)
            disc(3.5, accent)
        case .seedpod:
            polygon(spiked(16) { $0 % 2 == 0 ? 13 : 7.5 }, fill)
            disc(4.5, accent)
        case .ember:
            polygon([CGPoint(x: 2, y: 8), CGPoint(x: -14, y: 5), CGPoint(x: -26, y: 1), CGPoint(x: -15, y: -3), CGPoint(x: 2, y: -8)], accent)
            polygon([CGPoint(x: -7, y: 5), CGPoint(x: 1, y: 9), CGPoint(x: 9, y: 4), CGPoint(x: 8, y: -5), CGPoint(x: 0, y: -9), CGPoint(x: -8, y: -4)], fill)
        case .bubble:
            disc(12, fill)
            ctx.setStrokeColor(accent)
            ctx.addArc(center: .zero, radius: 7.5, startAngle: 1.7, endAngle: 2.9, clockwise: false)
            ctx.strokePath()
        case .dart:
            polygon([CGPoint(x: 19, y: 0), CGPoint(x: -15, y: 9), CGPoint(x: -9, y: 0)], fill)
            polygon([CGPoint(x: 19, y: 0), CGPoint(x: -9, y: 0), CGPoint(x: -15, y: -7)], accent)
        case .thunderring:
            ctx.setLineWidth(5.5)
            ctx.addEllipse(in: CGRect(x: -7, y: -13, width: 14, height: 26))
            ctx.strokePath()
            ctx.setStrokeColor(fill)
            ctx.setLineWidth(3)
            ctx.addEllipse(in: CGRect(x: -7, y: -13, width: 14, height: 26))
            ctx.strokePath()
            ctx.setStrokeColor(accent)
            ctx.setLineWidth(2)
            ctx.addEllipse(in: CGRect(x: -4, y: -8, width: 8, height: 16))
            ctx.strokePath()
        case .windpalm:
            ctx.setLineWidth(6)
            ctx.addArc(center: CGPoint(x: -8, y: 0), radius: 14, startAngle: -0.9, endAngle: 0.9, clockwise: false)
            ctx.strokePath()
            ctx.setStrokeColor(fill)
            ctx.setLineWidth(3.5)
            ctx.addArc(center: CGPoint(x: -8, y: 0), radius: 14, startAngle: -0.9, endAngle: 0.9, clockwise: false)
            ctx.strokePath()
            ctx.setStrokeColor(accent)
            ctx.setLineWidth(2)
            ctx.addArc(center: CGPoint(x: -12, y: 0), radius: 10, startAngle: -0.75, endAngle: 0.75, clockwise: false)
            ctx.strokePath()
        case .hotbolt:
            polygon([CGPoint(x: -13, y: -4), CGPoint(x: 9, y: -4), CGPoint(x: 16, y: 0), CGPoint(x: 9, y: 4), CGPoint(x: -13, y: 4)], fill)
            polygon([CGPoint(x: -15, y: -7), CGPoint(x: -9, y: -7), CGPoint(x: -9, y: 7), CGPoint(x: -15, y: 7)], accent)
        case .ribbon:
            ctx.setLineWidth(6.5)
            ctx.move(to: CGPoint(x: -18, y: -3))
            ctx.addQuadCurve(to: CGPoint(x: 16, y: 2), control: CGPoint(x: 0, y: 12))
            ctx.strokePath()
            ctx.setStrokeColor(fill)
            ctx.setLineWidth(3.5)
            ctx.move(to: CGPoint(x: -18, y: -3))
            ctx.addQuadCurve(to: CGPoint(x: 16, y: 2), control: CGPoint(x: 0, y: 12))
            ctx.strokePath()
            disc(3.5, accent)
        case .paperstar:
            polygon([
                CGPoint(x: 0, y: -14), CGPoint(x: 4, y: -4), CGPoint(x: 14, y: 0), CGPoint(x: 4, y: 4),
                CGPoint(x: 0, y: 14), CGPoint(x: -4, y: 4), CGPoint(x: -14, y: 0), CGPoint(x: -4, y: -4),
            ], fill)
            disc(3, accent)
        case .volley:
            disc(11.5, fill)
            polygon([CGPoint(x: 0, y: -5), CGPoint(x: 5, y: -1), CGPoint(x: 3, y: 4), CGPoint(x: -3, y: 4), CGPoint(x: -5, y: -1)], accent)
        }
    }

    /// Super Mario's Bouncing Fireball: rotating 8-bit fireball orb with fiery trail and retro pixel burst at target
    private func drawMarioFireball(_ ctx: CGContext, _ b: Beam) {
        let k = max(0, min(1, b.life / 0.32))
        let prog = 1.0 - k // 0 (start) to 1 (target)
        let currX = b.from.x + (b.to.x - b.from.x) * prog
        // Add a bouncy parabolic arch to the trajectory
        let arch = sin(prog * .pi * 2) * -24.0
        let currY = b.from.y + (b.to.y - b.from.y) * prog + arch

        ctx.saveGState()
        ctx.setBlendMode(.plusLighter)

        // Trailing fireball embers
        let steps = 6
        for s in 1...steps {
            let u = CGFloat(s) / CGFloat(steps)
            let trailProg = max(0, prog - u * 0.15)
            let tx = b.from.x + (b.to.x - b.from.x) * trailProg
            let ty = b.from.y + (b.to.y - b.from.y) * trailProg + sin(trailProg * .pi * 2) * -24.0
            let trailR: CGFloat = 8 * (1.0 - u * 0.7) * k
            ctx.setFillColor(NSColor(calibratedRed: 1.0, green: 0.3 + 0.5 * u, blue: 0.05, alpha: 0.6 * k * (1.0 - u)).cgColor)
            ctx.fillEllipse(in: CGRect(x: tx - trailR, y: ty - trailR, width: trailR * 2, height: trailR * 2))
        }

        // Rotating fireball orb
        ctx.translateBy(x: currX, y: currY)
        ctx.rotate(by: b.life * 40)

        // Outer red-orange flame petals
        let orbR: CGFloat = 13 * (0.8 + k * 0.3)
        ctx.setFillColor(NSColor(calibratedRed: 1.0, green: 0.22, blue: 0.05, alpha: 0.95 * k).cgColor)
        for i in 0..<4 {
            let a = CGFloat(i) * .pi / 2
            let ox = cos(a) * (orbR * 0.35)
            let oy = sin(a) * (orbR * 0.35)
            let petalR = orbR * 0.75
            ctx.fillEllipse(in: CGRect(x: ox - petalR * 0.5, y: oy - petalR * 0.5, width: petalR, height: petalR))
        }

        // Inner golden yellow fiery core
        let yellowR = orbR * 0.65
        ctx.setFillColor(NSColor(calibratedRed: 1.0, green: 0.88, blue: 0.12, alpha: 0.98 * k).cgColor)
        ctx.fillEllipse(in: CGRect(x: -yellowR, y: -yellowR, width: yellowR * 2, height: yellowR * 2))

        // Center white-hot kernel
        let whiteR = orbR * 0.32
        ctx.setFillColor(NSColor(calibratedRed: 1.0, green: 1.0, blue: 0.9, alpha: 0.98 * k).cgColor)
        ctx.fillEllipse(in: CGRect(x: -whiteR, y: -whiteR, width: whiteR * 2, height: whiteR * 2))

        ctx.restoreGState()

        // Authentic retro 8-bit starburst spark burst at target
        let flash = 24 * (1.3 - k)
        ctx.saveGState()
        ctx.setBlendMode(.plusLighter)
        ctx.setFillColor(NSColor(calibratedRed: 1.0, green: 0.4, blue: 0.05, alpha: 0.85 * k).cgColor)
        ctx.fillEllipse(in: CGRect(x: b.to.x - flash, y: b.to.y - flash, width: flash * 2, height: flash * 2))

        // 8-direction pixel sparks
        for dir in 0..<8 {
            let angle = CGFloat(dir) * .pi / 4
            let spDist = flash * 1.1
            let sx = b.to.x + cos(angle) * spDist
            let sy = b.to.y + sin(angle) * spDist
            let spSize: CGFloat = 5.0 * k
            ctx.setFillColor(NSColor(calibratedRed: 1.0, green: 0.9, blue: 0.2, alpha: 0.95 * k).cgColor)
            ctx.fill(CGRect(x: sx - spSize / 2, y: sy - spSize / 2, width: spSize, height: spSize))
        }
        ctx.restoreGState()
    }

    /// Super Mario's Jump Stomp: dynamic leap shockwave with Super Star burst and coin particles
    private func drawMarioStomp(_ ctx: CGContext, _ b: Beam) {
        let k = max(0, min(1, b.life / 0.2))
        ctx.saveGState()
        ctx.setBlendMode(.plusLighter)

        // Downward impact beam line
        ctx.setStrokeColor(NSColor(calibratedRed: 1.0, green: 0.85, blue: 0.15, alpha: 0.75 * k).cgColor)
        ctx.setLineWidth(3.0 * k)
        ctx.beginPath()
        ctx.move(to: b.from)
        ctx.addLine(to: b.to)
        ctx.strokePath()

        // Expanding ground stomp shockwave rings
        ctx.translateBy(x: b.to.x, y: b.to.y)
        let ringR = 26 * (1.3 - k * 0.6)
        ctx.setStrokeColor(NSColor(calibratedRed: 1.0, green: 0.8, blue: 0.1, alpha: 0.9 * k).cgColor)
        ctx.setLineWidth(2.5)
        ctx.strokeEllipse(in: CGRect(x: -ringR, y: -ringR * 0.4, width: ringR * 2, height: ringR * 0.8))

        let innerRingR = ringR * 0.55
        ctx.setStrokeColor(NSColor(calibratedRed: 1.0, green: 0.95, blue: 0.4, alpha: 0.95 * k).cgColor)
        ctx.setLineWidth(1.8)
        ctx.strokeEllipse(in: CGRect(x: -innerRingR, y: -innerRingR * 0.4, width: innerRingR * 2, height: innerRingR * 0.8))

        // Mario 5-point Super Star impact burst
        ctx.rotate(by: b.life * 25)
        let starR: CGFloat = 16 * (0.8 + k * 0.4)
        ctx.setFillColor(NSColor(calibratedRed: 1.0, green: 0.9, blue: 0.1, alpha: 0.95 * k).cgColor)
        ctx.beginPath()
        for i in 0..<5 {
            let a1 = CGFloat(i) * (.pi * 2 / 5) - .pi / 2
            let a2 = a1 + .pi / 5
            let p1 = CGPoint(x: cos(a1) * starR, y: sin(a1) * starR)
            let p2 = CGPoint(x: cos(a2) * (starR * 0.42), y: sin(a2) * (starR * 0.42))
            if i == 0 { ctx.move(to: p1) } else { ctx.addLine(to: p1) }
            ctx.addLine(to: p2)
        }
        ctx.closePath()
        ctx.fillPath()

        ctx.restoreGState()
    }

    /// DBZ Ki Blast / Energy Ball: a fast, searing sphere of condensed ki flying across the screen,
    /// trailed by golden/cyan plasma flames and exploding on impact into bright ki sparks.
    private func drawEnergyBall(_ ctx: CGContext, _ b: Beam) {
        let k = max(0, min(1, b.life / 0.2))
        let prog = 1.0 - k // 0 to 1 as life drops
        let currX = b.from.x + (b.to.x - b.from.x) * prog
        let currY = b.from.y + (b.to.y - b.from.y) * prog
        let dx = b.to.x - b.from.x, dy = b.to.y - b.from.y
        let angle = atan2(dy, dx)

        ctx.saveGState()
        ctx.setBlendMode(.plusLighter)

        // Trailing ki streak behind the projectile
        let tailLen: CGFloat = 32
        let tx = currX - cos(angle) * tailLen
        let ty = currY - sin(angle) * tailLen
        ctx.setLineCap(.round)
        ctx.setStrokeColor(NSColor(calibratedRed: 1.0, green: 0.82, blue: 0.2, alpha: 0.6 * k).cgColor)
        ctx.setLineWidth(14)
        ctx.move(to: CGPoint(x: tx, y: ty)); ctx.addLine(to: CGPoint(x: currX, y: currY)); ctx.strokePath()

        ctx.setStrokeColor(NSColor(white: 1.0, alpha: 0.9 * k).cgColor)
        ctx.setLineWidth(6)
        ctx.move(to: CGPoint(x: tx * 0.5 + currX * 0.5, y: ty * 0.5 + currY * 0.5)); ctx.addLine(to: CGPoint(x: currX, y: currY)); ctx.strokePath()

        // Glowing outer ki orb
        let r: CGFloat = 16
        ctx.setFillColor(NSColor(calibratedRed: 1.0, green: 0.85, blue: 0.25, alpha: 0.75 * k).cgColor)
        ctx.fillEllipse(in: CGRect(x: currX - r, y: currY - r, width: r * 2, height: r * 2))

        // Electric cyan/gold halo ring
        let rAura = r * 1.5
        ctx.setFillColor(NSColor(calibratedRed: 0.35, green: 0.9, blue: 1.0, alpha: 0.45 * k).cgColor)
        ctx.fillEllipse(in: CGRect(x: currX - rAura, y: currY - rAura, width: rAura * 2, height: rAura * 2))

        // Incandescent white core
        let rCore: CGFloat = 8
        ctx.setFillColor(NSColor(white: 1.0, alpha: 0.98 * k).cgColor)
        ctx.fillEllipse(in: CGRect(x: currX - rCore, y: currY - rCore, width: rCore * 2, height: rCore * 2))

        // Impact explosion at the beetle
        if prog > 0.45 {
            let burstK = (prog - 0.45) / 0.55
            let burstR = 24 * burstK
            ctx.setFillColor(NSColor(calibratedRed: 1.0, green: 0.88, blue: 0.3, alpha: 0.9 * (1.0 - burstK)).cgColor)
            ctx.fillEllipse(in: CGRect(x: b.to.x - burstR, y: b.to.y - burstR, width: burstR * 2, height: burstR * 2))
            ctx.setFillColor(NSColor(white: 1.0, alpha: 0.95 * (1.0 - burstK)).cgColor)
            ctx.fillEllipse(in: CGRect(x: b.to.x - burstR * 0.5, y: b.to.y - burstR * 0.5, width: burstR, height: burstR))
        }

        ctx.restoreGState()
    }

    /// Pikachu's 100,000-Volt Thunderbolt: a multi-layered jagged lightning bolt crashing
    /// down from the sky directly onto the boss bug, triggering ground shockwaves and dancing electric arcs.
    private func drawThunderbolt(_ ctx: CGContext, _ b: Beam) {
        let k = max(0, min(1, b.life / 0.25))
        ctx.saveGState()
        ctx.setBlendMode(.plusLighter)

        let target = b.to
        let skyY: CGFloat = max(target.y + 700, 1000)
        let totalH = skyY - target.y
        let segs = 8

        // Deterministic pseudo-random jitter based on coordinates and life
        func jitter(_ idx: Int) -> CGFloat {
            let s = sin(Double(idx) * 4.3 + Double(b.life) * 40.0)
            return CGFloat(s) * 35.0
        }

        var points: [CGPoint] = []
        points.append(CGPoint(x: target.x + jitter(0) * 0.4, y: skyY))
        for i in 1..<segs {
            let frac = CGFloat(i) / CGFloat(segs)
            let py = skyY - totalH * frac
            let px = target.x + jitter(i) * (1.0 - frac * 0.5)
            points.append(CGPoint(x: px, y: py))
        }
        points.append(target)

        // 1. Broad outer golden-electric aura
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setStrokeColor(NSColor(calibratedRed: 1.0, green: 0.85, blue: 0.1, alpha: 0.65 * k).cgColor)
        ctx.setLineWidth(24 * k)
        ctx.beginPath()
        ctx.move(to: points[0])
        for pt in points.dropFirst() { ctx.addLine(to: pt) }
        ctx.strokePath()

        // 2. High-voltage electric yellow sheath
        ctx.setStrokeColor(NSColor(calibratedRed: 1.0, green: 0.95, blue: 0.35, alpha: 0.88 * k).cgColor)
        ctx.setLineWidth(11 * k)
        ctx.beginPath()
        ctx.move(to: points[0])
        for pt in points.dropFirst() { ctx.addLine(to: pt) }
        ctx.strokePath()

        // 3. Blinding white-hot core
        ctx.setStrokeColor(NSColor(white: 1.0, alpha: 0.98 * k).cgColor)
        ctx.setLineWidth(3.8 * k)
        ctx.beginPath()
        ctx.move(to: points[0])
        for pt in points.dropFirst() { ctx.addLine(to: pt) }
        ctx.strokePath()

        // Secondary fork lightning
        if segs >= 5 {
            let forkStart = points[segs / 2]
            ctx.setStrokeColor(NSColor(calibratedRed: 1.0, green: 0.92, blue: 0.4, alpha: 0.75 * k).cgColor)
            ctx.setLineWidth(4.0 * k)
            ctx.beginPath()
            ctx.move(to: forkStart)
            ctx.addLine(to: CGPoint(x: forkStart.x + 42, y: forkStart.y - 30))
            ctx.addLine(to: CGPoint(x: forkStart.x + 65, y: forkStart.y - 50))
            ctx.strokePath()
        }

        // Ground shockwave impact ring
        let impactR = 48.0 * (1.4 - k * 0.4)
        ctx.setFillColor(NSColor(calibratedRed: 1.0, green: 0.9, blue: 0.2, alpha: 0.7 * k).cgColor)
        ctx.fillEllipse(in: CGRect(x: target.x - impactR, y: target.y - impactR * 0.45, width: impactR * 2, height: impactR * 0.9))
        ctx.setFillColor(NSColor(white: 1.0, alpha: 0.9 * k).cgColor)
        ctx.fillEllipse(in: CGRect(x: target.x - impactR * 0.45, y: target.y - impactR * 0.22, width: impactR * 0.9, height: impactR * 0.44))

        // Dancing electric ground arcs
        ctx.setStrokeColor(NSColor(white: 1.0, alpha: 0.85 * k).cgColor)
        ctx.setLineWidth(2.0)
        for a in 0..<6 {
            let ang = (Double(a) / 6.0) * .pi * 2
            let dist = impactR * (0.8 + 0.3 * sin(Double(a) * 2.1 + Double(b.life) * 25.0))
            ctx.beginPath()
            ctx.move(to: target)
            ctx.addLine(to: CGPoint(x: target.x + CGFloat(cos(ang)) * dist, y: target.y + CGFloat(sin(ang)) * dist * 0.4))
            ctx.strokePath()
        }

        ctx.restoreGState()
    }

    /// Pikachu's crackling Electro Ball: high-speed electric plasma sphere with trailing sparks.
    private func drawElectroBall(_ ctx: CGContext, _ b: Beam) {
        let k = max(0, min(1, b.life / 0.2))
        let prog = 1.0 - k
        let currX = b.from.x + (b.to.x - b.from.x) * prog
        let currY = b.from.y + (b.to.y - b.from.y) * prog
        let dx = b.to.x - b.from.x, dy = b.to.y - b.from.y
        let angle = atan2(dy, dx)

        ctx.saveGState()
        ctx.setBlendMode(.plusLighter)

        // Fast electric plasma trail
        let tailLen: CGFloat = 28
        let tx = currX - cos(angle) * tailLen
        let ty = currY - sin(angle) * tailLen
        ctx.setLineCap(.round)
        ctx.setStrokeColor(NSColor(calibratedRed: 1.0, green: 0.9, blue: 0.2, alpha: 0.7 * k).cgColor)
        ctx.setLineWidth(10 * k)
        ctx.move(to: CGPoint(x: tx, y: ty)); ctx.addLine(to: CGPoint(x: currX, y: currY)); ctx.strokePath()

        ctx.setStrokeColor(NSColor(white: 1.0, alpha: 0.95 * k).cgColor)
        ctx.setLineWidth(3.5 * k)
        ctx.move(to: CGPoint(x: tx * 0.4 + currX * 0.6, y: ty * 0.4 + currY * 0.6)); ctx.addLine(to: CGPoint(x: currX, y: currY)); ctx.strokePath()

        // Concentrated electric orb
        let r: CGFloat = 14
        ctx.setFillColor(NSColor(calibratedRed: 1.0, green: 0.92, blue: 0.1, alpha: 0.85 * k).cgColor)
        ctx.fillEllipse(in: CGRect(x: currX - r, y: currY - r, width: r * 2, height: r * 2))

        // Intense white core
        let rCore: CGFloat = 6.5
        ctx.setFillColor(NSColor(white: 1.0, alpha: 0.98 * k).cgColor)
        ctx.fillEllipse(in: CGRect(x: currX - rCore, y: currY - rCore, width: rCore * 2, height: rCore * 2))

        // Crackling electric arcs around ball
        ctx.setStrokeColor(NSColor(white: 1.0, alpha: 0.9 * k).cgColor)
        ctx.setLineWidth(1.6)
        for i in 0..<4 {
            let spAng = (Double(i) / 4.0) * .pi * 2 + Double(b.life) * 30.0
            let dist = r * 1.45
            ctx.beginPath()
            ctx.move(to: CGPoint(x: currX, y: currY))
            ctx.addLine(to: CGPoint(x: currX + CGFloat(cos(spAng)) * dist, y: currY + CGFloat(sin(spAng)) * dist))
            ctx.strokePath()
        }

        // Impact spark explosion at the bug
        if prog > 0.4 {
            let burstK = (prog - 0.4) / 0.6
            let burstR = 26 * burstK
            ctx.setFillColor(NSColor(calibratedRed: 1.0, green: 0.9, blue: 0.25, alpha: 0.9 * (1.0 - burstK)).cgColor)
            ctx.fillEllipse(in: CGRect(x: b.to.x - burstR, y: b.to.y - burstR, width: burstR * 2, height: burstR * 2))
            ctx.setFillColor(NSColor(white: 1.0, alpha: 0.98 * (1.0 - burstK)).cgColor)
            ctx.fillEllipse(in: CGRect(x: b.to.x - burstR * 0.45, y: b.to.y - burstR * 0.45, width: burstR * 0.9, height: burstR * 0.9))
        }

        ctx.restoreGState()
    }

    /// A two handed energy beam: a wide soft bar with a hard white core, a bloom at the
    /// hands and a burst where it lands.
    private func drawBlast(_ ctx: CGContext, _ b: Beam) {
        let k = max(0, min(1, b.life / 0.2))
        let dx = b.to.x - b.from.x, dy = b.to.y - b.from.y
        let len = max(1, hypot(dx, dy))
        let angle = atan2(dy, dx)
        ctx.saveGState()
        ctx.setBlendMode(.plusLighter)
        ctx.translateBy(x: b.from.x, y: b.from.y)
        ctx.rotate(by: angle)
        let width = 17 * (0.65 + k * 0.55)
        ctx.setFillColor(NSColor(calibratedRed: 0.55, green: 0.92, blue: 1, alpha: 0.55 * k).cgColor)
        ctx.fill(CGRect(x: 0, y: -width, width: len, height: width * 2))
        ctx.setFillColor(NSColor(calibratedRed: 0.85, green: 0.99, blue: 1, alpha: 0.75 * k).cgColor)
        ctx.fill(CGRect(x: 0, y: -width * 0.55, width: len, height: width * 1.1))
        ctx.setFillColor(NSColor(white: 1, alpha: 0.95 * k).cgColor)
        ctx.fill(CGRect(x: 0, y: -width * 0.22, width: len, height: width * 0.44))
        let bloom = width * 1.9
        ctx.setFillColor(NSColor(calibratedRed: 0.7, green: 0.96, blue: 1, alpha: 0.7 * k).cgColor)
        ctx.fillEllipse(in: CGRect(x: -bloom, y: -bloom, width: bloom * 2, height: bloom * 2))
        ctx.restoreGState()
        let flash = 20 * (1.3 - k)
        ctx.saveGState()
        ctx.setBlendMode(.plusLighter)
        ctx.setFillColor(NSColor(calibratedRed: 0.85, green: 0.99, blue: 1, alpha: 0.9 * k).cgColor)
        ctx.fillEllipse(in: CGRect(x: b.to.x - flash, y: b.to.y - flash, width: flash * 2, height: flash * 2))
        ctx.restoreGState()
    }

    /// A breath of fire: a widening cone rather than a straight line, three layers
    /// from a dull red edge to a white core.
    private func drawFlame(_ ctx: CGContext, _ b: Beam, spread multiplier: CGFloat) {
        let k = max(0, min(1, b.life / 0.2))
        let dx = b.to.x - b.from.x, dy = b.to.y - b.from.y
        let len = max(1, hypot(dx, dy))
        let nx = -dy / len, ny = dx / len
        ctx.saveGState()
        ctx.setBlendMode(.plusLighter)
        let layers: [(CGFloat, NSColor)] = [
            (30, NSColor(calibratedRed: 1, green: 0.30, blue: 0.04, alpha: 0.40 * k)),
            (18, NSColor(calibratedRed: 1, green: 0.60, blue: 0.14, alpha: 0.58 * k)),
            (8, NSColor(calibratedRed: 1, green: 0.95, blue: 0.76, alpha: 0.92 * k)),
        ]
        for (width, colour) in layers {
            let spread = width * multiplier * (1.3 - k * 0.5)
            let midX = b.from.x + dx * 0.45, midY = b.from.y + dy * 0.45
            ctx.setFillColor(colour.cgColor)
            ctx.beginPath()
            ctx.move(to: b.from)
            ctx.addQuadCurve(
                to: CGPoint(x: b.to.x + nx * spread * 0.5, y: b.to.y + ny * spread * 0.5),
                control: CGPoint(x: midX + nx * spread, y: midY + ny * spread)
            )
            ctx.addLine(to: CGPoint(x: b.to.x - nx * spread * 0.5, y: b.to.y - ny * spread * 0.5))
            ctx.addQuadCurve(to: b.from, control: CGPoint(x: midX - nx * spread, y: midY - ny * spread))
            ctx.closePath()
            ctx.fillPath()
        }
        let flash = 15 * (1.25 - k)
        ctx.setFillColor(NSColor(calibratedRed: 1, green: 0.78, blue: 0.42, alpha: 0.9 * k).cgColor)
        ctx.fillEllipse(in: CGRect(x: b.to.x - flash, y: b.to.y - flash, width: flash * 2, height: flash * 2))
        ctx.restoreGState()
    }

    private func drawBeetle(_ ctx: CGContext, _ b: Beetle) {
        let u = b.size
        ctx.saveGState()
        ctx.translateBy(x: b.x, y: b.y)

        if !b.alive {
            let a = max(0, min(1, b.dying / 0.5))
            ctx.setFillColor(NSColor(calibratedWhite: 0.15, alpha: 0.45 * a).cgColor)
            ctx.fillEllipse(in: CGRect(x: -u * 1.8, y: -u * 1.2, width: u * 3.6, height: u * 2.4))
            ctx.restoreGState()
            return
        }

        let heading = (b.vx == 0 && b.vy == 0) ? b.angle : atan2(b.vy, b.vx)
        ctx.rotate(by: heading)
        let wig = sin(b.wiggle)

        // 6 articulated insect legs with natural alternating tripod gait
        ctx.setStrokeColor(NSColor(calibratedRed: 0.20, green: 0.14, blue: 0.18, alpha: 1).cgColor)
        ctx.setLineWidth(max(1.2, u * 0.18))
        ctx.setLineCap(.round)

        for side: CGFloat in [-1, 1] {
            for pair in -1...1 {
                let k = CGFloat(pair)
                // Alternating tripod gait: left front/back & right middle move together
                let phase: CGFloat = (side > 0 ? (pair == 0 ? 1 : -1) : (pair == 0 ? -1 : 1))
                let swing = wig * phase * u * 0.35
                let rootX = k * u * 0.55
                let kneeX = k * u * 0.65 + swing * 0.6
                let kneeY = side * (u * 1.05)
                let footX = k * u * 0.75 + swing - (k < 0 ? u * 0.25 : -u * 0.15)
                let footY = side * (u * 1.65)

                ctx.beginPath()
                ctx.move(to: CGPoint(x: rootX, y: side * u * 0.4))
                ctx.addLine(to: CGPoint(x: kneeX, y: kneeY))
                ctx.addLine(to: CGPoint(x: footX, y: footY))
                ctx.strokePath()
            }
        }

        // Elytra (hard wing shell)
        let shellColor = b.boss
            ? NSColor(calibratedRed: 0.75, green: 0.15, blue: 0.18, alpha: 1)
            : NSColor(calibratedRed: 0.88, green: 0.28, blue: 0.26, alpha: 1)
        ctx.setFillColor(shellColor.cgColor)
        ctx.fillEllipse(in: CGRect(x: -u * 1.35, y: -u * 0.95, width: u * 2.3, height: u * 1.9))

        // Center wing split line
        ctx.setStrokeColor(NSColor(calibratedRed: 0.18, green: 0.12, blue: 0.15, alpha: 1).cgColor)
        ctx.setLineWidth(max(1, u * 0.14))
        ctx.beginPath()
        ctx.move(to: CGPoint(x: -u * 1.35, y: 0))
        ctx.addLine(to: CGPoint(x: u * 0.95, y: 0))
        ctx.strokePath()

        // Elytra spots
        ctx.setFillColor(NSColor(calibratedRed: 0.18, green: 0.12, blue: 0.15, alpha: 1).cgColor)
        let spots: [(CGFloat, CGFloat)] = [
            (-0.6, 0.45), (-0.6, -0.45),
            (-0.1, 0.62), (-0.1, -0.62),
            (0.4, 0.38), (0.4, -0.38)
        ]
        for (dx, dy) in spots {
            ctx.fillEllipse(in: CGRect(x: dx * u - u * 0.18, y: dy * u - u * 0.18, width: u * 0.36, height: u * 0.36))
        }

        // Pronotum / Thorax
        ctx.setFillColor(NSColor(calibratedRed: 0.18, green: 0.12, blue: 0.15, alpha: 1).cgColor)
        ctx.fillEllipse(in: CGRect(x: u * 0.65, y: -u * 0.65, width: u * 0.65, height: u * 1.3))

        // Head
        ctx.fillEllipse(in: CGRect(x: u * 0.95, y: -u * 0.45, width: u * 0.6, height: u * 0.9))

        // Eyes
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fillEllipse(in: CGRect(x: u * 1.25, y: u * 0.22, width: u * 0.22, height: u * 0.22))
        ctx.fillEllipse(in: CGRect(x: u * 1.25, y: -u * 0.44, width: u * 0.22, height: u * 0.22))

        // Twitching Antennae
        ctx.setStrokeColor(NSColor(calibratedRed: 0.18, green: 0.12, blue: 0.15, alpha: 1).cgColor)
        ctx.setLineWidth(max(1, u * 0.12))
        ctx.beginPath()
        ctx.move(to: CGPoint(x: u * 1.45, y: u * 0.2))
        ctx.addQuadCurve(to: CGPoint(x: u * 2.15, y: u * 0.75 + wig * u * 0.15),
                         control: CGPoint(x: u * 1.85, y: u * 0.35))
        ctx.move(to: CGPoint(x: u * 1.45, y: -u * 0.2))
        ctx.addQuadCurve(to: CGPoint(x: u * 2.15, y: -u * 0.75 - wig * u * 0.15),
                         control: CGPoint(x: u * 1.85, y: -u * 0.35))
        ctx.strokePath()

        ctx.restoreGState()

        // Boss health bar (drawn upright above the beetle)
        if b.boss, b.maxHP > 1 {
            let w: CGFloat = 76, h: CGFloat = 6
            let frac = max(0, min(1, CGFloat(b.hp) / CGFloat(b.maxHP)))
            let barY = b.y + u * 2.4
            ctx.setFillColor(NSColor(calibratedWhite: 0, alpha: 0.45).cgColor)
            ctx.fill(CGRect(x: b.x - w / 2, y: barY, width: w, height: h))
            ctx.setFillColor(NSColor(calibratedRed: 0.95, green: 0.3, blue: 0.28, alpha: 0.95).cgColor)
            ctx.fill(CGRect(x: b.x - w / 2, y: barY, width: w * frac, height: h))
        }

        // Test label badge (drawn upright below the beetle)
        if !b.label.isEmpty {
            let text = labels.line(b.label, font: .monospacedSystemFont(ofSize: b.boss ? 13 : 11, weight: .medium),
                                   alpha: 0.95, key: "\(b.boss ? "boss" : "bug") \(b.label)")
            let size = text.size
            let pad: CGFloat = 5
            let labelY = b.y - size.height - u * 1.8
            let box = CGRect(x: b.x - size.width / 2 - pad, y: labelY - 2,
                             width: size.width + pad * 2, height: size.height + 4)
            let path = CGPath(roundedRect: box, cornerWidth: 5, cornerHeight: 5, transform: nil)
            ctx.setFillColor(NSColor(calibratedRed: 0.09, green: 0.07, blue: 0.11, alpha: 0.85).cgColor)
            ctx.addPath(path); ctx.fillPath()
            text.draw(at: CGPoint(x: b.x - size.width / 2, y: labelY), in: ctx)
        }
    }

    private func drawRocket(_ ctx: CGContext, _ r: OverlayRocket) {
        let u: CGFloat = 14
        ctx.saveGState()
        ctx.translateBy(x: r.x, y: r.y)
        ctx.rotate(by: sin(r.wobble) * 0.12)

        // Flame: two tapered tongues, solid colour so it reads on any wallpaper.
        let flicker = 1 + 0.18 * sin(r.wobble * 9)
        ctx.setFillColor(NSColor(calibratedRed: 1, green: 0.45, blue: 0.08, alpha: 0.95).cgColor)
        ctx.move(to: CGPoint(x: -u * 0.5, y: -u * 1.15))
        ctx.addQuadCurve(to: CGPoint(x: 0, y: -u * 3.6 * flicker), control: CGPoint(x: -u * 0.55, y: -u * 2.3))
        ctx.addQuadCurve(to: CGPoint(x: u * 0.5, y: -u * 1.15), control: CGPoint(x: u * 0.55, y: -u * 2.3))
        ctx.closePath(); ctx.fillPath()
        ctx.setFillColor(NSColor(calibratedRed: 1, green: 0.86, blue: 0.35, alpha: 0.98).cgColor)
        ctx.move(to: CGPoint(x: -u * 0.26, y: -u * 1.15))
        ctx.addQuadCurve(to: CGPoint(x: 0, y: -u * 2.3 * flicker), control: CGPoint(x: -u * 0.3, y: -u * 1.7))
        ctx.addQuadCurve(to: CGPoint(x: u * 0.26, y: -u * 1.15), control: CGPoint(x: u * 0.3, y: -u * 1.7))
        ctx.closePath(); ctx.fillPath()

        // Body
        ctx.setFillColor(NSColor(calibratedWhite: 0.97, alpha: 1).cgColor)
        ctx.move(to: CGPoint(x: 0, y: u * 2.2))
        ctx.addCurve(to: CGPoint(x: u * 0.8, y: -u * 1.2), control1: CGPoint(x: u * 1.1, y: u * 0.6), control2: CGPoint(x: u * 0.8, y: -u * 0.2))
        ctx.addLine(to: CGPoint(x: -u * 0.8, y: -u * 1.2))
        ctx.addCurve(to: CGPoint(x: 0, y: u * 2.2), control1: CGPoint(x: -u * 0.8, y: -u * 0.2), control2: CGPoint(x: -u * 1.1, y: u * 0.6))
        ctx.fillPath()
        ctx.setFillColor(NSColor(calibratedRed: 0.88, green: 0.32, blue: 0.31, alpha: 1).cgColor)
        ctx.move(to: CGPoint(x: -u * 0.8, y: -u * 0.3)); ctx.addLine(to: CGPoint(x: -u * 1.6, y: -u * 1.6)); ctx.addLine(to: CGPoint(x: -u * 0.7, y: -u * 1.2)); ctx.fillPath()
        ctx.move(to: CGPoint(x: u * 0.8, y: -u * 0.3)); ctx.addLine(to: CGPoint(x: u * 1.6, y: -u * 1.6)); ctx.addLine(to: CGPoint(x: u * 0.7, y: -u * 1.2)); ctx.fillPath()
        ctx.move(to: CGPoint(x: 0, y: u * 2.2)); ctx.addCurve(to: CGPoint(x: u * 0.55, y: u * 0.9), control1: CGPoint(x: u * 0.6, y: u * 1.4), control2: CGPoint(x: u * 0.55, y: u * 1.1))
        ctx.addLine(to: CGPoint(x: -u * 0.55, y: u * 0.9))
        ctx.addCurve(to: CGPoint(x: 0, y: u * 2.2), control1: CGPoint(x: -u * 0.55, y: u * 1.1), control2: CGPoint(x: -u * 0.6, y: u * 1.4))
        ctx.fillPath()
        ctx.setFillColor(NSColor(calibratedRed: 0.37, green: 0.69, blue: 0.85, alpha: 1).cgColor)
        ctx.fillEllipse(in: CGRect(x: -u * 0.38, y: u * 0.1 - u * 0.38, width: u * 0.76, height: u * 0.76))
        ctx.restoreGState()

        if !r.label.isEmpty {
            let text = labels.line(r.label, font: .systemFont(ofSize: 12, weight: .semibold), alpha: 0.9, key: "rocket \(r.label)")
            text.draw(at: CGPoint(x: r.x - text.size.width / 2, y: r.y - u * 4.6), in: ctx)
        }
    }
}

final class Overlay {
    private var window: NSWindow?
    private var view = OverlayView()
    private var timer: Timer?
    private var nextID = 1
    private var lastScreen: NSScreen?

    /// Where the pet stands, in screen coordinates, refreshed by the host each tick.
    var petAnchor: () -> CGPoint = { .zero }
    /// Called when the pet should aim and fire at a target, with the target in screen coords.
    var onTarget: ((CGPoint, CGFloat) -> Void)?
    /// Called when a beetle dies, so the pet can react and the counters can move.
    var onKill: ((Beetle) -> Void)?

    private(set) var floorY: CGFloat = 0
    var isBusy: Bool { !view.beetles.isEmpty || view.rocket != nil }

    // MARK: window

    private func ensureWindow(on screen: NSScreen) {
        if let w = window, lastScreen === screen { w.orderFrontRegardless(); return }
        window?.orderOut(nil)
        let frame = screen.frame
        let w = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.ignoresMouseEvents = true
        w.level = .floating
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        w.isReleasedWhenClosed = false
        view.frame = NSRect(origin: .zero, size: frame.size)
        view.autoresizingMask = [.width, .height]
        w.contentView = view
        w.setFrame(frame, display: false)
        w.orderFrontRegardless()
        window = w
        lastScreen = screen
    }

    private func screenPoint(_ p: CGPoint) -> CGPoint {
        guard let f = window?.frame else { return p }
        return CGPoint(x: p.x - f.minX, y: p.y - f.minY)
    }

    private func hideIfIdle() {
        guard !isBusy, view.beams.isEmpty, view.scorches.isEmpty else { return }
        window?.orderOut(nil)
        timer?.invalidate()
        timer = nil
    }

    /// Every tick repaints a window the size of the display, so 30 a second rather than 60.
    private static let step: TimeInterval = 1.0 / 30.0

    private func startTicking() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: Self.step, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    // MARK: spawning

    func release(count: Int, labels: [String], persistent: Bool = false, on screen: NSScreen, floorScreenY: CGFloat, fromScreenX x: CGFloat) {
        ensureWindow(on: screen)
        guard let frame = window?.frame else { return }
        floorY = floorScreenY
        let minMarginX: CGFloat = 50
        let maxMarginX: CGFloat = max(minMarginX + 100, frame.width - 50)
        let minMarginY: CGFloat = 60
        let maxMarginY: CGFloat = max(minMarginY + 100, frame.height - 60)

        for i in 0..<max(0, count) {
            guard view.beetles.count < 14 else { break }
            let sx: CGFloat
            let sy: CGFloat
            if i % 2 == 0 {
                // Scatter near pet's location initially, scurrying outward in 2D
                let localX = x - frame.minX
                let localFloor = floorScreenY - frame.minY
                let offset = CGFloat.random(in: -160...160)
                sx = min(max(minMarginX, localX + offset), maxMarginX)
                sy = min(max(minMarginY, localFloor + CGFloat.random(in: -40...100)), maxMarginY)
            } else {
                // Distributed randomly across the screen
                sx = CGFloat.random(in: minMarginX...maxMarginX)
                sy = CGFloat.random(in: minMarginY...maxMarginY)
            }

            let angle = CGFloat.random(in: 0...(2 * .pi))
            let speed = CGFloat.random(in: 45...95)
            view.beetles.append(Beetle(
                id: nextID, x: sx, y: sy,
                vx: cos(angle) * speed,
                vy: sin(angle) * speed,
                angle: angle,
                dart: CGFloat.random(in: 0.8...2.5),
                wiggle: CGFloat.random(in: 0...6),
                label: i < labels.count ? labels[i] : "", boss: false, hp: 1, maxHP: 1,
                persistent: persistent, doomed: false, dead: false, dying: 0, born: Date()
            ))
            nextID += 1
        }
        startTicking()
    }

    func releaseBoss(hp: Int, label: String, on screen: NSScreen, floorScreenY: CGFloat, fromScreenX x: CGFloat) {
        ensureWindow(on: screen)
        guard let frame = window?.frame else { return }
        floorY = floorScreenY
        let minMarginX: CGFloat = 80
        let maxMarginX: CGFloat = max(minMarginX + 100, frame.width - 80)
        let minMarginY: CGFloat = 100
        let maxMarginY: CGFloat = max(minMarginY + 100, frame.height - 100)

        // Boss spawns menacingly in the upper or mid region of the screen
        let sx = CGFloat.random(in: minMarginX...maxMarginX)
        let sy = CGFloat.random(in: max(minMarginY, frame.height * 0.35)...maxMarginY)
        let angle = CGFloat.random(in: 0...(2 * .pi))
        let speed = CGFloat.random(in: 26...42)
        view.beetles.append(Beetle(
            id: nextID, x: sx, y: sy,
            vx: cos(angle) * speed,
            vy: sin(angle) * speed,
            angle: angle,
            dart: 1.6, wiggle: 0, label: label, boss: true, hp: max(1, hp), maxHP: max(1, hp),
            persistent: true, doomed: false, dead: false, dying: 0, born: Date()
        ))
        nextID += 1
        startTicking()
    }

    func launchRocket(label: String, on screen: NSScreen, fromScreen point: CGPoint) {
        ensureWindow(on: screen)
        guard let frame = window?.frame else { return }
        view.rocket = OverlayRocket(x: point.x - frame.minX, y: point.y - frame.minY, vy: 90, wobble: 0, label: label)
        startTicking()
    }

    /// Line the swarm up against the tests that are still failing: anything that has been
    /// fixed becomes fair game for the pet, and anything newly broken crawls out.
    func reconcile(failing: [String], on screen: NSScreen, floorScreenY: CGFloat, fromScreenX x: CGFloat) {
        let stillFailing = Set(failing)
        var present = Set<String>()
        for i in view.beetles.indices where view.beetles[i].persistent && view.beetles[i].alive {
            if view.beetles[i].boss { continue }
            if stillFailing.contains(view.beetles[i].label) { present.insert(view.beetles[i].label) }
            else { view.beetles[i].doomed = true }
        }
        let fresh = failing.filter { !present.contains($0) }
        if !fresh.isEmpty {
            release(count: fresh.count, labels: fresh, persistent: true,
                    on: screen, floorScreenY: floorScreenY, fromScreenX: x)
        }
        view.needsDisplay = true
    }

    /// Everything passed: the whole swarm is fair game.
    func doomAll() {
        for i in view.beetles.indices where view.beetles[i].alive { view.beetles[i].doomed = true }
        view.needsDisplay = true
    }

    /// Keep a boss's health in step with the number of failures still outstanding.
    func syncBoss(failures: Int) {
        for i in view.beetles.indices where view.beetles[i].boss && view.beetles[i].alive {
            if failures <= 0 { view.beetles[i].doomed = true; view.beetles[i].hp = 1 }
            else { view.beetles[i].hp = min(view.beetles[i].hp, max(1, failures)) }
        }
        view.needsDisplay = true
    }

    func clearBeetles() {
        for i in view.beetles.indices where view.beetles[i].alive {
            view.beetles[i].dead = true
            view.beetles[i].dying = 0.5
            view.beetles[i].hp = 0
        }
        view.needsDisplay = true
    }

    /// Fire from the pet's eyes (screen coordinates) at a beetle. True when it died.
    @discardableResult
    func fire(at id: Int, fromEyes eyes: [CGPoint], style: String = "beam") -> Bool {
        guard let index = view.beetles.firstIndex(where: { $0.id == id && $0.alive }) else { return false }
        let target = CGPoint(x: view.beetles[index].x, y: view.beetles[index].y)
        let beamLife: CGFloat = (style == "kamehameha" || style == "unibeam" || style == "rasenshuriken" || style == "siuuu" || style == "fireball" || style == "snowball" || PetShot(rawValue: style) != nil) ? 0.35 : (style == "blizzard" ? 0.42 : 0.2)
        for eye in eyes {
            view.beams.append(Beam(from: screenPoint(eye), to: target, life: beamLife, style: style))
        }
        view.beetles[index].hp -= 1
        var died = false
        if view.beetles[index].hp <= 0 {
            view.beetles[index].dead = true
            view.beetles[index].dying = 0.5
            if style != "snowball" && style != "blizzard" && (PetShot(rawValue: style)?.burns ?? true) {
                view.scorches.append(Scorch(at: target, life: 2.5, big: view.beetles[index].boss))
            }
            onKill?(view.beetles[index])
            died = true
        }
        startTicking()
        view.needsDisplay = true
        return died
    }

    /// Beetles as the pet sees them: window-local coordinates for the pet's page.
    func swarm(relativeTo petFrame: NSRect) -> [[String: Any]] {
        guard let f = window?.frame else { return [] }
        return view.beetles.filter { $0.alive }.map { b in
            let sx = b.x + f.minX, sy = b.y + f.minY
            return ["id": b.id,
                    "x": Double(sx - petFrame.minX),
                    "y": Double(petFrame.maxY - sy),
                    "boss": b.boss,
                    "huntable": b.doomed || !b.persistent] as [String: Any]
        }
    }

    // MARK: simulation

    private func tick() {
        let dt = CGFloat(Self.step)
        let w = view.bounds.width
        let h = view.bounds.height
        var changed = false

        for i in view.beetles.indices {
            if !view.beetles[i].alive {
                view.beetles[i].dying -= dt
                changed = true
                continue
            }
            view.beetles[i].wiggle += dt * 26
            view.beetles[i].dart -= dt
            if view.beetles[i].dart <= 0 {
                view.beetles[i].dart = CGFloat.random(in: 0.8...2.6)
                let speed = view.beetles[i].boss ? CGFloat.random(in: 24...42) : CGFloat.random(in: 45...105)
                let turn = Bool.random() ? CGFloat.random(in: -1.2...1.2) : CGFloat.random(in: -2.6...2.6)
                view.beetles[i].angle = (view.beetles[i].angle + turn).truncatingRemainder(dividingBy: 2 * .pi)
                view.beetles[i].vx = cos(view.beetles[i].angle) * speed
                view.beetles[i].vy = sin(view.beetles[i].angle) * speed
            }

            // 2D position movement
            view.beetles[i].x += view.beetles[i].vx * dt
            view.beetles[i].y += view.beetles[i].vy * dt

            // Screen boundary bounce & smooth steering
            let padX: CGFloat = 36
            let padY: CGFloat = 46
            if view.beetles[i].x < padX {
                view.beetles[i].x = padX
                view.beetles[i].vx = abs(view.beetles[i].vx)
                view.beetles[i].angle = atan2(view.beetles[i].vy, view.beetles[i].vx)
            } else if view.beetles[i].x > w - padX {
                view.beetles[i].x = w - padX
                view.beetles[i].vx = -abs(view.beetles[i].vx)
                view.beetles[i].angle = atan2(view.beetles[i].vy, view.beetles[i].vx)
            }
            if view.beetles[i].y < padY {
                view.beetles[i].y = padY
                view.beetles[i].vy = abs(view.beetles[i].vy)
                view.beetles[i].angle = atan2(view.beetles[i].vy, view.beetles[i].vx)
            } else if view.beetles[i].y > h - padY {
                view.beetles[i].y = h - padY
                view.beetles[i].vy = -abs(view.beetles[i].vy)
                view.beetles[i].angle = atan2(view.beetles[i].vy, view.beetles[i].vx)
            }

            // A beetle that outlives its welcome wanders off rather than staying for ever.
            if Date().timeIntervalSince(view.beetles[i].born) > 180 {
                view.beetles[i].dead = true
                view.beetles[i].dying = 0.5
            }
            changed = true
        }
        view.beetles.removeAll { $0.dead && $0.dying <= 0 }

        for i in view.beams.indices { view.beams[i].life -= dt }
        if !view.beams.isEmpty { changed = true }
        view.beams.removeAll { $0.life <= 0 }

        for i in view.scorches.indices { view.scorches[i].life -= dt }
        view.scorches.removeAll { $0.life <= 0 }

        if var r = view.rocket {
            r.vy += 340 * dt
            r.y += r.vy * dt
            r.wobble += dt * 7
            r.x += sin(r.wobble) * 14 * dt
            view.rocket = r.y > view.bounds.height + 90 ? nil : r
            changed = true
        }

        if changed { view.needsDisplay = true }
        if !isBusy && view.beams.isEmpty && view.scorches.isEmpty { hideIfIdle() }
    }
}
