import AppKit
import Darwin
import IOKit

/// The stats the menu bar can show, in the order it shows them. The raw values are also the
/// switch names in panel.html and the saved settings.
enum StatusBarStat: String, CaseIterable {
    case claude, codex, cpu, temp, gpu, ram, disk, net

    var shownByDefault: Bool { ![.codex, .gpu, .net].contains(self) }
    private var defaultsKey: String { "statusBar.\(rawValue)" }

    static func saved(in defaults: UserDefaults = .standard) -> Set<StatusBarStat> {
        Set(allCases.filter { defaults.object(forKey: $0.defaultsKey) as? Bool ?? $0.shownByDefault })
    }

    func save(_ shown: Bool, in defaults: UserDefaults = .standard) {
        defaults.set(shown, forKey: defaultsKey)
    }
}

/// A transfer rate short enough for the menu bar.
enum NetworkRate {
    static func text(_ bytesPerSecond: Double) -> String {
        let kilobytes = max(0, bytesPerSecond) / 1000
        if kilobytes < 999.5 { return "\(Int(kilobytes.rounded()))K" }
        return String(format: "%.1fM", kilobytes / 1000)
    }
}

/// Green at 0%, amber at 60%, red from 85%, blended smoothly between. The pet page's bars
/// use the same stops, so the menu bar and the pet agree.
enum UsageColor {
    private static let stops: [(at: Double, rgb: [Double])] = [
        (0, [34, 197, 94]), (60, [245, 158, 11]), (85, [239, 68, 68]),
    ]

    static func rgb(for percent: Double) -> [Int] {
        let p = min(100, max(0, percent))
        guard let last = stops.last else { return [0, 0, 0] }
        if p >= last.at { return last.rgb.map { Int($0) } }
        let index = stops.lastIndex { $0.at <= p } ?? 0
        let from = stops[index], to = stops[index + 1]
        let t = (p - from.at) / (to.at - from.at)
        return zip(from.rgb, to.rgb).map { Int(($0 + ($1 - $0) * t).rounded()) }
    }

    /// Puts a chip temperature on the same scale: green when idle, red from about 95 °C.
    static func load(forCelsius celsius: Double) -> Double { min(100, max(0, (celsius - 35) * 1.4)) }

    static func color(for percent: Double) -> NSColor {
        let c = rgb(for: percent).map { CGFloat($0) / 255 }
        return NSColor(srgbRed: c[0], green: c[1], blue: c[2], alpha: 1)
    }
}

/// The die temperature sensors, read through IOHIDEventSystemClient. macOS has no public call for
/// this, so every symbol is looked up at run time and any miss just means "no temperature".
private final class ChipTemperature {
    private typealias Create = @convention(c) (CFAllocator?) -> Unmanaged<CFTypeRef>?
    private typealias SetMatching = @convention(c) (CFTypeRef, CFDictionary) -> Int32
    private typealias CopyServices = @convention(c) (CFTypeRef) -> Unmanaged<CFArray>?
    private typealias CopyProperty = @convention(c) (CFTypeRef, CFString) -> Unmanaged<CFTypeRef>?
    private typealias CopyEvent = @convention(c) (CFTypeRef, Int64, Int32, Int64) -> Unmanaged<CFTypeRef>?
    private typealias FloatValue = @convention(c) (CFTypeRef, Int32) -> Double

    private static let temperatureEvent: Int64 = 15

    private var client: CFTypeRef?
    private var sensors: [CFTypeRef] = []
    private var copyEvent: CopyEvent?
    private var floatValue: FloatValue?

    init() {
        func symbol<T>(_ name: String, _ type: T.Type) -> T? {
            // RTLD_DEFAULT: IOKit is already loaded.
            dlsym(UnsafeMutableRawPointer(bitPattern: -2), name).map { unsafeBitCast($0, to: type) }
        }
        guard let create = symbol("IOHIDEventSystemClientCreate", Create.self),
              let setMatching = symbol("IOHIDEventSystemClientSetMatching", SetMatching.self),
              let copyServices = symbol("IOHIDEventSystemClientCopyServices", CopyServices.self),
              let copyProperty = symbol("IOHIDServiceClientCopyProperty", CopyProperty.self),
              let copyEvent = symbol("IOHIDServiceClientCopyEvent", CopyEvent.self),
              let floatValue = symbol("IOHIDEventGetFloatValue", FloatValue.self),
              let client = create(kCFAllocatorDefault)?.takeRetainedValue() else { return }
        // Apple's vendor page, temperature sensor usage.
        _ = setMatching(client, ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary)
        let services = copyServices(client)?.takeRetainedValue() as [AnyObject]? ?? []
        sensors = services.filter { service in
            let name = copyProperty(service, "Product" as CFString)?.takeRetainedValue() as? String
            return name?.contains("tdie") == true
        }
        self.client = client  // the services stop answering once their client is released
        self.copyEvent = copyEvent
        self.floatValue = floatValue
    }

    /// The average of the die sensors in °C, or nil on a Mac that reports none.
    func celsius() -> Double? {
        guard let copyEvent, let floatValue else { return nil }
        let readings: [Double] = sensors.compactMap { sensor in
            guard let event = copyEvent(sensor, Self.temperatureEvent, 0, 0)?.takeRetainedValue() else { return nil }
            let value = floatValue(event, Int32(Self.temperatureEvent << 16))
            return value > 0 && value < 150 ? value : nil
        }
        return readings.isEmpty ? nil : readings.reduce(0, +) / Double(readings.count)
    }
}

/// Whole-machine readings, taken from the kernel once per sample.
final class SystemMonitor {
    struct Sample {
        /// Share of CPU time spent busy since the previous sample, 0 to 100. Nil until there is a baseline.
        let cpu: Double?
        /// Share of physical memory in use, 0 to 100.
        let memory: Double?
        /// Share of the startup disk in use, 0 to 100, and the bytes still free on it.
        let disk: Double?
        let diskFreeBytes: Int64?
        /// Chip temperature in °C.
        let temperature: Double?
        /// Share of the GPU busy, 0 to 100.
        let gpu: Double?
        /// Bytes per second over Ethernet and Wi-Fi since the previous sample.
        let download: Double?
        let upload: Double?
    }

    var onSample: ((Sample) -> Void)?
    private var timer: Timer?
    private var previousTicks: [CoreTicks] = []
    private let physicalMemory = ProcessInfo.processInfo.physicalMemory

    private let chip = ChipTemperature()
    private var latestTemperature: Double?
    private var latestDisk: (percent: Double, freeBytes: Int64)?
    private static let diskEvery = 30
    private var sampleCount = 0
    private var previousTraffic: [String: (received: UInt32, sent: UInt32)] = [:]
    private var previousTrafficTime: TimeInterval = 0

    private struct CoreTicks {
        let busy: UInt32
        let total: UInt32
    }

    func start(interval: TimeInterval = 2) {
        sample()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in self?.sample() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func sample() {
        // Free space moves slowly and the system is slow to report it (about a third of this
        // monitor's cost), so it is read once a minute.
        if sampleCount % Self.diskEvery == 0 { latestDisk = diskUsage() }
        let disk = latestDisk
        // Temperature moves slowly and asks some twenty sensors, so every third sample is plenty.
        if sampleCount % 3 == 0 { latestTemperature = chip.celsius() }
        sampleCount &+= 1
        let traffic = networkRates()
        onSample?(Sample(cpu: cpuPercent(), memory: memoryPercent(),
                         disk: disk?.percent, diskFreeBytes: disk?.freeBytes,
                         temperature: latestTemperature, gpu: gpuPercent(),
                         download: traffic?.download, upload: traffic?.upload))
    }

    /// The figure Activity Monitor's GPU history draws, from the graphics driver's own statistics.
    private func gpuPercent() -> Double? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS
        else { return nil }
        defer { IOObjectRelease(iterator) }
        var busiest: Double?
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            let statistics = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString,
                                                             kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any]
            guard let used = (statistics?["Device Utilization %"] as? NSNumber)?.doubleValue else { continue }
            busiest = max(busiest ?? 0, min(100, max(0, used)))
        }
        return busiest
    }

    /// Only the "en" interfaces: counting a VPN tunnel as well would count its traffic twice.
    private func networkRates() -> (download: Double, upload: Double)? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }

        var now: [String: (received: UInt32, sent: UInt32)] = [:]
        for entry in sequence(first: list, next: { $0?.pointee.ifa_next }) {
            guard let interface = entry?.pointee, let address = interface.ifa_addr,
                  address.pointee.sa_family == UInt8(AF_LINK), let data = interface.ifa_data else { continue }
            let name = String(cString: interface.ifa_name)
            guard name.hasPrefix("en") else { continue }
            let counters = data.assumingMemoryBound(to: if_data.self).pointee
            now[name] = (counters.ifi_ibytes, counters.ifi_obytes)
        }

        let time = ProcessInfo.processInfo.systemUptime
        let elapsed = time - previousTrafficTime
        let before = previousTraffic
        previousTraffic = now
        previousTrafficTime = time
        guard !before.isEmpty, elapsed > 0 else { return nil }

        var received: UInt64 = 0, sent: UInt64 = 0
        for (name, counters) in now {
            guard let old = before[name] else { continue }
            // The counters are 32-bit and wrap. A "delta" past half the range is a reset interface.
            let down = counters.received &- old.received, up = counters.sent &- old.sent
            if down < UInt32.max / 2 { received += UInt64(down) }
            if up < UInt32.max / 2 { sent += UInt64(up) }
        }
        return (Double(received) / elapsed, Double(sent) / elapsed)
    }

    /// The startup disk, as Finder reports it: the space macOS will let apps use, which includes
    /// purgeable caches it can clear on demand, so the figure matches the Storage pane in Settings.
    private func diskUsage() -> (percent: Double, freeBytes: Int64)? {
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        guard let values = try? URL(fileURLWithPath: "/").resourceValues(forKeys: keys),
              let total = values.volumeTotalCapacity, total > 0,
              let free = values.volumeAvailableCapacityForImportantUsage else { return nil }
        let used = Double(Int64(total) - free) / Double(total) * 100
        return (min(100, max(0, used)), free)
    }

    /// The kernel's tick counters are 32-bit and wrap, so every delta uses wrapping subtraction.
    private func cpuPercent() -> Double? {
        var info: processor_info_array_t?
        var coreCount: natural_t = 0
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &coreCount, &info, &infoCount) == KERN_SUCCESS,
              let info else { return nil }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: info)),
                          vm_size_t(infoCount) * vm_size_t(MemoryLayout<integer_t>.stride))
        }

        let states = Int(CPU_STATE_MAX)
        let ticks: [CoreTicks] = (0..<Int(coreCount)).map { core in
            let base = core * states
            let user = UInt32(bitPattern: info[base + Int(CPU_STATE_USER)])
            let system = UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)])
            let nice = UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)])
            let idle = UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)])
            let busy = user &+ system &+ nice
            return CoreTicks(busy: busy, total: busy &+ idle)
        }
        defer { previousTicks = ticks }

        guard previousTicks.count == ticks.count else { return nil }
        var busy: UInt64 = 0
        var total: UInt64 = 0
        for (now, before) in zip(ticks, previousTicks) {
            busy += UInt64(now.busy &- before.busy)
            total += UInt64(now.total &- before.total)
        }
        guard total > 0 else { return nil }
        return Double(busy) / Double(total) * 100
    }

    /// Activity Monitor's "Memory Used": everything that is neither free nor file cache. File cache
    /// (the "external" pages) is left out because macOS gives it back the moment a program asks,
    /// so counting it would show a healthy machine as full.
    ///
    /// Checked against Activity Monitor itself, read through accessibility over seven paired
    /// samples: this matched to within 0.01 GB on average. The textbook sum of app, wired and
    /// compressed memory read about 0.9 GB low on the same machine.
    private func memoryPercent() -> Double? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS, physicalMemory > 0 else { return nil }
        let pageSize = UInt64(vm_kernel_page_size)
        let totalPages = physicalMemory / pageSize
        // free_count also holds the speculative pages; vm_stat's "Pages free" does not, and the
        // figure that matches Activity Monitor counts them as used.
        let freePages = UInt64(stats.free_count) &- UInt64(min(stats.speculative_count, stats.free_count))
        let cachePages = UInt64(stats.external_page_count)
        let usedPages = totalPages &- min(totalPages, freePages + cachePages)
        return min(100, Double(usedPages * pageSize) / Double(physicalMemory) * 100)
    }
}
