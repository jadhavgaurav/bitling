// Bitling: a desktop pet for macOS.
//
// The creature itself is a web page (Resources/pet.html) rendered in a transparent,
// borderless, always-on-top window. This host owns everything the page cannot:
// moving the window when you drag the pet, throw physics against the real screen
// edges, idle strolls along the bottom of the screen, a menu bar item for care
// actions, native name prompts, and durable state in UserDefaults.

import Cocoa
import ServiceManagement
import WebKit

let stateDefaultsKey = "petState"
let windowXDefaultsKey = "petWindowX"
let dockIconDefaultsKey = "showInDock"
// Tall enough for the full robot plus a deployed parachute, wide enough for its arms. The extra
// height above the pet's feet is room for the usage HUD, which sits above the pet's head.
let petBaseSize = NSSize(width: 300, height: 470)
// A floating pet's feet stand this far above the window's bottom edge, measured on the 300 x 340
// window it was drawn for (its old floor sat at 66% of that height).
let petFloorInsetBase: CGFloat = 116
let petSizeDefaultsKey = "petSize"
/// How large the creature is, as a multiple of the stock window. Everything that measures
/// the pet reads this, so growing it moves the floor, the clamps and the flight targets too.
var petSizeScale = CGFloat(UserDefaults.standard.object(forKey: petSizeDefaultsKey) as? Double ?? 1)
var petWindowSize: NSSize {
    NSSize(width: (petBaseSize.width * petSizeScale).rounded(),
           height: (petBaseSize.height * petSizeScale).rounded())
}

func jsString(_ value: String) -> String {
    // JSON-encode a single string so it can be embedded as a JS literal.
    guard let data = try? JSONEncoder().encode([value]),
          let array = String(data: data, encoding: .utf8) else { return "\"\"" }
    return String(array.dropFirst().dropLast())
}

// MARK: - Window that turns mouse drags into window movement

final class PetWindow: NSWindow {
    /// Keeps the whole pet on screen while it is dragged, so no part is clipped at an edge.
    static func clamped(_ origin: NSPoint, in visible: NSRect, size: NSSize) -> NSPoint {
        NSPoint(
            x: min(max(origin.x, visible.minX), max(visible.minX, visible.maxX - size.width)),
            y: min(max(origin.y, visible.minY), max(visible.minY, visible.maxY - size.height))
        )
    }

    var onDragStart: (() -> Void)?
    var onDrag: ((CGFloat, CGFloat) -> Void)?
    var onDragEnd: ((CGFloat, CGFloat) -> Void)?
    var onRightClick: (() -> Void)?
    /// A desktop stage stays fixed; a drag moves its creature instead of its window.
    var onStageDrag: ((CGFloat, CGFloat) -> Void)?

    private var pressed = false
    private var dragging = false
    private var downPoint = NSPoint.zero
    private var lastPoint = NSPoint.zero
    private var lastTime: TimeInterval = 0
    private var velocity = CGPoint.zero

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            pressed = true
            dragging = false
            downPoint = NSEvent.mouseLocation
            lastPoint = downPoint
            lastTime = event.timestamp
            velocity = .zero
            super.sendEvent(event)
        case .leftMouseDragged:
            guard pressed else { super.sendEvent(event); return }
            let point = NSEvent.mouseLocation
            if !dragging {
                if hypot(point.x - downPoint.x, point.y - downPoint.y) < 6 { return }
                dragging = true
                onDragStart?()
            }
            let dt = max(0.004, event.timestamp - lastTime)
            velocity = CGPoint(x: (point.x - lastPoint.x) / dt, y: (point.y - lastPoint.y) / dt)
            var origin = frame.origin
            origin.x += point.x - lastPoint.x
            origin.y += point.y - lastPoint.y
            let visible = (screen ?? NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main)?.visibleFrame
            if let visible { origin = Self.clamped(origin, in: visible, size: frame.size) }
            if let onStageDrag {
                onStageDrag(point.x - lastPoint.x, lastPoint.y - point.y)
            } else {
                setFrameOrigin(origin)
            }
            lastPoint = point
            lastTime = event.timestamp
            onDrag?(velocity.x, velocity.y)
        case .leftMouseUp:
            let wasDragging = dragging
            let stale = event.timestamp - lastTime > 0.1
            pressed = false
            dragging = false
            super.sendEvent(event)
            if wasDragging { onDragEnd?(stale ? 0 : velocity.x, stale ? 0 : velocity.y) }
        case .rightMouseDown:
            // Never forward these to the web view: a right click there began a press that got
            // no matching release, and the pet stayed stuck to the cursor.
            onRightClick?()
        case .rightMouseUp, .rightMouseDragged, .otherMouseDown, .otherMouseUp, .otherMouseDragged:
            break
        default:
            super.sendEvent(event)
        }
    }
}

// MARK: - Snapshot of the creature's state, as reported by the page

struct PetSnapshot {
    var name = "Bitling"
    var stage = "Egg"
    var age = ""
    var full = 0
    var energy = 0
    var joy = 0
    var asleep = false
    var hatched = false
    var sound = true
    var commits = 0
    var pushes = 0
    var bugs = 0
    var bugsToday = 0
    var working = false
    var screen = ""
    var species = "robot"
    var locomotion = "ground"
    var attack = "beam"
    var shenronSettings: [String: Double] = [:]
    var goku: [String: Any] = [:]
    var thor: [String: Any] = [:]
    var mario: [String: Any] = [:]
    var olaf: [String: Any] = [:]

    init() {}

    init?(message: [String: Any]) {
        guard let name = message["name"] as? String, let stage = message["stage"] as? String else { return nil }
        self.name = name
        self.stage = stage
        age = message["age"] as? String ?? ""
        full = message["full"] as? Int ?? 0
        energy = message["energy"] as? Int ?? 0
        joy = message["joy"] as? Int ?? 0
        asleep = message["asleep"] as? Bool ?? false
        hatched = message["hatched"] as? Bool ?? false
        sound = message["sound"] as? Bool ?? true
        commits = message["commits"] as? Int ?? 0
        pushes = message["pushes"] as? Int ?? 0
        bugs = message["bugs"] as? Int ?? 0
        bugsToday = message["bugsToday"] as? Int ?? 0
        working = message["working"] as? Bool ?? false
        screen = message["screen"] as? String ?? ""
        species = message["species"] as? String ?? "robot"
        locomotion = message["locomotion"] as? String ?? "ground"
        attack = message["attack"] as? String ?? "beam"
        if let values = message["shenronSettings"] as? [String: NSNumber] {
            shenronSettings = values.mapValues(\.doubleValue)
        }
        if let values = message["goku"] as? [String: Any] {
            goku = values
        }
        if let values = message["thor"] as? [String: Any] {
            thor = values
        }
        if let values = message["mario"] as? [String: Any] {
            mario = values
        }
        if let values = message["olaf"] as? [String: Any] {
            olaf = values
        }
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate, WKScriptMessageHandler, WKNavigationDelegate, NSMenuDelegate {
    private var window: PetWindow!
    private var webView: WKWebView!
    private var statusItem: NSStatusItem!
    private let menu = NSMenu()
    private var pageReady = false
    private var snapshot = PetSnapshot()
    private let git = GitWatcher()
    private let ci = CIWatcher()
    private let claude = ClaudeWatcher()
    private let quota = QuotaWatcher()
    private let system = SystemMonitor()
    private var latestSystem: SystemMonitor.Sample?
    private var usageStatusItem: NSStatusItem?
    private let usageMenu = NSMenu()
    private let usageClaudeItem = NSMenuItem(title: "Claude: checking limits…", action: nil, keyEquivalent: "")
    private let usageCodexItem = NSMenuItem(title: "Codex: checking limits…", action: nil, keyEquivalent: "")
    private let usageCPUItem = NSMenuItem(title: "CPU: measuring…", action: nil, keyEquivalent: "")
    private let usageRAMItem = NSMenuItem(title: "Memory: measuring…", action: nil, keyEquivalent: "")
    private let usageDiskItem = NSMenuItem(title: "Disk: measuring…", action: nil, keyEquivalent: "")
    private let usageTempItem = NSMenuItem(title: "Temperature: measuring…", action: nil, keyEquivalent: "")
    private let usageGPUItem = NSMenuItem(title: "GPU: measuring…", action: nil, keyEquivalent: "")
    private let usageNetItem = NSMenuItem(title: "Network: measuring…", action: nil, keyEquivalent: "")
    private var statusBarStats = StatusBarStat.saved()
    private let claudeSignInItem = NSMenuItem(title: "Sign in to Claude Code…", action: nil, keyEquivalent: "")
    private let petHudItem = NSMenuItem(title: "Show usage above the pet", action: nil, keyEquivalent: "")
    private var petUsageHud = UserDefaults.standard.object(forKey: "petUsageHud") as? Bool ?? false
    private let overlay = Overlay()
    private let panel = ControlPanel()
    private let alarms = AlarmCenter()
    private let alarmFlash = AlarmFlash()
    private var water = WaterSettings.load()
    private var waterTimer: Timer?
    private let drankWaterItem = NSMenuItem(title: "I drank water", action: nil, keyEquivalent: "")
    private var dockIconEnabled = UserDefaults.standard.object(forKey: dockIconDefaultsKey) as? Bool ?? true
    private let activity = ActivityLog()
    private var swarmEnabled = UserDefaults.standard.object(forKey: "swarmOnDesktop") as? Bool ?? true
    private var showClaudeQuota = UserDefaults.standard.object(forKey: "showClaudeQuota") as? Bool ?? true
    private var showCodexQuota = UserDefaults.standard.object(forKey: "showCodexQuota") as? Bool ?? true
    private var claudeLiveUsage = UserDefaults.standard.object(forKey: "claudeLiveUsage") as? Bool ?? true
    private var codexLiveUsage = UserDefaults.standard.object(forKey: "codexLiveUsage") as? Bool ?? true
    private var lastSwarmCount = -1
    private var recentEvents: [String: Date] = [:]

    // Motion
    private var timer: Timer?
    private var tickCount = 0
    private var dragging = false
    private var airborne = false
    private var velocityX: CGFloat = 0
    private var velocityY: CGFloat = 0
    private var walkRemaining: CGFloat = 0
    private var walkDirection: CGFloat = 0
    private enum Flight { case none, flying, hovering, landing }
    private var flight: Flight = .none
    private var flyTarget = NSPoint.zero
    private var hoverBase = NSPoint.zero
    private var hoverT: CGFloat = 0
    private var wasFlying = false
    private var chuteOpen = false
    private var chuteSway: CGFloat = 0
    private var lastMouse = NSPoint(x: -1, y: -1)
    /// A floating species has no use for gravity: it hangs where you leave it.
    private var floating = false
    private var desktopStage = false
    private var ordinaryPetFrame: NSRect?
    /// The roster the page publishes on boot, shown by the control room's picker.
    private var speciesCatalogue: [[String: Any]] = []
    /// The page probes its own canvas and says whether the cursor is over the drawn creature.
    /// Everywhere else the window has to let the click through to whatever is behind it.
    private var lastHoverReport = Date.distantPast
    private var dragEventCount = 0

    // Menu items whose titles or states change
    private let controlItem = NSMenuItem(title: "Control room…", action: #selector(openPanel), keyEquivalent: "k")
    private let headerItem = NSMenuItem(title: "Bitling", action: nil, keyEquivalent: "")
    private let stageItem = NSMenuItem(title: "Egg", action: nil, keyEquivalent: "")
    private let tummyItem = NSMenuItem(title: "Tummy", action: nil, keyEquivalent: "")
    private let energyItem = NSMenuItem(title: "Energy", action: nil, keyEquivalent: "")
    private let joyItem = NSMenuItem(title: "Joy", action: nil, keyEquivalent: "")
    private let patItem = NSMenuItem(title: "Pat", action: #selector(patAction), keyEquivalent: "")
    private let feedItem = NSMenuItem(title: "Feed", action: #selector(feedAction), keyEquivalent: "f")
    private let playItem = NSMenuItem(title: "Debug bugs", action: #selector(playAction), keyEquivalent: "d")
    private let sleepItem = NSMenuItem(title: "Sleep", action: #selector(sleepAction), keyEquivalent: "s")
    private let showItem = NSMenuItem(title: "Hide pet", action: #selector(toggleShown), keyEquivalent: "h")
    private let bringItem = NSMenuItem(title: "Bring pet to this screen", action: #selector(bringHere), keyEquivalent: "")
    private let renameItem = NSMenuItem(title: "Rename…", action: #selector(renameAction), keyEquivalent: "")
    private let soundItem = NSMenuItem(title: "Sound", action: #selector(soundAction), keyEquivalent: "")
    private let resetItem = NSMenuItem(title: "Start over…", action: #selector(resetAction), keyEquivalent: "")
    private let loginItem = NSMenuItem(title: "Open at login", action: #selector(toggleLogin), keyEquivalent: "")
    private let gitMenu = NSMenu(title: "Git")
    private let gitItem = NSMenuItem(title: "Dev activity", action: nil, keyEquivalent: "")
    private let gitWatchingItem = NSMenuItem(title: "Watching…", action: nil, keyEquivalent: "")
    private let gitTodayItem = NSMenuItem(title: "Today: 0 commits · 0 pushes", action: nil, keyEquivalent: "")
    private let gitLastItem = NSMenuItem(title: "Last: nothing yet", action: nil, keyEquivalent: "")
    private let gitTotalsItem = NSMenuItem(title: "Lifetime: 0 commits caught · 0 pushes · 0 bugs", action: nil, keyEquivalent: "")
    private let stopWatchingMenu = NSMenu(title: "Stop watching")
    private let ciStatusItem = NSMenuItem(title: "CI: checking…", action: nil, keyEquivalent: "")
    private let ciLastItem = NSMenuItem(title: "Last CI: nothing yet", action: nil, keyEquivalent: "")
    private let claudeStatusItem = NSMenuItem(title: "Claude Code: watching transcripts", action: nil, keyEquivalent: "")
    private let claudeTodayItem = NSMenuItem(title: "Today: 0 prompts · 0 tool calls", action: nil, keyEquivalent: "")
    private let claudeLastItem = NSMenuItem(title: "Last: nothing yet", action: nil, keyEquivalent: "")
    private let quotaSeparatorItem = NSMenuItem.separator()
    private let quotaClaudeItem = NSMenuItem(title: "Claude: checking limits…", action: nil, keyEquivalent: "")
    private let quotaCodexItem = NSMenuItem(title: "Codex: checking limits…", action: nil, keyEquivalent: "")
    private let hooksItem = NSMenuItem(title: "Connect Claude Code hooks…", action: #selector(toggleClaudeHooks), keyEquivalent: "")
    private let swarmItem = NSMenuItem(title: "Let bugs loose on the screen", action: #selector(toggleSwarm), keyEquivalent: "")
    private let gitHooksItem = NSMenuItem(title: "Connect global git hooks…", action: #selector(toggleGitHooks), keyEquivalent: "")

    func applicationDidFinishLaunching(_ notification: Notification) {
        // One copy at a time: a second launch hands over to the first and quits. Only the
        // newer process quits, so two launches that start together cannot each see the
        // other and both exit, which would leave no pet running at all.
        let bundleId = Bundle.main.bundleIdentifier ?? "app.bitling.pet"
        let me = NSRunningApplication.current
        func isOlder(_ a: NSRunningApplication, than b: NSRunningApplication) -> Bool {
            let (da, db) = (a.launchDate ?? .distantFuture, b.launchDate ?? .distantFuture)
            return da != db ? da < db : a.processIdentifier < b.processIdentifier
        }
        if let first = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId)
            .first(where: { $0.processIdentifier != me.processIdentifier && isOlder($0, than: me) }) {
            first.activate(options: [.activateIgnoringOtherApps])
            NSApp.terminate(nil)
            return
        }
        NSApp.setActivationPolicy(dockIconEnabled ? .regular : .accessory)
        buildMainMenu()
        buildWebView()
        buildWindow()
        buildStatusItem()
        loadPage()
        git.onEvent = { [weak self] event in self?.deliverGitEvent(event) }
        git.onStatus = { [weak self] status in self?.deliverGitStatus(status) }
        git.start()
        ci.repositories = { [weak self] in self?.git.repositories() ?? [] }
        ci.onEvent = { [weak self] event in self?.deliverGitEvent(event) }
        ci.start()
        claude.onEvent = { [weak self] event in self?.deliverGitEvent(event) }
        claude.start()
        quota.onUpdate = { [weak self] _ in self?.renderQuota() }
        quota.claudeLiveEnabled = claudeLiveUsage
        quota.codexLiveEnabled = codexLiveUsage
        quota.start()
        system.onSample = { [weak self] sample in self?.renderSystem(sample) }
        system.start()
        overlay.onKill = { [weak self] beetle in
            guard let self else { return }
            self.js("petNative.killed(\(beetle.boss ? "true" : "false"))")
        }
        panel.stateProvider = { [weak self] in self?.panelPayload() ?? [:] }
        panel.onAction = { [weak self] action in self?.handlePanelAction(action) }
        panel.onAlarms = { [weak self] json in
            self?.alarms.replace(fromJSON: json)
            self?.panel.refresh()
        }
        panel.onAlarmTest = { [weak self] json in
            if let data = json.data(using: .utf8), let alarm = try? JSONDecoder().decode(Alarm.self, from: data) {
                self?.fireAlarm(alarm)
            }
        }
        alarms.onFire = { [weak self] alarm in
            self?.fireAlarm(alarm)
            self?.panel.refresh()
        }
        alarms.start()
        startWater()
        timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer!, forMode: .common)
        NotificationCenter.default.addObserver(
            self, selector: #selector(screensChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil
        )
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        panel.show()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        saveWindowX()
    }

    // bitling://<kind>?key=value… from the `bitling` command line tool or any script.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            guard url.scheme?.lowercased() == "bitling", let kind = url.host?.lowercased() else { continue }
            if kind == "panel" { panel.show(); continue }
            var query: [String: String] = [:]
            URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.forEach { query[$0.name] = $0.value ?? "" }
            if kind == "pet" {
                if let id = query["id"], !id.isEmpty { js("petNative.setSpecies(\(jsString(id)))") }
                continue
            }
            if kind == "size" {
                if let v = Double(query["v"] ?? "") { applyPetSize(CGFloat(v)) }
                continue
            }
            let event = GitEvent(
                kind: kind, repo: query["repo"] ?? "", branch: query["branch"] ?? "",
                message: query["message"] ?? query["text"] ?? "", hash: query["hash"] ?? "",
                count: Int(query["count"] ?? "") ?? 0, target: query["target"] ?? "", name: query["name"] ?? "",
                tests: (query["tests"] ?? "").split(separator: ",").map(String.init)
            )
            deliverGitEvent(event)
        }
    }

    // MARK: Setup

    private func buildWebView() {
        let config = WKWebViewConfiguration()
        config.mediaTypesRequiringUserActionForPlayback = []
        let controller = WKUserContentController()
        controller.add(self, name: "pet")
        if let saved = UserDefaults.standard.string(forKey: stateDefaultsKey) {
            let script = WKUserScript(
                source: "window.__petSavedState = \(jsString(saved));",
                injectionTime: .atDocumentStart, forMainFrameOnly: true
            )
            controller.addUserScript(script)
        }
        config.userContentController = controller
        webView = WKWebView(frame: NSRect(origin: .zero, size: petWindowSize), configuration: config)
        webView.navigationDelegate = self
        webView.setValue(false, forKey: "drawsBackground")
        if #available(macOS 12.0, *) { webView.underPageBackgroundColor = .clear }
        webView.autoresizingMask = [.width, .height]
    }

    private func buildWindow() {
        window = PetWindow(
            contentRect: NSRect(origin: .zero, size: petWindowSize),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = false
        window.contentView = webView
        window.onDragStart = { [weak self] in self?.dragStarted() }
        window.onDrag = { [weak self] vx, vy in self?.dragMoved(vx, vy) }
        window.onDragEnd = { [weak self] vx, vy in self?.dragEnded(vx, vy) }
        window.onRightClick = { [weak self] in self?.showPetMenu() }

        let screen = NSScreen.main ?? NSScreen.screens[0]
        let visible = screen.visibleFrame
        let savedX = UserDefaults.standard.object(forKey: windowXDefaultsKey) as? Double
        let x = savedX.map { CGFloat($0) } ?? (visible.maxX - petWindowSize.width - 48)
        window.setFrameOrigin(NSPoint(x: clampX(x, in: visible), y: visible.minY))
        window.orderFrontRegardless()
    }

    /// The menu bar strip a Dock app is expected to have. Harmless while running as an accessory.
    private func buildMainMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About Bitling", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        let room = NSMenuItem(title: "Control Room", action: #selector(openPanel), keyEquivalent: ",")
        room.target = self
        appMenu.addItem(room)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Bitling", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let others = NSMenuItem(title: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        others.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(others)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Bitling", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redo)
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        main.addItem(editItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = windowMenu
        main.addItem(windowItem)

        NSApp.mainMenu = main
        NSApp.windowsMenu = windowMenu
    }

    private func setDockIcon(_ enabled: Bool) {
        dockIconEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: dockIconDefaultsKey)
        NSApp.setActivationPolicy(enabled ? .regular : .accessory)
        if enabled { NSApp.activate(ignoringOtherApps: true) }
    }

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            let image = NSImage(systemSymbolName: "face.smiling", accessibilityDescription: "Bitling")
            image?.isTemplate = true
            button.image = image
            button.toolTip = "Bitling"
        }
        menu.delegate = self
        menu.autoenablesItems = false
        for item in [headerItem, stageItem, tummyItem, energyItem, joyItem] { item.isEnabled = false }
        headerItem.attributedTitle = NSAttributedString(string: "Bitling", attributes: [.font: NSFont.boldSystemFont(ofSize: 13)])
        menu.addItem(headerItem)
        menu.addItem(stageItem)
        menu.addItem(tummyItem)
        menu.addItem(energyItem)
        menu.addItem(joyItem)
        menu.addItem(.separator())
        controlItem.target = self
        menu.addItem(controlItem)
        menu.addItem(.separator())
        for item in [patItem, feedItem, playItem, sleepItem] { item.target = self; menu.addItem(item) }
        menu.addItem(.separator())
        for item in [showItem, bringItem, renameItem, soundItem, resetItem] { item.target = self; menu.addItem(item) }
        menu.addItem(.separator())
        gitMenu.autoenablesItems = false
        for item in [gitWatchingItem, gitTodayItem, gitLastItem, gitTotalsItem] { item.isEnabled = false; gitMenu.addItem(item) }
        gitMenu.addItem(.separator())
        for item in [ciStatusItem, ciLastItem] { item.isEnabled = false; gitMenu.addItem(item) }
        gitMenu.addItem(.separator())
        for item in [claudeStatusItem, claudeTodayItem, claudeLastItem] { item.isEnabled = false; gitMenu.addItem(item) }
        gitMenu.addItem(quotaSeparatorItem)
        quotaClaudeItem.image = menuLogo("claude")
        quotaCodexItem.image = menuLogo("codex")
        for item in [quotaClaudeItem, quotaCodexItem] { item.isEnabled = false; gitMenu.addItem(item) }
        updateQuotaMenu()
        hooksItem.target = self
        gitMenu.addItem(hooksItem)
        swarmItem.target = self
        gitMenu.addItem(swarmItem)
        gitMenu.addItem(.separator())
        gitHooksItem.target = self
        gitMenu.addItem(gitHooksItem)
        let rescan = NSMenuItem(title: "Rescan for repositories now", action: #selector(rescanRepos), keyEquivalent: "")
        rescan.target = self
        gitMenu.addItem(rescan)
        let watchFolder = NSMenuItem(title: "Also watch a folder outside home…", action: #selector(watchFolder), keyEquivalent: "")
        watchFolder.target = self
        gitMenu.addItem(watchFolder)
        let stopItem = NSMenuItem(title: "Stop watching extra folder", action: nil, keyEquivalent: "")
        stopItem.submenu = stopWatchingMenu
        gitMenu.addItem(stopItem)
        gitMenu.addItem(.separator())
        let pretend = NSMenuItem(title: "Pretend I committed", action: #selector(pretendCommit), keyEquivalent: "")
        pretend.target = self
        gitMenu.addItem(pretend)
        let pretendPush = NSMenuItem(title: "Pretend I pushed", action: #selector(pretendPush), keyEquivalent: "")
        pretendPush.target = self
        gitMenu.addItem(pretendPush)
        let pretendFail = NSMenuItem(title: "Pretend tests failed", action: #selector(pretendTestsFailed), keyEquivalent: "")
        pretendFail.target = self
        gitMenu.addItem(pretendFail)
        let pretendDeploy = NSMenuItem(title: "Pretend a deploy ran", action: #selector(pretendDeploy), keyEquivalent: "")
        pretendDeploy.target = self
        gitMenu.addItem(pretendDeploy)
        gitItem.submenu = gitMenu
        menu.addItem(gitItem)
        menu.addItem(.separator())
        loginItem.target = self
        menu.addItem(loginItem)
        let quit = NSMenuItem(title: "Quit Bitling", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
        statusItem.menu = menu
        buildUsageStatusItem()
    }

    private func loadPage() {
        guard let url = Bundle.main.url(forResource: "pet", withExtension: "html") else {
            fatalError("pet.html missing from the app bundle")
        }
        webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    }

    // MARK: Bridge

    private func js(_ code: String) {
        guard pageReady else { return }
        webView.evaluateJavaScript(code) { _, _ in }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        pageReady = true
        pushWater()
        renderQuota()
        renderFloor()
        renderHudSwitch()
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        switch type {
        case "save":
            if let json = body["json"] as? String { UserDefaults.standard.set(json, forKey: stateDefaultsKey) }
        case "state":
            if let snap = PetSnapshot(message: body) {
                let prevSpecies = snapshot.species
                snapshot = snap
                applyDesktopStage((snap.species == "dragon" || snap.species == "spiderman" || snap.species == "olaf") && snap.hatched)
                applyLocomotion(snap.locomotion == "float")
                if snap.species != prevSpecies { panel.refresh() }
            }
        case "walk":
            let direction = (body["dir"] as? Double ?? 1) < 0 ? CGFloat(-1) : CGFloat(1)
            let dist = max(40, min(420, CGFloat(body["dist"] as? Double ?? 96)))
            startWalk(direction: direction, distance: dist)
        case "rest":
            guard !desktopStage, !dragging, !airborne else { return }
            walkRemaining = 0
            if walkDirection != 0 { walkDirection = 0; js("petNative.walking(0)") }
            if flight == .flying || flight == .hovering {
                flight = .hovering
                hoverBase = window.frame.origin
                flyTarget = hoverBase
                js("petNative.flight('hover')")
            }
        case "roam":
            guard !desktopStage, floating, !dragging, !airborne, flight == .hovering else { return }
            let visible = screenForWindow().visibleFrame
            let direction: CGFloat = (body["dir"] as? Double ?? 1) < 0 ? -1 : 1
            let proposed = window.frame.minX + direction * 96
            let target = clampX(proposed, in: visible)
            let x = abs(target - window.frame.minX) < 24
                ? clampX(window.frame.minX - direction * 96, in: visible) : target
            flyTarget = NSPoint(x: x, y: window.frame.minY)
            flight = .flying
            js("petNative.flight('takeoff')")
        case "fly":
            guard !desktopStage else { return }
            guard !dragging, !airborne, (flight == .none || flight == .hovering) else { return }
            let fx = CGFloat(body["x"] as? Double ?? 0.5), fy = CGFloat(body["y"] as? Double ?? 0.5)
            let visible = screenForWindow().visibleFrame
            flyTarget = NSPoint(
                x: visible.minX + min(max(fx, 0), 1) * max(0, visible.width - petWindowSize.width),
                y: visible.minY + (1 - min(max(fy, 0), 1)) * max(0, visible.height - petWindowSize.height)
            )
            walkRemaining = 0
            if walkDirection != 0 { walkDirection = 0; js("petNative.walking(0)") }
            flight = .flying
            js("petNative.flight('takeoff')")
        case "land":
            guard !desktopStage else { return }
            guard flight != .none else { return }
            flight = .landing
            js("petNative.flight('landing')")
        case "bugs":
            guard swarmEnabled else { return }
            overlay.release(count: body["n"] as? Int ?? 1,
                            labels: body["labels"] as? [String] ?? [],
                            persistent: body["persistent"] as? Bool ?? false,
                            on: screenForWindow(), floorScreenY: petFloorY(), fromScreenX: window.frame.midX)
        case "tests":
            guard swarmEnabled else { return }
            overlay.reconcile(failing: body["failing"] as? [String] ?? [],
                              on: screenForWindow(), floorScreenY: petFloorY(), fromScreenX: window.frame.midX)
            overlay.syncBoss(failures: body["count"] as? Int ?? 0)
        case "doomAll":
            overlay.doomAll()
        case "boss":
            guard swarmEnabled else { return }
            overlay.releaseBoss(hp: body["hp"] as? Int ?? 3,
                                label: body["label"] as? String ?? "",
                                on: screenForWindow(), floorScreenY: petFloorY(), fromScreenX: window.frame.midX)
        case "clearBugs":
            overlay.clearBeetles()
        case "zap":
            let id = body["id"] as? Int ?? -1
            let eyes = (body["eyes"] as? [[String: Any]] ?? []).map { eye in
                CGPoint(x: window.frame.minX + CGFloat(eye["x"] as? Double ?? 0),
                        y: window.frame.maxY - CGFloat(eye["y"] as? Double ?? 0))
            }
            let attackStyle = (body["style"] as? String) ?? snapshot.attack
            overlay.fire(at: id, fromEyes: eyes, style: attackStyle)
        case "rocketScreen":
            guard swarmEnabled else { return }
            overlay.launchRocket(label: body["label"] as? String ?? "",
                                 on: screenForWindow(),
                                 fromScreen: CGPoint(x: window.frame.midX,
                                                     y: window.frame.maxY - CGFloat(body["y"] as? Double ?? 90)))
        case "askName":
            let first = body["first"] as? Bool ?? false
            let suggestion = body["suggestion"] as? String ?? "Pip"
            DispatchQueue.main.async { self.askName(first: first, suggestion: suggestion) }
        case "hover":
            lastHoverReport = Date()
            setClickThrough(!(body["on"] as? Bool ?? true))
        case "species":
            if let list = body["list"] as? [[String: Any]] {
                speciesCatalogue = list
                panel.refresh()
            }
        case "ready":
            pageReady = true
            if desktopStage { js("petNative.stageSize(\(Double(petSizeScale)))") }
            js("petNative.swarmMode(\(swarmEnabled ? "true" : "false"))")
        default:
            break
        }
    }

    // MARK: Menu

    private func meter(_ label: String, _ value: Int) -> String {
        let filled = max(0, min(10, Int((Double(value) / 10.0).rounded())))
        let bar = String(repeating: "●", count: filled) + String(repeating: "○", count: 10 - filled)
        return "\(label)  \(bar)  \(value)%"
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        headerItem.attributedTitle = NSAttributedString(
            string: snapshot.hatched ? snapshot.name : "A mysterious box",
            attributes: [.font: NSFont.boldSystemFont(ofSize: 13)]
        )
        stageItem.title = snapshot.hatched ? "\(snapshot.stage) · \(snapshot.age)" : "Tap it three times to unbox"
        tummyItem.isHidden = !snapshot.hatched
        energyItem.isHidden = !snapshot.hatched
        joyItem.isHidden = !snapshot.hatched
        tummyItem.title = meter("Tummy ", snapshot.full)
        energyItem.title = meter("Energy", snapshot.energy)
        joyItem.title = meter("Joy   ", snapshot.joy)
        patItem.title = snapshot.hatched ? (snapshot.asleep ? "Wake with a pat" : "Pat") : "Tap the box"
        feedItem.isEnabled = snapshot.hatched && !snapshot.asleep
        playItem.isEnabled = snapshot.hatched && !snapshot.asleep
        sleepItem.isEnabled = snapshot.hatched
        sleepItem.title = snapshot.asleep ? "Wake" : "Sleep"
        showItem.title = window.isVisible ? "Hide pet" : "Show pet"
        let extras = git.extraRoots.count
        let scope = extras == 0 ? "this Mac" : "this Mac + \(extras) extra folder\(extras == 1 ? "" : "s")"
        gitWatchingItem.title = "Watching \(git.repositoryCount) repositories across \(scope)"
        gitHooksItem.title = GitHooks.installed() ? "Disconnect global git hooks" : "Connect global git hooks…"
        gitTodayItem.title = "Today: \(git.commitsToday) commit\(git.commitsToday == 1 ? "" : "s") · \(git.pushesToday) push\(git.pushesToday == 1 ? "" : "es")"
        gitLastItem.title = "Last: \(git.lastEventSummary)"
        gitTotalsItem.title = "Lifetime: \(snapshot.commits) commits caught · \(snapshot.pushes) pushes · \(snapshot.bugs) bugs squashed"
        ciStatusItem.title = "CI: \(ci.ghStatus) · pytest caches"
        ciLastItem.title = "Last CI: \(ci.lastSummary)"
        let hooked = ClaudeHooks.installed()
        let active = claude.activeSessionCount
        claudeStatusItem.title = "Claude Code: \(active) active session\(active == 1 ? "" : "s") · \(hooked ? "hooks connected" : "transcripts only")"
        claudeTodayItem.title = "Today: \(claude.promptsToday) prompt\(claude.promptsToday == 1 ? "" : "s") · \(claude.toolsToday) tool calls · \(claude.sessionsToday) new session\(claude.sessionsToday == 1 ? "" : "s")"
        claudeLastItem.title = "Last: \(claude.lastSummary)"
        updateQuotaMenu()
        hooksItem.title = hooked ? "Disconnect Claude Code hooks" : "Connect Claude Code hooks…"
        swarmItem.state = swarmEnabled ? .on : .off
        stopWatchingMenu.removeAllItems()
        stopWatchingMenu.autoenablesItems = false
        if git.extraRoots.isEmpty {
            let none = NSMenuItem(title: "No extra folders", action: nil, keyEquivalent: "")
            none.isEnabled = false
            stopWatchingMenu.addItem(none)
        }
        for root in git.extraRoots {
            let item = NSMenuItem(title: root.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"), action: #selector(stopWatching(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = root
            stopWatchingMenu.addItem(item)
        }
        renameItem.isEnabled = snapshot.hatched
        soundItem.state = snapshot.sound ? .on : .off
        if #available(macOS 13.0, *) {
            loginItem.isHidden = false
            loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        } else {
            loginItem.isHidden = true
        }
    }

    // MARK: Control room

    @objc private func openPanel() { panel.show() }

    private func openAtLoginEnabled() -> Bool {
        guard #available(macOS 13.0, *) else { return false }
        return SMAppService.mainApp.status == .enabled
    }

    private func panelPayload() -> [String: Any] {
        let ghConnected = ci.ghStatus.hasPrefix("GitHub Actions")
        let githubLinked = GitHubAuth.storedToken() != nil
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        return [
            "pet": [
                "name": snapshot.name, "stage": snapshot.stage, "age": snapshot.age,
                "full": snapshot.full, "energy": snapshot.energy, "joy": snapshot.joy,
                "asleep": snapshot.asleep, "hatched": snapshot.hatched,
                "working": snapshot.working, "screen": snapshot.screen,
                "sound": snapshot.sound, "species": snapshot.species,
                "shenron": snapshot.shenronSettings,
                "goku": snapshot.goku,
                "thor": snapshot.thor,
                "mario": snapshot.mario,
                "olaf": snapshot.olaf,
            ],
            "today": [
                "commits": git.commitsToday, "pushes": git.pushesToday,
                "prompts": claude.promptsToday, "tools": claude.toolsToday,
                "zapped": snapshot.bugsToday,
            ],
            "lifetime": ["commits": snapshot.commits, "pushes": snapshot.pushes, "bugs": snapshot.bugs],
            "watch": [
                "repos": git.repositoryCount,
                "roots": git.extraRoots.count,
                "claudeActive": claude.activeSessionCount,
                "login": openAtLoginEnabled(),
                "ci": ghConnected ? "GitHub Actions" : "CI needs gh",
                "ciOn": ghConnected,
                "ciDetail": "\(ci.ghStatus). Last: \(ci.lastSummary)",
                "githubLinked": githubLinked,
                "claudeHooks": ClaudeHooks.installed(),
                "gitHooks": GitHooks.installed(),
                "swarm": swarmEnabled,
                "showClaudeQuota": showClaudeQuota,
                "showCodexQuota": showCodexQuota,
                "statusBar": Dictionary(uniqueKeysWithValues: StatusBarStat.allCases.map { ($0.rawValue, statusBarStats.contains($0)) }),
                "claudeLiveUsage": claudeLiveUsage,
                "codexLiveUsage": codexLiveUsage,
                "petVisible": window.isVisible,
                "size": Double(petSizeScale),
                "dock": dockIconEnabled,
                "water": water.panelDictionary,
                "version": version,
            ],
            "species": speciesCatalogue,
            "alarms": alarms.dictionaries,
            "events": activity.entries.map(\.asDictionary),
        ]
    }

    private func fireAlarm(_ alarm: Alarm) {
        var parts = DateComponents()
        parts.hour = alarm.hour
        parts.minute = alarm.minute
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        let time = Calendar.current.date(from: parts).map(formatter.string(from:)) ?? ""
        alarmFlash.show(title: alarm.label, time: time, style: alarm.style, icon: alarm.icon) { [weak self] in
            self?.alarms.snooze(alarm, minutes: AlarmFlash.snoozeMinutes)
        }
        js("petNative.speak(\(jsString(alarm.label)))")
    }

    // MARK: Water reminder

    /// The pet page does the thirsting. Every few seconds it is told whether the reminder is on
    /// and whether the person is at the computer, which is all it needs to keep time.
    private func startWater() {
        let timer = Timer(timeInterval: 15, repeats: true) { [weak self] _ in self?.pushWater() }
        RunLoop.main.add(timer, forMode: .common)
        waterTimer = timer
        pushWater()
    }

    private func pushWater() {
        let presence = WaterPresence.state(idle: WaterPresence.idleSeconds(), locked: WaterPresence.screenIsLocked())
        let message: [String: Any] = [
            "on": water.isOn,
            "minutes": water.minutes,
            "active": presence.active && water.isWorkTime(Date()),
            "away": presence.away,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: message),
              let json = String(data: data, encoding: .utf8) else { return }
        js("petNative.water(\(json))")
    }

    private func drankWater() {
        js("petNative.drank()")
    }

    @objc private func drankWaterFromMenu() { drankWater() }

    private func handlePanelAction(_ action: String) {
        switch action {
        case "pat": patAction()
        case "feed": feedAction()
        case "play": playAction()
        case "sleep": sleepAction()
        case "rescan": rescanRepos()
        case "gitHooks": toggleGitHooks()
        case "githubConnect": toggleGitHubConnection()
        case "claudeHooks": toggleClaudeHooks()
        case "swarm": toggleSwarm()
        case "toggleClaudeQuota":
            showClaudeQuota.toggle()
            UserDefaults.standard.set(showClaudeQuota, forKey: "showClaudeQuota")
            renderQuota()
        case "toggleClaudeLive":
            claudeLiveUsage.toggle()
            UserDefaults.standard.set(claudeLiveUsage, forKey: "claudeLiveUsage")
            quota.claudeLiveEnabled = claudeLiveUsage
            panel.refresh()
        case "toggleCodexLive":
            codexLiveUsage.toggle()
            UserDefaults.standard.set(codexLiveUsage, forKey: "codexLiveUsage")
            quota.codexLiveEnabled = codexLiveUsage
            panel.refresh()
        case "toggleCodexQuota":
            showCodexQuota.toggle()
            UserDefaults.standard.set(showCodexQuota, forKey: "showCodexQuota")
            renderQuota()
        case "hide": toggleShown()
        case "water:drank": drankWater()
        case _ where action.hasPrefix("water:"):
            guard water.apply(String(action.dropFirst(6))) else { return }
            water.save()
            pushWater()
            panel.refresh()
        case _ where action.hasPrefix("statbar:"):
            guard let stat = StatusBarStat(rawValue: String(action.dropFirst(8))) else { return }
            let shown = !statusBarStats.contains(stat)
            if shown { statusBarStats.insert(stat) } else { statusBarStats.remove(stat) }
            stat.save(shown)
            renderUsageStatus()
        case _ where action.hasPrefix("size:"):
            applyPetSize(CGFloat(Double(action.dropFirst(5)) ?? 1))
        case _ where action.hasPrefix("shenron:"):
            let parts = action.split(separator: ":", omittingEmptySubsequences: false)
            let allowed = Set(["size", "length", "speed", "motion", "depth", "opacity"])
            guard parts.count == 3, allowed.contains(String(parts[1])), let value = Double(parts[2]), value.isFinite else { return }
            js("petNative.shenronSetting(\(jsString(String(parts[1]))), \(value))")
        case _ where action.hasPrefix("goku:"):
            let parts = action.split(separator: ":", omittingEmptySubsequences: false)
            if parts.count == 2 {
                let sub = String(parts[1])
                if sub == "forceTransform" {
                    js("petNative.gokuForceTransform()")
                } else if sub == "testUI" {
                    js("petNative.gokuTestUI()")
                } else if sub == "resetCombat" {
                    js("petNative.gokuResetCombat()")
                }
            } else if parts.count >= 3 {
                let sub = String(parts[1])
                let val = String(parts[2])
                if sub == "simulate" {
                    if val == "off" || val == "clear" || val == "reset" {
                        js("petNative.gokuSimulate(null)")
                    } else if let n = Int(val) {
                        js("petNative.gokuSimulate(\(n))")
                    }
                } else if sub == "spawn" {
                    // Dev-only control room button: spawn one specific enemy from Goku's
                    // pack (fighter/flying/fast/elite/boss) instead of the weighted
                    // random pick, mirroring "simulate" above.
                    js("petNative.gokuSpawnEnemy(\(jsString(val)))")
                } else if sub == "forceAttack" {
                    js("petNative.gokuForceAttack(\(jsString(val)))")
                } else if sub == "forceForm" {
                    if let n = Int(val) {
                        js("petNative.gokuForceForm(\(n))")
                    }
                } else if sub == "forceTransform" {
                    js("petNative.gokuForceTransform()")
                } else if sub == "testUI" {
                    js("petNative.gokuTestUI()")
                } else if sub == "resetCombat" {
                    js("petNative.gokuResetCombat()")
                } else if let d = Double(val), d.isFinite {
                    js("petNative.gokuSetting(\(jsString(sub)), \(d))")
                }
            }
        case _ where action.hasPrefix("thor:"):
            let parts = action.split(separator: ":", omittingEmptySubsequences: false)
            if parts.count >= 3 {
                let sub = String(parts[1])
                let val = String(parts[2])
                if sub == "simulate" {
                    if val == "off" || val == "clear" || val == "reset" {
                        js("petNative.thorSimulate(null)")
                    } else if let n = Int(val) {
                        js("petNative.thorSimulate(\(n))")
                    }
                } else if let d = Double(val), d.isFinite {
                    js("petNative.thorSetting(\(jsString(sub)), \(d))")
                }
            }
        case _ where action.hasPrefix("olaf:"):
            let parts = action.split(separator: ":", omittingEmptySubsequences: false)
            let allowedActions = Set(["hug", "sneeze", "headpop", "snowball", "blizzard", "summer", "sprinkle", "dance", "nextGag"])
            let allowedSettings = Set(["size", "snowIntensity", "sprinkleRate", "speed", "attackFreq", "animIntensity", "christmasOutfit", "screenSnow", "personalFlurry"])
            if parts.count == 2 {
                let sub = String(parts[1])
                guard allowedActions.contains(sub) else { return }
                js("petNative.olafAction(\(jsString(sub)))")
                return
            } else if parts.count == 3 {
                let sub = String(parts[1])
                let val = String(parts[2])
                if sub == "action" {
                    guard allowedActions.contains(val) else { return }
                    js("petNative.olafAction(\(jsString(val)))")
                    return
                } else if sub == "christmasMode" {
                    guard val == "1" || val == "0" || val == "true" || val == "false" || val == "on" || val == "off" else { return }
                    let on = (val == "1" || val == "true" || val == "on") ? "true" : "false"
                    js("petNative.olafSetting('christmasMode', \(on))")
                    return
                } else if allowedSettings.contains(sub), let d = Double(val), d.isFinite {
                    js("petNative.olafSetting(\(jsString(sub)), \(d))")
                    return
                }
            }
            return
        case _ where action.hasPrefix("mario:"):
            let parts = action.split(separator: ":", omittingEmptySubsequences: false)
            if parts.count >= 3 {
                let sub = String(parts[1])
                let val = String(parts[2])
                if sub == "spawn" {
                    // Dev-only control room button: spawn one specific enemy from Mario's
                    // pack (walker/shell/flying/jumping/ambush/elite/boss).
                    js("petNative.marioSpawnEnemy(\(jsString(val)))")
                } else if sub == "stage", let n = Int(val) {
                    // Dev-only control room button: jump straight to a stage (0 Small ..
                    // 3 Star) without waiting on real qblock hits/commits.
                    js("petNative.marioForceStage(\(n))")
                }
            }
        case "rename": renameAction()
        case "sound": soundAction()
        case "login": toggleLogin()
        case "reset": resetAction()
        case "watchFolder": watchFolder()
        case "bringHere": bringHere()
        case "dock": setDockIcon(!dockIconEnabled)
        case "repo": NSWorkspace.shared.open(URL(string: "https://github.com/jadhavgaurav/bitling")!)
        case "quit": NSApp.terminate(nil)
        default:
            // "pet:<id>" from the picker.
            guard action.hasPrefix("pet:") else { return }
            js("petNative.setSpecies(\(jsString(String(action.dropFirst(4)))))")
        }
        panel.refresh()
    }

    @objc private func patAction() { js("petNative.action('pat')") }
    @objc private func feedAction() { js("petNative.action('feed')") }
    @objc private func playAction() { js("petNative.action('play')") }
    @objc private func sleepAction() { js("petNative.action('sleep')") }
    @objc private func soundAction() { js("petNative.action('sound')") }

    /// Right clicking the pet opens the same menu as the menu bar item.
    private func showPetMenu() {
        NSApp.activate(ignoringOtherApps: true)
        let attached = statusItem.menu
        statusItem.menu = nil
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        statusItem.menu = attached
    }

    @objc private func toggleShown() {
        if window.isVisible { window.orderOut(nil) } else { window.orderFrontRegardless() }
    }

    @objc private func bringHere() {
        let screen = screenUnderMouse()
        let visible = screen.visibleFrame
        if desktopStage {
            window.setFrame(visible, display: true)
            js("petNative.stageSize(\(Double(petSizeScale)))")
            window.orderFrontRegardless()
            return
        }
        airborne = false
        flight = .none
        js("petNative.flight('landed')")
        walkRemaining = 0
        velocityX = 0
        velocityY = 0
        window.setFrameOrigin(NSPoint(x: visible.midX - petWindowSize.width / 2, y: visible.minY))
        window.orderFrontRegardless()
        saveWindowX()
    }

    @objc private func renameAction() {
        askName(first: false, suggestion: snapshot.name)
    }

    @objc private func resetAction() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Start over?"
        alert.informativeText = snapshot.hatched
            ? "\(snapshot.name) and its history will be gone for good. A new egg will take its place."
            : "The box will be replaced with a fresh one."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Keep my pet")
        alert.addButton(withTitle: "Start over")
        if alert.runModal() == .alertSecondButtonReturn {
            UserDefaults.standard.removeObject(forKey: stateDefaultsKey)
            activity.clear()
            js("petNative.reset()")
            panel.refresh()
        }
    }

    @objc private func toggleLogin() {
        guard #available(macOS 13.0, *) else { return }
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled { try service.unregister() } else { try service.register() }
        } catch {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "Could not change the login setting"
            alert.informativeText = "\(error.localizedDescription)\n\nMove Bitling.app to the Applications folder and try again."
            alert.runModal()
        }
    }

    // MARK: Git

    private func deliverGitEvent(_ event: GitEvent) {
        // Hooks and transcript tailing can report the same moment; keep the first within 3 seconds.
        if event.kind.hasPrefix("claude-") {
            let key = "\(event.kind)|\(event.name)"
            let now = Date()
            recentEvents = recentEvents.filter { now.timeIntervalSince($0.value) < 30 }
            if let last = recentEvents[key], now.timeIntervalSince(last) < 3 { return }
            recentEvents[key] = now
        }
        activity.record(event)
        panel.refresh()
        var dict = event.asDictionary
        if (dict["commitsToday"] as? Int ?? 0) == 0 && git.commitsToday > 0 {
            dict["commitsToday"] = git.commitsToday
        }
        if (dict["pushesToday"] as? Int ?? 0) == 0 && git.pushesToday > 0 {
            dict["pushesToday"] = git.pushesToday
        }
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              let json = String(data: data, encoding: .utf8) else { return }
        js("petNative.gitEvent(\(json))")
    }

    private func deliverGitStatus(_ status: GitStatus) {
        guard let data = try? JSONSerialization.data(withJSONObject: status.asDictionary),
              let json = String(data: data, encoding: .utf8) else { return }
        js("petNative.gitStatus(\(json))")
    }

    // MARK: Usage limits

    /// The provider's own icon (from Resources/logos) at menu size; nil leaves the item text-only.
    private func menuLogo(_ name: String) -> NSImage? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "logos"),
              let image = NSImage(contentsOf: url) else { return nil }
        image.size = NSSize(width: 16, height: 16)
        return image
    }

    /// "Codex: 5h 6% used · week 0% used". A window the tool never recorded is left out.
    private func quotaSummary(_ name: String, _ provider: QuotaProvider) -> String {
        func used(_ label: String, _ window: QuotaWindow?) -> String? {
            window.map { "\(label) \(Int($0.usedPercent.rounded()))% used" }
        }
        let parts = [used("5h", provider.fiveHour), used("week", provider.weekly)].compactMap { $0 }
        let base = parts.isEmpty ? "\(name): no recent usage data" : "\(name): " + parts.joined(separator: " · ")
        // Say so when the figures come from the logs because live data could not be had.
        return provider.liveStatus.map { "\(base) (\($0))" } ?? base
    }

    private func updateQuotaMenu() {
        if let data = quota.latestData {
            quotaClaudeItem.title = quotaSummary("Claude", data.claude)
            quotaCodexItem.title = quotaSummary("Codex", data.codex)
        }
        quotaSeparatorItem.isHidden = !showClaudeQuota && !showCodexQuota
        quotaClaudeItem.isHidden = !showClaudeQuota
        quotaCodexItem.isHidden = !showCodexQuota
    }

    /// The menu and the pet's HUD follow the same readings and the same on/off switches,
    /// so every change to either goes through here.
    private func renderQuota() {
        updateQuotaMenu()
        renderUsageStatus()
        let data = quota.latestData ?? QuotaData()
        let payload = QuotaPayload(claude: data.claude, codex: data.codex,
                                   showClaude: showClaudeQuota, showCodex: showCodexQuota)
        js("petNative.quotaUpdate(\(payload.json))")
    }

    /// A second menu bar item with a live readout: Claude's weekly use, CPU and memory, each
    /// coloured by how full it is. Its menu holds the detail and the switch for the pet's HUD.
    private func buildUsageStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.toolTip = "Claude usage, CPU and memory"
        usageMenu.autoenablesItems = false
        for entry in [usageClaudeItem, usageCodexItem, usageCPUItem, usageTempItem, usageGPUItem,
                      usageRAMItem, usageDiskItem, usageNetItem] {
            entry.isEnabled = false
            usageMenu.addItem(entry)
        }
        usageMenu.addItem(.separator())
        claudeSignInItem.target = self
        claudeSignInItem.action = #selector(signInToClaude)
        claudeSignInItem.isHidden = true
        usageMenu.addItem(claudeSignInItem)
        drankWaterItem.target = self
        drankWaterItem.action = #selector(drankWaterFromMenu)
        usageMenu.addItem(drankWaterItem)
        petHudItem.target = self
        petHudItem.action = #selector(togglePetUsageHud)
        petHudItem.state = petUsageHud ? .on : .off
        usageMenu.addItem(petHudItem)
        item.menu = usageMenu
        usageStatusItem = item
        renderUsageStatus()
    }

    private func renderUsageStatus() {
        guard let button = usageStatusItem?.button else { return }
        let labelAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12),
            .foregroundColor: NSColor.labelColor.withAlphaComponent(0.8),
        ]
        let title = NSMutableAttributedString()
        // A stale figure is the last one that worked, so it is dimmed and marked "~" rather than
        // coloured as if it were current.
        let dimmed = NSColor.labelColor.withAlphaComponent(0.5)
        func separate() {
            if title.length > 0 { title.append(NSAttributedString(string: "  ", attributes: labelAttributes)) }
        }
        func appendValue(_ name: String, _ value: String, _ color: NSColor) {
            separate()
            title.append(NSAttributedString(string: "\(name) ", attributes: labelAttributes))
            title.append(NSAttributedString(string: value, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
                .foregroundColor: color,
            ]))
        }
        func append(_ name: String, _ percent: Double?, stale: Bool = false) {
            let shown = percent.map { Int($0.rounded()) }
            let color = stale ? dimmed : shown.map { UsageColor.color(for: Double($0)) } ?? dimmed
            appendValue(name, shown.map { "\(stale ? "~" : "")\($0)%" } ?? "--", color)
        }
        let data = quota.latestData
        let claudeWeek = data?.claude.weekly
        let claudeStale = claudeWeek?.isStale() ?? false
        // Signed out, an old figure from the desktop app's history says nothing: ask for the sign-in.
        let signedOut = data?.claude.liveStatus == LiveFailure.signedOut.message
        for stat in StatusBarStat.allCases where statusBarStats.contains(stat) {
            switch stat {
            case .claude:
                guard showClaudeQuota else { break }
                if signedOut && (claudeWeek == nil || claudeStale) {
                    separate()
                    title.append(NSAttributedString(string: "Claude sign in", attributes: labelAttributes))
                } else {
                    append("Claude", claudeWeek?.usedPercent, stale: claudeStale)
                }
            case .codex:
                guard showCodexQuota else { break }
                let week = data?.codex.weekly
                append("Codex", week?.usedPercent, stale: week?.isStale() ?? false)
            case .cpu: append("CPU", latestSystem?.cpu)
            case .temp:
                // A Mac with no readable sensor gets no temperature rather than a permanent "--".
                guard let celsius = latestSystem?.temperature else { break }
                appendValue("Temp", "\(Int(celsius.rounded()))°", UsageColor.color(for: UsageColor.load(forCelsius: celsius)))
            case .gpu: append("GPU", latestSystem?.gpu)
            case .ram: append("RAM", latestSystem?.memory)
            case .disk: append("Disk", latestSystem?.disk)
            case .net:
                guard let down = latestSystem?.download, let up = latestSystem?.upload else { break }
                appendValue("Net", "↓\(NetworkRate.text(down)) ↑\(NetworkRate.text(up))", NSColor.labelColor)
            }
        }
        // With every stat switched off there is nothing to show; the switches stay in the control room.
        usageStatusItem?.isVisible = title.length > 0
        if !button.attributedTitle.isEqual(to: title) { button.attributedTitle = title }

        if let data {
            var claudeLine = quotaSummary("Claude", data.claude)
            if let week = claudeWeek, claudeStale {
                let minutes = max(1, Int((Date().timeIntervalSince1970 * 1000 - week.asOf) / 60000))
                claudeLine += " · last read \(minutes < 120 ? "\(minutes) min" : "\(minutes / 60) h") ago, not current"
            }
            usageClaudeItem.title = claudeLine
            usageCodexItem.title = quotaSummary("Codex", data.codex)
        }
        button.toolTip = claudeStale ? "Claude's figure is the last one read, not live. The rest is live."
            : "Usage and system stats"
        claudeSignInItem.isHidden = !(showClaudeQuota && signedOut)
        usageClaudeItem.isHidden = !showClaudeQuota
        usageCodexItem.isHidden = !showCodexQuota
        usageCPUItem.title = latestSystem?.cpu.map { "CPU: \(Int($0.rounded()))% used" } ?? "CPU: measuring…"
        usageRAMItem.title = latestSystem?.memory.map { "Memory: \(Int($0.rounded()))% used" } ?? "Memory: measuring…"
        usageDiskItem.title = latestSystem?.disk.map { percent in
            let free = latestSystem?.diskFreeBytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "?"
            return "Disk: \(Int(percent.rounded()))% full, \(free) free"
        } ?? "Disk: measuring…"
        usageTempItem.title = latestSystem?.temperature.map { "Temperature: \(Int($0.rounded())) °C" }
            ?? "Temperature: not available"
        usageGPUItem.title = latestSystem?.gpu.map { "GPU: \(Int($0.rounded()))% used" } ?? "GPU: not available"
        usageNetItem.title = latestSystem?.download.flatMap { down in
            latestSystem?.upload.map { "Network: \(NetworkRate.text(down))B/s down, \(NetworkRate.text($0))B/s up" }
        } ?? "Network: measuring…"
    }

    /// `claude auth login` asks questions and opens the browser, so it runs in a Terminal window.
    @objc private func signInToClaude() {
        guard let claude = ClaudeLiveUsage.claudePath else { return }
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("bitling-claude-sign-in.command")
        do {
            try "#!/bin/zsh -l\n'\(claude)' auth login\n".write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        } catch {
            UsageLog.write("claude: could not prepare the sign-in window")
            return
        }
        NSWorkspace.shared.open(script)
    }

    @objc private func togglePetUsageHud() {
        petUsageHud.toggle()
        UserDefaults.standard.set(petUsageHud, forKey: "petUsageHud")
        petHudItem.state = petUsageHud ? .on : .off
        renderHudSwitch()
    }

    private func renderHudSwitch() {
        js("petNative.hudEnabled(\(petUsageHud))")
    }

    /// Where the pet's feet sit in the window. Stage mode fills the screen and keeps its own floor.
    private func renderFloor() {
        let inset = desktopStage ? 0 : petFloorInsetBase * petSizeScale
        js("petNative.floorInset(\(Double(inset)))")
    }

    /// Sent every second; the HUD only paints it while it is open.
    private func renderSystem(_ sample: SystemMonitor.Sample) {
        latestSystem = sample
        renderUsageStatus()
        let cpu = sample.cpu.map { String(format: "%.1f", $0) } ?? "null"
        let memory = sample.memory.map { String(format: "%.1f", $0) } ?? "null"
        js("petNative.systemUpdate({cpu:\(cpu),memory:\(memory)})")
    }

    @objc private func watchFolder() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Watch"
        panel.message = "Bitling will look for git repositories up to three folders deep."
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { git.addRoot(url) }
    }

    @objc private func stopWatching(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        git.removeRoot(url)
    }

    @objc private func rescanRepos() {
        git.rescan()
        js("petNative.gitEvent({kind:'say', message: 'looking for repos…'})")
    }

    @objc private func toggleGitHooks() {
        NSApp.activate(ignoringOtherApps: true)
        let installed = GitHooks.installed()
        let alert = NSAlert()
        alert.messageText = installed ? "Disconnect global git hooks?" : "Connect global git hooks?"
        alert.informativeText = installed
            ? "Restores your previous global core.hooksPath setting. Bitling keeps noticing git activity by watching repositories directly."
            : "Sets git's global core.hooksPath to Bitling's hook folder so every repository on this Mac reports commits, merges, checkouts, rebases and pushes the moment they happen, even ones outside your home folder. Each hook calls your repository's own hook afterwards, and any global hooks path you already use is chained too."
        alert.addButton(withTitle: installed ? "Disconnect" : "Connect")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            if installed { try GitHooks.uninstall() } else { try GitHooks.install() }
            js("petNative.gitEvent({kind:'say', message: \(jsString(installed ? "hooks off" : "hooks on, every repo"))})")
        } catch {
            let failure = NSAlert()
            failure.messageText = "Could not update the git hooks setting"
            failure.informativeText = error.localizedDescription
            failure.runModal()
        }
    }

    /// Disconnects Bitling's own stored token, or starts the device-flow sign-in when
    /// nothing is connected yet. When `gh` is already logged in there is nothing of ours
    /// to disconnect, so this only ever touches the GitHubAuth-stored token.
    @objc private func toggleGitHubConnection() {
        NSApp.activate(ignoringOtherApps: true)
        if GitHubAuth.storedToken() != nil {
            let alert = NSAlert()
            alert.messageText = "Disconnect GitHub?"
            alert.informativeText = "Bitling forgets this sign-in. Actions runs and deployments still show up if the gh CLI is installed and logged in."
            alert.addButton(withTitle: "Disconnect")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            GitHubAuth.signOut()
            ci.refreshGitHubConnection()
            panel.refresh()
            return
        }
        let alert = NSAlert()
        alert.messageText = "Connect GitHub?"
        alert.informativeText = "Opens github.com in your browser to approve a one-time code, so Bitling can watch Actions runs and deployments without the gh CLI installed."
        alert.addButton(withTitle: "Connect")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        startGitHubDeviceFlow()
    }

    private func startGitHubDeviceFlow() {
        let code: GitHubAuth.DeviceCode
        do {
            code = try GitHubAuth.requestDeviceCode()
        } catch {
            let failure = NSAlert()
            failure.messageText = "Could not start GitHub sign-in"
            failure.informativeText = error.localizedDescription
            failure.runModal()
            return
        }
        // The code only ever appears in this alert, which is gone the moment the button is
        // clicked - if the user glances at the browser tab instead of this dialog, or it's
        // simply covered by the window GitHub opens, the code is unrecoverable without
        // cancelling and starting over. Put it on the clipboard so it's still available to
        // paste into GitHub's boxes even after this alert has closed.
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(code.userCode, forType: .string)
        let prompt = NSAlert()
        prompt.messageText = "Enter this code on GitHub"
        prompt.informativeText = "\(code.userCode)\n\nAlready copied to your clipboard - paste it (⌘V) into the boxes on github.com/login/device, which Bitling opens next."
        prompt.addButton(withTitle: "Open GitHub")
        prompt.addButton(withTitle: "Cancel")
        guard prompt.runModal() == .alertFirstButtonReturn else { return }
        NSWorkspace.shared.open(code.verificationURI)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            do {
                let token = try GitHubAuth.pollForToken(code)
                GitHubAuth.store(token)
                let login = GitHubAuth.fetchLogin(token: token) ?? "your account"
                self.ci.refreshGitHubConnection()
                DispatchQueue.main.async {
                    self.js("petNative.gitEvent({kind:'say', message: \(jsString("GitHub connected as \(login)"))})")
                    self.panel.refresh()
                }
            } catch {
                DispatchQueue.main.async {
                    self.js("petNative.gitEvent({kind:'say', message: \(jsString("GitHub sign-in didn't finish: \(error.localizedDescription)"))})")
                }
            }
        }
    }

    @objc private func pretendCommit() {
        let samples = ["fix: stop the widget from eating cookies", "wip", "feat: add jelly physics", "typo in README", "Revert \"remove tests\"", "refactor everything"]
        deliverGitEvent(GitEvent(kind: "commit", repo: "demo", branch: "main", message: samples.randomElement() ?? "commit", hash: String(UUID().uuidString.prefix(7)).lowercased(), insertions: Int.random(in: 1...600), deletions: Int.random(in: 0...80), files: Int.random(in: 1...12), commitsToday: git.commitsToday, pushesToday: git.pushesToday))
    }

    @objc private func pretendPush() {
        deliverGitEvent(GitEvent(kind: "push", repo: "demo", branch: "main", message: "", hash: "", commitsToday: git.commitsToday, pushesToday: git.pushesToday))
    }

    @objc private func toggleClaudeHooks() {
        NSApp.activate(ignoringOtherApps: true)
        let installed = ClaudeHooks.installed()
        let alert = NSAlert()
        alert.messageText = installed ? "Disconnect Claude Code hooks?" : "Connect Claude Code hooks?"
        alert.informativeText = installed
            ? "Removes the Bitling entries from the hooks section of ~/.claude/settings.json. Other hooks stay untouched. Bitling keeps watching transcripts."
            : "Adds Bitling to the hooks section of ~/.claude/settings.json for SessionStart, UserPromptSubmit, PreToolUse, Stop, Notification and SessionEnd. Each hook runs \(ClaudeHooks.command) which forwards one event to the pet. Existing hooks are kept, and a backup is written next to the file. This makes reactions instant and lets the pet tell you when Claude is waiting for permission."
        alert.addButton(withTitle: installed ? "Disconnect" : "Connect")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            if installed { try ClaudeHooks.uninstall() } else { try ClaudeHooks.install() }
            js("petNative.gitEvent({kind:'say', message: \(jsString(installed ? "hooks off. still watching." : "hooks on. I hear everything now."))})")
        } catch {
            let failure = NSAlert()
            failure.messageText = "Could not update ~/.claude/settings.json"
            failure.informativeText = error.localizedDescription
            failure.runModal()
        }
    }

    /// The line the pet stands on, in screen coordinates. The page keeps its ground
    /// 34px above the bottom of the window.
    /// Swallow clicks only where the creature actually is. Never while it is being dragged:
    /// a fast drag can outrun the cursor probe, and losing the pet mid-throw is worse than
    /// blocking a click. Flight is fine, since the host moves the window, not the mouse.
    private func setClickThrough(_ through: Bool) {
        let value = through && !dragging
        if window.ignoresMouseEvents != value { window.ignoresMouseEvents = value }
    }

    /// Where the creature's feet are in screen coordinates. A floater hangs in the
    /// middle of its window rather than standing on the bottom edge of it.
    /// Resize the creature in place: keep it centred on where it was and, if it was
    /// standing on the floor, keep it standing on the floor.
    private func applyPetSize(_ scale: CGFloat) {
        let wanted = max(0.7, min(2.0, scale))
        guard abs(wanted - petSizeScale) > 0.01 else { return }
        petSizeScale = wanted
        UserDefaults.standard.set(Double(wanted), forKey: petSizeDefaultsKey)
        if desktopStage {
            js("petNative.stageSize(\(Double(wanted)))")
            return
        }
        let visible = screenForWindow().visibleFrame
        var frame = window.frame
        let centreX = frame.midX
        let onFloor = abs(frame.minY - visible.minY) < 2
        frame.size = petWindowSize
        frame.origin.x = clampX(centreX - petWindowSize.width / 2, in: visible)
        frame.origin.y = onFloor ? visible.minY : min(frame.origin.y, visible.maxY - frame.height)
        window.setFrame(frame, display: true)
        hoverBase = frame.origin
        saveWindowX()
    }

    /// Shenron owns movement inside a display-sized transparent surface. Other pets
    /// retain the existing window physics and saved position.
    private func applyDesktopStage(_ enabled: Bool) {
        guard enabled != desktopStage else { return }
        let visible = screenForWindow().visibleFrame
        desktopStage = enabled
        renderFloor()
        airborne = false
        flight = .none
        velocityX = 0
        velocityY = 0
        walkRemaining = 0
        walkDirection = 0
        chuteOpen = false
        if enabled {
            ordinaryPetFrame = window.frame
            window.onStageDrag = { [weak self] dx, dy in
                self?.js("petNative.stageDrag(\(Double(dx)), \(Double(dy)))")
            }
            window.ignoresMouseEvents = true
            window.setFrame(visible, display: true)
            js("petNative.stageSize(\(Double(petSizeScale)))")
            if snapshot.species == "spiderman" { sendSpideyRooftops() }
        } else {
            window.onStageDrag = nil
            window.ignoresMouseEvents = false
            let previous = ordinaryPetFrame ?? NSRect(origin: visible.origin, size: petWindowSize)
            let origin = PetWindow.clamped(previous.origin, in: visible, size: petWindowSize)
            window.setFrame(NSRect(origin: origin, size: petWindowSize), display: true)
            ordinaryPetFrame = nil
            // Force locomotion to initialize even when switching between two floaters.
            floating = !(snapshot.locomotion == "float")
            js("petNative.stageSize(\(Double(petSizeScale)))")
        }
        lastMouse = NSPoint(x: -1, y: -1)
    }

    private func petFloorY() -> CGFloat {
        floating ? window.frame.minY + petWindowSize.height * 0.46 : window.frame.minY + 34
    }

    /// Switching between a walker and a floater has to move the creature: one belongs on
    /// the floor, the other in the air.
    private func applyLocomotion(_ isFloat: Bool) {
        if desktopStage { floating = true; return }
        guard isFloat != floating else { return }
        floating = isFloat
        guard !dragging else { return }
        if isFloat {
            airborne = false
            chuteOpen = false
            velocityX = 0
            velocityY = 0
            walkRemaining = 0
            if walkDirection != 0 { walkDirection = 0; js("petNative.walking(0)") }
            let visible = screenForWindow().visibleFrame
            flyTarget = NSPoint(
                x: clampX(window.frame.origin.x, in: visible),
                y: visible.minY + visible.height * 0.42
            )
            flight = .flying
            js("petNative.flight('takeoff')")
        } else if flight != .none {
            flight = .landing
            js("petNative.flight('landing')")
        }
    }

    @objc private func toggleSwarm() {
        swarmEnabled.toggle()
        UserDefaults.standard.set(swarmEnabled, forKey: "swarmOnDesktop")
        if !swarmEnabled { overlay.clearBeetles() }
        js("petNative.swarmMode(\(swarmEnabled ? "true" : "false"))")
    }

    @objc private func pretendTestsFailed() {
        deliverGitEvent(GitEvent(kind: "test-failed", repo: "demo", branch: "main", message: "pytest", hash: "", count: Int.random(in: 1...4), name: "demo/api"))
        DispatchQueue.main.asyncAfter(deadline: .now() + 14) { [weak self] in
            self?.deliverGitEvent(GitEvent(kind: "test-passed", repo: "demo", branch: "main", message: "pytest", hash: "", name: "demo/api"))
        }
    }

    @objc private func pretendDeploy() {
        deliverGitEvent(GitEvent(kind: "deploy-started", repo: "demo", branch: "main", message: "", hash: "", target: "production"))
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            self?.deliverGitEvent(GitEvent(kind: "deploy-finished", repo: "demo", branch: "main", message: "", hash: "", target: "production"))
        }
    }

    private func askName(first: Bool, suggestion: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = first ? "It booted up!" : "Rename your Bitling"
        alert.informativeText = first
            ? "Give your Bitling a name. You can change it later from the menu bar."
            : "Pick a new name."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
        field.stringValue = suggestion
        field.placeholderString = "Give it a name"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: first ? "Name it" : "Rename")
        alert.addButton(withTitle: "Cancel")
        let response = alert.runModal()
        let typed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = response == .alertFirstButtonReturn && !typed.isEmpty ? typed : (first ? suggestion : "")
        if !name.isEmpty { js("petNative.setName(\(jsString(name)))") }
    }

    // MARK: Motion

    private func screenForWindow() -> NSScreen {
        window.screen ?? NSScreen.main ?? NSScreen.screens[0]
    }

    private func screenUnderMouse() -> NSScreen {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens[0]
    }

    private func clampX(_ x: CGFloat, in visible: NSRect) -> CGFloat {
        min(max(x, visible.minX), max(visible.minX, visible.maxX - petWindowSize.width))
    }


    private func saveWindowX() {
        guard !desktopStage else { return }
        UserDefaults.standard.set(Double(window.frame.minX), forKey: windowXDefaultsKey)
    }

    private func dragStarted() {
        dragging = true
        chuteOpen = false
        wasFlying = flight != .none
        flight = .none
        airborne = false
        walkRemaining = 0
        if walkDirection != 0 { walkDirection = 0; js("petNative.walking(0)") }
        dragEventCount = 0
        js("petNative.grab()")
    }

    private func dragMoved(_ vx: CGFloat, _ vy: CGFloat) {
        dragEventCount += 1
        if dragEventCount % 3 == 0 { js("petNative.drag(\(Int(vx)), \(Int(vy)))") }
    }

    private func dragEnded(_ vx: CGFloat, _ vy: CGFloat) {
        defer { lastHoverReport = Date() }
        dragging = false
        js("petNative.release()")
        if desktopStage { return }
        if floating {
            // Dropped a floater: it simply stays in the air where you left it.
            flight = .hovering
            hoverBase = window.frame.origin
            hoverT = 0
            airborne = false
            velocityX = 0
            velocityY = 0
            js("petNative.flight('hover')")
            return
        }
        let onFloor = abs(window.frame.minY - screenForWindow().visibleFrame.minY) < 2
        if wasFlying && hypot(vx, vy) < 260 && !onFloor {
            // Let go gently mid-air while it was flying: it hovers where it was left.
            flight = .hovering
            hoverBase = window.frame.origin
            hoverT = 0
            js("petNative.flight('hover')")
            return
        }
        velocityX = max(-2200, min(2200, vx))
        velocityY = max(-2200, min(2200, vy))
        airborne = true
        js("petNative.flight('thrown')")
    }

    private func startWalk(direction: CGFloat, distance: CGFloat = 96) {
        guard !floating else { return }
        guard !dragging, !airborne, flight == .none, walkRemaining <= 0, window.isVisible else { return }
        let visible = screenForWindow().visibleFrame
        var dir = direction
        let target = window.frame.minX + dir * distance
        if target < visible.minX || target + petWindowSize.width > visible.maxX { dir = -dir }
        walkDirection = dir
        walkRemaining = distance
        js("petNative.walking(\(Int(dir)))")
    }

    @objc private func screensChanged() {
        // The floor may have moved (dock, resolution, display added or removed): let gravity sort it out.
        let visible = screenForWindow().visibleFrame
        if desktopStage {
            window.setFrame(visible, display: true)
            js("petNative.stageSize(\(Double(petSizeScale)))")
            return
        }
        var origin = window.frame.origin
        origin.x = clampX(origin.x, in: visible)
        if origin.y < visible.minY { origin.y = visible.minY }
        window.setFrameOrigin(origin)
        if flight != .none { hoverBase = origin; flyTarget = origin; return }
        airborne = true
    }

    private func sendSpideyRooftops() {
        guard snapshot.species == "spiderman",
              let windowList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return }
        var rooftops: [[String: Any]] = []
        let screenH = NSScreen.main?.frame.height ?? 1080
        let winFrame = window.frame
        for win in windowList {
            guard let layer = win[kCGWindowLayer as String] as? Int, layer == 0,
                  let bounds = win[kCGWindowBounds as String] as? [String: CGFloat],
                  let w = bounds["Width"], let h = bounds["Height"],
                  let x = bounds["X"], let y = bounds["Y"],
                  w > 180, h > 120 else { continue }
            if abs(x - winFrame.minX) < 10 && abs(w - winFrame.width) < 10 { continue }
            let localX = x - winFrame.minX
            let localY = y - (screenH - winFrame.maxY)
            let owner = win[kCGWindowOwnerName as String] as? String ?? "Window"
            rooftops.append([
                "x": Double(localX),
                "y": Double(localY),
                "w": Double(w),
                "h": Double(h),
                "title": owner
            ])
        }
        if let data = try? JSONSerialization.data(withJSONObject: rooftops),
           let jsonStr = String(data: data, encoding: .utf8) {
            js("petNative.setWindowRooftops(\(jsonStr))")
        }
    }

    private func tick() {
        tickCount += 1
        if tickCount % 30 == 0 { panel.refresh() }
        if snapshot.species == "spiderman" {
            if tickCount % 30 == 0 {
                let idle = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: ~0)!)
                js("petNative.setUserActive(\(idle < 4.0 ? "true" : "false"))")
            }
            if tickCount % 60 == 0 {
                sendSpideyRooftops()
            }
        }
        guard !dragging else { return }
        let dt: CGFloat = 1.0 / 60.0
        let visible = screenForWindow().visibleFrame
        var frame = window.frame
        let floor = visible.minY

        if !desktopStage {
            switch flight {
            case .flying:
                chuteOpen = false
                let dx = flyTarget.x - frame.origin.x, dy = flyTarget.y - frame.origin.y
                let dist = hypot(dx, dy)
                if dist < 3 {
                    flight = .hovering
                    hoverBase = frame.origin
                    hoverT = 0
                    js("petNative.flight('hover')")
                    saveWindowX()
                } else {
                    let speed = min(380, 70 + dist * 2.2)
                    frame.origin.x += dx / dist * speed * dt
                    frame.origin.y += dy / dist * speed * dt
                    window.setFrameOrigin(frame.origin)
                    // Tell the page which way it is travelling so it can pitch into the flight
                    // and aim its thrust backwards. Screen coordinates: y grows downward.
                    if tickCount % 6 == 0 {
                        js("petNative.flightVec(\(String(format: "%.2f", dx / dist)), \(String(format: "%.2f", -dy / dist)))")
                    }
                }
            case .hovering:
                if tickCount % 12 == 0 { js("petNative.flightVec(0, 0)") }
                hoverT += dt
                frame.origin = hoverBase
                window.setFrameOrigin(frame.origin)
            case .landing:
                frame.origin.y -= 230 * dt
                frame.origin.x = clampX(frame.origin.x, in: visible)
                if frame.origin.y <= floor {
                    frame.origin.y = floor
                    flight = .none
                    airborne = false
                    velocityX = 0
                    velocityY = 0
                    js("petNative.flight('landed')")
                    saveWindowX()
                }
                window.setFrameOrigin(frame.origin)
            case .none:
                if airborne {
                    let height = frame.minY - floor
                    if chuteOpen {
                        // Under canopy: slow terminal descent with a gentle side-to-side drift.
                        velocityY += max(0, (-140 - velocityY)) * min(1, dt * 3)
                        velocityY = max(velocityY, -170)
                        chuteSway += dt * 1.7
                        velocityX += (sin(chuteSway) * 70 - velocityX) * min(1, dt * 2)
                    } else {
                        velocityY -= 2600 * dt
                        // Falling fast with room to spare: pop the chute.
                        if velocityY < -620 && height > max(220, visible.height * 0.22) {
                            chuteOpen = true
                            js("petNative.flight('chute')")
                        }
                    }
                    frame.origin.x += velocityX * dt
                    frame.origin.y += velocityY * dt
                    if frame.minX < visible.minX { frame.origin.x = visible.minX; velocityX = abs(velocityX) * (chuteOpen ? 0.4 : 0.5) }
                    if frame.maxX > visible.maxX { frame.origin.x = visible.maxX - frame.width; velocityX = -abs(velocityX) * (chuteOpen ? 0.4 : 0.5) }
                    if frame.maxY > visible.maxY { frame.origin.y = visible.maxY - frame.height; velocityY = -abs(velocityY) * 0.3 }
                    if frame.minY <= floor {
                        // Robots land on their feet: no bounce, a knee bend instead.
                        frame.origin.y = floor
                        let impact = chuteOpen ? 0.12 : min(0.45, abs(velocityY) / 2600)
                        velocityY = 0
                        velocityX = 0
                        airborne = false
                        if chuteOpen { chuteOpen = false; js("petNative.flight('chute-cut')") }
                        js("petNative.land(\(String(format: "%.2f", impact)))")
                        saveWindowX()
                    }
                    window.setFrameOrigin(frame.origin)
                } else if walkRemaining > 0 {
                    let speed: CGFloat = snapshot.species == "kaiju" ? 32 : 70
                    let step = min(walkRemaining, speed * dt)
                    frame.origin.x += step * walkDirection
                    walkRemaining -= step
                    if frame.minX < visible.minX || frame.maxX > visible.maxX {
                        frame.origin.x = clampX(frame.origin.x, in: visible)
                        walkRemaining = 0
                    }
                    window.setFrameOrigin(frame.origin)
                    if walkRemaining <= 0 {
                        walkDirection = 0
                        js("petNative.walking(0)")
                        saveWindowX()
                    }
                } else if abs(frame.minY - floor) > 1 {
                    airborne = true
                    js("petNative.flight('thrown')")
                }
            }
        }

        if tickCount % 6 == 0 && swarmEnabled && window.isVisible {
            let list = overlay.swarm(relativeTo: window.frame)
            if !list.isEmpty || lastSwarmCount != 0 {
                lastSwarmCount = list.count
                if let data = try? JSONSerialization.data(withJSONObject: list),
                   let json = String(data: data, encoding: .utf8) {
                    js("petNative.swarm(\(json))")
                }
            }
        }

        if Date().timeIntervalSince(lastHoverReport) > 3 {
            // A failed full-display renderer must never block every app underneath.
            window.ignoresMouseEvents = desktopStage
        }

        // Every other tick: the page cannot decide whether the cursor is over the creature
        // until it knows where the cursor is, and that answer gates every click.
        if tickCount % 2 == 0 && window.isVisible {
            let mouse = NSEvent.mouseLocation
            if mouse != lastMouse {
                lastMouse = mouse
                let localX = mouse.x - frame.minX
                let localY = frame.maxY - mouse.y
                js("petNative.cursor(\(Int(localX)), \(Int(localY)))")
            }
        }
    }
}

// MARK: - Global git hooks (core.hooksPath)

enum GitHooks {
    static let hookNames = ["post-commit", "post-merge", "post-checkout", "post-rewrite", "pre-push"]
    private static let previousKey = "gitPreviousHooksPath"

    struct HooksError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Placeholders: __TOOL__ (path to the bitling command), __NAME__ (hook name),
    /// __CHAIN__ (an optional call into a pre-existing global hooks path).
    private static let hookTemplate = """
    #!/bin/sh
    # Installed by Bitling. Reports this event to the desktop pet, then runs your own hooks.
    "__TOOL__" git __NAME__ "$@" >/dev/null 2>&1 || true
    __CHAIN__
    repo_hook="$(git rev-parse --git-common-dir 2>/dev/null)/hooks/__NAME__"
    if [ -x "$repo_hook" ]; then exec "$repo_hook" "$@"; fi
    exit 0
    """

    static var directory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Bitling/githooks")
    }

    /// Runs git and returns trimmed stdout. Throws with git's own stderr message on a
    /// non-zero exit, except for `config --get` on an unset key, which git reports as
    /// exit 1 with no stderr, not a real failure.
    @discardableResult
    private static func git(_ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        try process.run()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let stdout = String(decoding: outData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let stderr = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard process.terminationStatus != 0 else { return stdout }
        let isUnsetGet = arguments.first == "config" && arguments.contains("--get") && stdout.isEmpty && stderr.isEmpty
        guard !isUnsetGet else { return stdout }
        throw HooksError(message: stderr.isEmpty ? "git exited with status \(process.terminationStatus)" : stderr)
    }

    static func currentHooksPath() -> String {
        (try? git(["config", "--global", "--get", "core.hooksPath"])) ?? ""
    }

    static func installed() -> Bool {
        currentHooksPath() == directory.path
    }

    /// `git config --global` briefly fails with a lock-file error if another git process
    /// on the machine is also writing the global config at that instant. That is a normal,
    /// recoverable race, not a real failure, so retry a few times before giving up.
    private static func retryingGlobalConfig(_ arguments: [String]) throws {
        var lastError: Error?
        for attempt in 0..<5 {
            do {
                try git(["config", "--global"] + arguments)
                return
            } catch {
                lastError = error
                if attempt < 4 { Thread.sleep(forTimeInterval: 0.2) }
            }
        }
        throw lastError ?? HooksError(message: "git config --global \(arguments.joined(separator: " ")) failed")
    }

    private static func setGlobalConfig(_ key: String, _ value: String) throws {
        try retryingGlobalConfig([key, value])
    }

    static func install() throws {
        let previous = currentHooksPath()
        if !previous.isEmpty, previous != directory.path {
            UserDefaults.standard.set(previous, forKey: previousKey)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let tool = "\(Bundle.main.bundlePath)/Contents/Resources/bitling"
        let chained = UserDefaults.standard.string(forKey: previousKey) ?? ""
        for name in hookNames {
            // Built from a template so the shell quoting stays readable.
            var script = Self.hookTemplate
                .replacingOccurrences(of: "__TOOL__", with: tool)
                .replacingOccurrences(of: "__NAME__", with: name)
            if chained.isEmpty {
                script = script.replacingOccurrences(of: "__CHAIN__", with: "")
            } else {
                let chain = """
                if [ -x "\(chained)/\(name)" ]; then
                  "\(chained)/\(name)" "$@" || exit $?
                fi
                """
                script = script.replacingOccurrences(of: "__CHAIN__", with: chain)
            }
            let url = directory.appendingPathComponent(name)
            try script.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        try setGlobalConfig("core.hooksPath", directory.path)
        guard installed() else { throw HooksError(message: "git accepted core.hooksPath but reading it back gave a different value") }
    }

    static func uninstall() throws {
        let previous = UserDefaults.standard.string(forKey: previousKey) ?? ""
        if previous.isEmpty {
            try retryingGlobalConfig(["--unset", "core.hooksPath"])
        } else {
            try setGlobalConfig("core.hooksPath", previous)
        }
        UserDefaults.standard.removeObject(forKey: previousKey)
    }
}

// MARK: - Claude Code hooks in ~/.claude/settings.json

enum ClaudeHooks {
    static let events = ["SessionStart", "UserPromptSubmit", "PreToolUse", "Stop", "Notification", "SessionEnd"]
    static var command: String { "\(Bundle.main.bundlePath)/Contents/Resources/bitling claude" }
    private static var settingsURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/settings.json")
    }

    struct HooksError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private static func load() throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: settingsURL.path) else { return [:] }
        let data = try Data(contentsOf: settingsURL)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw HooksError(message: "settings.json is not a JSON object")
        }
        return object
    }

    private static func save(_ settings: [String: Any]) throws {
        let backup = settingsURL.deletingLastPathComponent().appendingPathComponent("settings.json.bitling-backup")
        if FileManager.default.fileExists(atPath: settingsURL.path) {
            try? FileManager.default.removeItem(at: backup)
            try FileManager.default.copyItem(at: settingsURL, to: backup)
        }
        let data = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: settingsURL, options: .atomic)
    }

    private static func isOurs(_ group: [String: Any]) -> Bool {
        let hooks = group["hooks"] as? [[String: Any]] ?? []
        return !hooks.isEmpty && hooks.allSatisfy { ($0["command"] as? String ?? "").hasSuffix("/bitling claude") }
    }

    static func installed() -> Bool {
        guard let settings = try? load(), let hooks = settings["hooks"] as? [String: Any] else { return false }
        let groups = hooks["UserPromptSubmit"] as? [[String: Any]] ?? []
        return groups.contains(where: isOurs)
    }

    static func install() throws {
        var settings = try load()
        var hooks = settings["hooks"] as? [String: Any] ?? [:]
        for event in events {
            var groups = hooks[event] as? [[String: Any]] ?? []
            groups.removeAll(where: isOurs)
            groups.append(["matcher": "", "hooks": [["type": "command", "command": command, "timeout": 10]]])
            hooks[event] = groups
        }
        settings["hooks"] = hooks
        try save(settings)
    }

    static func uninstall() throws {
        var settings = try load()
        guard var hooks = settings["hooks"] as? [String: Any] else { return }
        for event in events {
            var groups = hooks[event] as? [[String: Any]] ?? []
            groups.removeAll(where: isOurs)
            if groups.isEmpty { hooks.removeValue(forKey: event) } else { hooks[event] = groups }
        }
        settings["hooks"] = hooks
        try save(settings)
    }
}

// An app opened from Finder may hold only 256 files at once, and every git, gh or Codex process it
// runs needs several; running out for a moment crashed the usage check.
var fileLimit = rlimit()
if getrlimit(RLIMIT_NOFILE, &fileLimit) == 0, fileLimit.rlim_cur < 4096 {
    fileLimit.rlim_cur = min(4096, fileLimit.rlim_max)
    setrlimit(RLIMIT_NOFILE, &fileLimit)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
