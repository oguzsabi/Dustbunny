import Foundation
import Darwin
import IOKit
import IOKit.ps
import CoreWLAN
import SystemConfiguration
import DustbunnyCore

// Small readers over public system APIs. No networking, nothing stored or sent.
// None of these touch the UI; the sampler calls them off the main thread.

// MARK: - sysctl helpers

enum SysctlValue {
    static func int(_ name: String) -> Int? {
        var value: Int64 = 0
        var size = MemoryLayout<Int64>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        switch size {
        case MemoryLayout<Int32>.size: return Int(Int32(truncatingIfNeeded: value))
        default: return Int(value)
        }
    }

    static func read<T>(_ name: String, as: T.Type, initial: T) -> T? {
        var value = initial
        var size = MemoryLayout<T>.size
        let ok = withUnsafeMutableBytes(of: &value) { sysctlbyname(name, $0.baseAddress, &size, nil, 0) == 0 }
        return ok ? value : nil
    }
}

// MARK: - Memory

enum MemoryReader {
    private static let host = mach_host_self()
    private static let pageSize = UInt64(SysctlValue.int("hw.pagesize") ?? 16384)
    private static let total = ProcessInfo.processInfo.physicalMemory

    static func read() -> MemorySnapshot? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return nil }
        let b = MonitorMath.memoryBreakdown(
            total: total, pageSize: pageSize,
            freePages: UInt64(stats.free_count), speculativePages: UInt64(stats.speculative_count),
            internalPages: UInt64(stats.internal_page_count), purgeablePages: UInt64(stats.purgeable_count),
            externalPages: UInt64(stats.external_page_count), wiredPages: UInt64(stats.wire_count),
            compressorPages: UInt64(stats.compressor_page_count))

        let swap = SysctlValue.read("vm.swapusage", as: xsw_usage.self, initial: xsw_usage())
        let level = SysctlValue.int("kern.memorystatus_vm_pressure_level") ?? 1
        let available = SysctlValue.int("kern.memorystatus_level")
        return MemorySnapshot(
            total: total, used: b.used, app: b.app, wired: b.wired, compressed: b.compressed, cached: b.cached,
            free: b.free, swapUsed: swap?.xsu_used ?? 0, swapTotal: swap?.xsu_total ?? 0,
            pressure: MemoryPressure(sysctlLevel: level),
            pressurePercent: available.map { max(0, min(100, 100 - $0)) })
    }
}

// MARK: - CPU

enum CPUReader {
    private static let host = mach_host_self()

    static func ticks() -> [CoreTicks] {
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        var cpuCount: natural_t = 0
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &cpuCount, &info, &infoCount) == KERN_SUCCESS,
              let info else { return [] }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: info)),
                          vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride))
        }
        var out: [CoreTicks] = []
        out.reserveCapacity(Int(cpuCount))
        for i in 0..<Int(cpuCount) {
            let base = Int(CPU_STATE_MAX) * i
            func t(_ state: Int32) -> UInt32 { UInt32(bitPattern: info[base + Int(state)]) }
            out.append(CoreTicks(user: t(CPU_STATE_USER), system: t(CPU_STATE_SYSTEM),
                                 idle: t(CPU_STATE_IDLE), nice: t(CPU_STATE_NICE)))
        }
        return out
    }

    static func loadAverage() -> [Double] {
        var avg = [Double](repeating: 0, count: 3)
        return getloadavg(&avg, 3) == 3 ? avg : []
    }

    static func bootDate() -> Date? {
        guard let tv = SysctlValue.read("kern.boottime", as: timeval.self, initial: timeval()), tv.tv_sec > 0 else { return nil }
        return Date(timeIntervalSince1970: Double(tv.tv_sec) + Double(tv.tv_usec) / 1_000_000)
    }

    static let logicalCores = SysctlValue.int("hw.logicalcpu") ?? ProcessInfo.processInfo.activeProcessorCount
    static let performanceCores = SysctlValue.int("hw.perflevel0.physicalcpu")
    static let efficiencyCores = SysctlValue.int("hw.perflevel1.physicalcpu")
}

// MARK: - Battery

enum BatteryReader {
    /// Nil on Macs without an internal battery.
    /// `withHealth` also asks macOS for the battery's wear, once an hour (about 0.15 s). Without it, the last answer
    /// is used.
    static func read(withHealth: Bool = false) -> BatterySnapshot? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        var source: [String: Any]?
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any] else { continue }
            if d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType, d[kIOPSIsPresentKey] as? Bool != false {
                source = d
                break
            }
        }
        guard let source else { return nil }

        let current = source[kIOPSCurrentCapacityKey] as? Int ?? 0
        let maxCap = source[kIOPSMaxCapacityKey] as? Int ?? 100
        let percent = maxCap > 0 ? Int((Double(current) / Double(maxCap) * 100).rounded()) : current
        let onAC = source[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
        let charging = source[kIOPSIsChargingKey] as? Bool ?? false
        let charged = source[kIOPSIsChargedKey] as? Bool ?? false
        let state: ChargeState = charging ? .charging : onAC ? (charged || percent >= 100 ? .charged : .pluggedIn) : .onBattery
        let minutes: Int? = switch state {
        case .charging: MonitorMath.validMinutes(source[kIOPSTimeToFullChargeKey] as? Int)
        case .onBattery: MonitorMath.validMinutes(source[kIOPSTimeToEmptyKey] as? Int)
        default: nil
        }
        let (health, healthAsked) = BatteryHealthReader.read(ask: withHealth)
        let condition = health?.condition ?? MonitorMath.batteryCondition(
            (source["BatteryHealthCondition"] as? String) ?? (source[kIOPSBatteryHealthKey] as? String))

        let reg = smartBatteryProperties()
        let batteryData = reg["BatteryData"] as? [String: Any]
        let design = (reg["DesignCapacity"] as? Int) ?? (batteryData?["DesignCapacity"] as? Int)
        let full = (reg["NominalChargeCapacity"] as? Int) ?? (batteryData?["NominalChargeCapacity"] as? Int)
            ?? (reg["AppleRawMaxCapacity"] as? Int)
        let voltageMV = reg["Voltage"] as? Int
        let amperageMA = (reg["InstantAmperage"] as? NSNumber).map { Int(Int64(truncatingIfNeeded: $0.int64Value)) }
            ?? (reg["Amperage"] as? NSNumber).map { Int(Int64(truncatingIfNeeded: $0.int64Value)) }
        var power: Double?
        if let v = voltageMV, let a = amperageMA, a != 0 { power = Double(v) * Double(a) / 1_000_000 }

        var watts: Int?
        var adapterName: String?
        if onAC, let adapter = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any] {
            watts = adapter[kIOPSPowerAdapterWattsKey] as? Int
            adapterName = (adapter["Name"] as? String)?.trimmingCharacters(in: .whitespaces)
        }

        return BatterySnapshot(
            percent: max(0, min(100, percent)), state: state, minutesRemaining: minutes, condition: condition,
            cycleCount: reg["CycleCount"] as? Int,
            maximumCapacity: health?.maximumCapacity, healthAsked: healthAsked,
            healthPercent: MonitorMath.batteryHealthPercent(fullCharge: full, design: design),
            adapterWatts: watts, adapterName: adapterName,
            voltage: voltageMV.map { Double($0) / 1000 }, powerWatts: power)
    }

    private static func smartBatteryProperties() -> [String: Any] {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return [:] }
        defer { IOObjectRelease(service) }
        var props: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let dict = props?.takeRetainedValue() as? [String: Any] else { return [:] }
        return dict
    }
}

/// The battery's wear as System Settings shows it. No public call gives it, and the battery's own capacities give
/// another figure, so it comes from `system_profiler` (fixed arguments, no shell). Its other text isn't kept.
enum BatteryHealthReader {
    static let arguments = ["-json", "SPPowerDataType"]
    private static let lock = NSLock()
    nonisolated(unsafe) private static var last: (health: BatteryHealth?, until: TimeInterval)?

    /// `asked` is false until macOS was asked once.
    static func read(ask: Bool) -> (health: BatteryHealth?, asked: Bool) {
        lock.lock()
        defer { lock.unlock() }
        let now = WallClock.now
        if let last, !ask || now < last.until { return (last.health, true) }
        guard ask else { return (nil, false) }
        let health = SystemText.run("/usr/sbin/system_profiler", arguments).flatMap(MonitorMath.parseBatteryHealth)
        last = (health, now + (health == nil ? 300 : 3600))
        return (health, true)
    }
}

/// Seconds that also pass while the Mac sleeps, unlike `systemUptime`, so nothing kept from before a sleep looks new.
enum WallClock {
    static var now: TimeInterval { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9 }
}

/// Runs a system tool that prints what it knows and ends: fixed path and arguments, no shell, the C locale.
enum SystemText {
    /// Nil if it fails, or takes longer than `limit` seconds: then it's asked to stop, and a second later made to.
    static func run(_ path: String, _ arguments: [String], limit: TimeInterval = 10) -> Data? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = arguments
        p.environment = ["LC_ALL": "C", "PATH": "/usr/bin:/bin:/usr/sbin"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let ask = DispatchWorkItem { if p.isRunning { p.terminate() } }
        let make = DispatchWorkItem { if p.isRunning { kill(p.processIdentifier, SIGKILL) } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + limit, execute: ask)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + limit + 1, execute: make)
        let start = WallClock.now
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        ask.cancel()
        make.cancel()
        guard WallClock.now - start < limit else { return nil }
        return p.terminationStatus == 0 && p.terminationReason == .exit ? data : nil
    }
}

// MARK: - Network

final class NetworkReader {
    private var previous: (date: Date, inBytes: UInt64, outBytes: UInt64)?
    private var kindCache: [String: (kind: InterfaceKind, name: String?)] = [:]

    func resetBaseline() { previous = nil }

    func read(includeAddresses: Bool) -> NetworkSnapshot {
        let now = Date()
        let counters = Self.counters()
        var down: Double?, up: Double?
        if let p = previous {
            let dt = now.timeIntervalSince(p.date)
            down = MonitorMath.rate(previous: p.inBytes, current: counters.inBytes, seconds: dt)
            up = MonitorMath.rate(previous: p.outBytes, current: counters.outBytes, seconds: dt)
        }
        previous = (now, counters.inBytes, counters.outBytes)

        let primary = Self.primaryInterface()
        var kind = InterfaceKind.none
        var display: String?
        if let primary {
            if let cached = kindCache[primary] {
                (kind, display) = cached
            } else {
                let found = Self.describe(primary)
                kindCache[primary] = found
                (kind, display) = found
            }
        }
        var wifi: WiFiInfo?
        if kind == .wifi, let iface = CWWiFiClient.shared().interface(withName: primary), iface.powerOn() {
            // Only signal figures. Never the network name, which would need Location access.
            let rssi = iface.rssiValue(), noise = iface.noiseMeasurement(), rate = iface.transmitRate()
            wifi = WiFiInfo(rssi: rssi != 0 ? rssi : nil, noise: noise != 0 ? noise : nil,
                            transmitRate: rate > 0 ? rate : nil)
        }
        return NetworkSnapshot(downRate: down, upRate: up, totalIn: counters.inBytes, totalOut: counters.outBytes,
                               primaryInterface: primary, kind: kind, displayName: display,
                               addresses: includeAddresses ? Self.addresses() : [], wifi: wifi)
    }

    /// Only physical "en" interfaces (Wi-Fi, Ethernet, USB/Thunderbolt adapters), so VPN tunnels and
    /// bridges aren't counted twice.
    static func isCounted(_ name: String) -> Bool { name.hasPrefix("en") }

    /// Bytes in and out since startup, from the kernel's own record of each interface (`IFMIB_IFDATA`), as `netstat`
    /// counts them. `NET_RT_IFLIST2` and `getifaddrs` look simpler, but macOS cuts what they give an app to 32 bits:
    /// they start again from 0 every 4 GB.
    static func counters() -> (inBytes: UInt64, outBytes: UInt64) {
        guard let list = if_nameindex() else { return (0, 0) }
        defer { if_freenameindex(list) }
        var inBytes: UInt64 = 0, outBytes: UInt64 = 0
        var next = list
        while next.pointee.if_index != 0, let name = next.pointee.if_name {
            if isCounted(String(cString: name)), let d = data(of: next.pointee.if_index) {
                inBytes &+= d.ifmd_data.ifi_ibytes
                outBytes &+= d.ifmd_data.ifi_obytes
            }
            next += 1
        }
        return (inBytes, outBytes)
    }

    private static func data(of interface: UInt32) -> ifmibdata? {
        var mib = [CTL_NET, PF_LINK, NETLINK_GENERIC, IFMIB_IFDATA, Int32(interface), IFDATA_GENERAL]
        var data = ifmibdata()
        var size = MemoryLayout<ifmibdata>.size
        guard sysctl(&mib, u_int(mib.count), &data, &size, nil, 0) == 0, size == MemoryLayout<ifmibdata>.size else { return nil }
        return data
    }

    static func primaryInterface() -> String? {
        guard let value = SCDynamicStoreCopyValue(nil, "State:/Network/Global/IPv4" as CFString) as? [String: Any] else { return nil }
        return value["PrimaryInterface"] as? String
    }

    static func describe(_ bsdName: String) -> (kind: InterfaceKind, name: String?) {
        guard let all = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] else { return (.other, nil) }
        for iface in all where SCNetworkInterfaceGetBSDName(iface) as String? == bsdName {
            let type = SCNetworkInterfaceGetInterfaceType(iface) as String?
            let name = SCNetworkInterfaceGetLocalizedDisplayName(iface) as String?
            if type == (kSCNetworkInterfaceTypeIEEE80211 as String) { return (.wifi, name) }
            if type == (kSCNetworkInterfaceTypeEthernet as String) { return (.ethernet, name) }
            return (.other, name)
        }
        return (.other, nil)
    }

    /// Local addresses of interfaces that are up, without loopback and IPv6 link-local ones.
    static func addresses() -> [InterfaceAddress] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        var out: [InterfaceAddress] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let p = cursor {
            defer { cursor = p.pointee.ifa_next }
            let flags = Int32(p.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0, let sa = p.pointee.ifa_addr else { continue }
            let family = Int32(sa.pointee.sa_family)
            guard family == AF_INET || family == AF_INET6 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let saLen = socklen_t(sa.pointee.sa_len)
            guard getnameinfo(sa, saLen, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let addr = String(cString: host)
            if family == AF_INET6, addr.lowercased().hasPrefix("fe80") { continue }
            let name = String(cString: p.pointee.ifa_name)
            guard name.hasPrefix("en") || name.hasPrefix("bridge") || name.hasPrefix("utun") else { continue }
            out.append(InterfaceAddress(interface: name, address: addr, isIPv6: family == AF_INET6))
        }
        return out
    }
}

// MARK: - Storage

enum StorageReader {
    private static let keys: [URLResourceKey] = [
        .volumeNameKey, .volumeLocalizedNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey,
        .volumeAvailableCapacityForImportantUsageKey, .volumeIsLocalKey, .volumeIsBrowsableKey,
        .volumeIsInternalKey, .volumeIsRootFileSystemKey, .volumeLocalizedFormatDescriptionKey,
    ]

    /// The startup volume, counted the same way as the main window's disk meter.
    static func startup() -> VolumeInfo? {
        volume(at: URL(fileURLWithPath: "/"))
    }

    /// Mounted local, visible volumes, startup volume first.
    static func localVolumes() -> [VolumeInfo] {
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        let vols = urls.compactMap { url -> VolumeInfo? in
            guard let rv = try? url.resourceValues(forKeys: Set(keys)),
                  rv.volumeIsLocal == true, rv.volumeIsBrowsable != false else { return nil }
            return volume(at: url, values: rv)
        }
        return vols.sorted { ($0.isStartup ? 0 : 1, $0.name) < ($1.isStartup ? 0 : 1, $1.name) }
    }

    /// Free space as the main window counts it: with what macOS clears by itself, and the plain figure on a drive it
    /// keeps no such figure for (exFAT, FAT).
    static func free(total: Int64, important: Int64?, plain: Int?) -> Int64 {
        max(0, min(total, DiskSize.free(important: important, plain: plain)))
    }

    private static func volume(at url: URL, values: URLResourceValues? = nil) -> VolumeInfo? {
        guard let rv = values ?? (try? url.resourceValues(forKeys: Set(keys))),
              let total = rv.volumeTotalCapacity, total > 0 else { return nil }
        let free = free(total: Int64(total), important: rv.volumeAvailableCapacityForImportantUsage, plain: rv.volumeAvailableCapacity)
        return VolumeInfo(name: rv.volumeLocalizedName ?? rv.volumeName ?? url.lastPathComponent,
                          path: url.path, total: Int64(total), free: free,
                          isStartup: rv.volumeIsRootFileSystem == true || url.path == "/",
                          isInternal: rv.volumeIsInternal, format: rv.volumeLocalizedFormatDescription)
    }
}

// MARK: - Processes

enum ProcessReader {
    /// Runs `/bin/ps` with fixed arguments (no shell) in the C locale and parses it.
    static func read() -> [ProcessSample] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/ps")
        // Numbers only. A process name can contain a line break, which could fake a row; names come from
        // the system by process ID instead (`processName`).
        p.arguments = ["-Aeo", "pid=,ppid=,pcpu=,uid="]
        p.environment = ["LC_ALL": "C", "PATH": "/usr/bin:/bin"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return MonitorMath.parseProcessList(String(decoding: data, as: UTF8.self), name: processName)
    }

    /// Adds each process's path and, for this account's processes, its start time, its memory and the energy it used
    /// since `marks` (the previous sample's readings, replaced by this sample's).
    static func addDetails(_ processes: [ProcessSample], marks: inout [Int32: EnergyMark]) -> [ProcessSample] {
        let me = getuid()
        let now = ProcessInfo.processInfo.systemUptime
        var next: [Int32: EnergyMark] = [:]
        let out = processes.map { sample -> ProcessSample in
            var s = sample
            s.path = path(s.pid)
            if s.uid == me, let u = usage(s.pid) {
                let mark = EnergyMark(start: u.start, nanojoules: u.nanojoules, time: now)
                s.startTime = u.start
                s.memory = u.footprint
                s.energyWatts = MonitorMath.watts(previous: marks[s.pid], current: mark)
                next[s.pid] = mark
            }
            return s
        }
        marks = next
        return out
    }

    /// The executable's full path, from the kernel. Nil if the process is gone.
    static func path(_ pid: Int32) -> String? {
        var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 else { return nil }
        return String(cString: buf)
    }

    /// Start time, energy used so far and memory footprint. Only works for this account's processes.
    static func usage(_ pid: Int32) -> (start: UInt64, nanojoules: UInt64, footprint: UInt64)? {
        var info = rusage_info_v6()
        let ok = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
        }
        guard ok == 0 else { return nil }
        return (info.ri_proc_start_abstime, info.ri_energy_nj, info.ri_phys_footprint)
    }

    /// Adds each process's network rates from `reader` (nil until it has two readings).
    static func addNetwork(_ processes: [ProcessSample], from reader: NetworkUsageReader) -> [ProcessSample] {
        let rates = reader.read()
        return processes.map { p in
            var s = p
            if let r = rates[p.pid] { s.netDown = r.down; s.netUp = r.up }
            return s
        }
    }

    /// The memory of every process, or, when the others' wasn't read (`others` is nil), of none: a list of this account's
    /// only would look whole without macOS's own at the top.
    static func withMemory(_ processes: [ProcessSample], _ others: [Int32: OtherMemoryReader.Entry]?) -> [ProcessSample] {
        if let others { return addMemory(processes, from: others) }
        return processes.map { p in
            var s = p
            s.memory = nil
            return s
        }
    }

    /// Fills in the memory of the processes that have none yet: other accounts', which only `others` knows.
    static func addMemory(_ processes: [ProcessSample], from others: [Int32: OtherMemoryReader.Entry]) -> [ProcessSample] {
        processes.map { p in
            guard p.memory == nil, let e = others[p.pid], e.name == p.name else { return p }
            var s = p
            s.memory = e.bytes
            return s
        }
    }

    /// The executable name of `pid`, from the kernel. Nil if the process is gone. The kernel gives the short name only of
    /// this account's processes, and cuts it at 31 characters; for longer ones and the others, macOS's own among them,
    /// it's the last part of the path.
    static func processName(_ pid: Int32) -> String? {
        var buf = [CChar](repeating: 0, count: 256)
        let length = proc_name(pid, &buf, UInt32(buf.count))
        let short = length > 0 ? String(cString: buf) : ""
        if length > 0, length < 31 { return short }
        guard let full = path(pid).map({ ($0 as NSString).lastPathComponent }) else { return length > 0 ? short : nil }
        return full.hasPrefix(short) ? full : short
    }
}

// MARK: - Memory of other accounts' processes

/// macOS tells a process's footprint only to its own account, so for the others (macOS's own services) it comes from
/// `/usr/bin/top` (fixed arguments, no shell). That takes 0.4 s of processor time, so a reading is kept for a while.
/// Not thread-safe: each queue has its own.
final class OtherMemoryReader {
    /// The name goes with it: a process ID may belong to another program by the time the figure is used.
    struct Entry: Equatable { var name: String; var bytes: UInt64 }

    static let arguments = ["-l", "1", "-F", "-R", "-stats", "pid,mem"]
    private let top: () -> Data?
    private var last: (time: TimeInterval, entries: [Int32: Entry]) = (-.infinity, [:])
    private var retry: TimeInterval = -.infinity

    /// `limit` is how many seconds `top` may take.
    init(limit: TimeInterval = 10) {
        top = { SystemText.run("/usr/bin/top", Self.arguments, limit: limit) }
    }

    /// For tests.
    init(top: @escaping () -> Data?) { self.top = top }

    /// Without an answer from `top`, the last one is used until it's twice `maxAge` old, and `top` is asked again after
    /// a minute, or sooner when figures are wanted more often.
    func read(maxAge: TimeInterval, now: TimeInterval = WallClock.now) -> [Int32: Entry] {
        if now - last.time < maxAge || now < retry { return kept(maxAge, now) }
        let sizes = top().map { MonitorMath.parseTopMemory(String(decoding: $0, as: UTF8.self)) } ?? [:]
        guard !sizes.isEmpty else {
            retry = now + min(60, maxAge)
            return kept(maxAge, now)
        }
        var entries: [Int32: Entry] = [:]
        for (pid, bytes) in sizes {
            if let name = ProcessReader.processName(pid) { entries[pid] = Entry(name: name, bytes: bytes) }
        }
        last = (now, entries)
        return entries
    }

    private func kept(_ maxAge: TimeInterval, _ now: TimeInterval) -> [Int32: Entry] {
        now - last.time < maxAge * 2 ? last.entries : [:]
    }
}

// MARK: - Network by process

/// Reads each process's Wi-Fi and wired traffic with `/usr/bin/nettop` (fixed arguments, no shell, about 12 ms)
/// and turns two readings into rates. Not thread-safe: used on the sampling queue only.
final class NetworkUsageReader {
    private var previous: (time: TimeInterval, counters: [Int32: NetCounters], names: [Int32: String])?

    func reset() { previous = nil }

    /// Bytes a second for each process since the last call; empty on the first call or if `nettop` fails.
    func read() -> [Int32: (down: Double, up: Double)] {
        let now = ProcessInfo.processInfo.systemUptime
        guard let text = Self.run(), let counters = MonitorMath.parseNettop(text, name: ProcessReader.processName) else {
            previous = nil
            return [:]
        }
        var names: [Int32: String] = [:]
        for pid in counters.keys { names[pid] = ProcessReader.processName(pid) }
        defer { previous = (now, counters, names) }
        guard let prev = previous else { return [:] }
        let dt = now - prev.time
        var out: [Int32: (down: Double, up: Double)] = [:]
        for (pid, c) in counters {
            // A process ID now used by another program starts from nothing.
            guard let p = prev.counters[pid], prev.names[pid] == names[pid] else { continue }
            out[pid] = (MonitorMath.netRate(previous: p.bytesIn, current: c.bytesIn, seconds: dt),
                        MonitorMath.netRate(previous: p.bytesOut, current: c.bytesOut, seconds: dt))
        }
        return out
    }

    /// `-n` skips name lookups (which take seconds); `-t external` leaves out traffic inside this Mac.
    static let arguments = ["-P", "-L", "1", "-n", "-x", "-t", "external", "-J", "bytes_in,bytes_out"]

    private static func run() -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/nettop")
        p.arguments = arguments
        p.environment = ["LC_ALL": "C", "PATH": "/usr/bin:/bin"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}
