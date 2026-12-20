import AppKit
import Darwin
import IOKit
import IOKit.ps
import Network
import SwiftUI

// MARK: - Veri türleri

struct BatteryInfo: Equatable {
    var percent: Int
    var charging: Bool
    var pluggedIn: Bool
    var minutesLeft: Int?      // boşalana ya da dolana kadar
    var cycles: Int?
    var health: Int?           // tasarım kapasitesine göre %
    var temperature: Double?   // °C
    var adapterWatts: Int?     // takılı adaptörün gücü
    var drawWatts: Double?     // pilden çekilen güç (boşalırken)
}

/// Tek bir süreç (ps ve libproc'tan).
struct ProcInfo: Equatable {
    let pid: Int32
    let ppid: Int32
    let uid: uid_t
    let cpu: Double
    let memory: Int64
    let path: String
    var power: Double?         // enerji etkisi puanı; yalnızca kullanıcının kendi süreçleri için ölçülebilir
    var name: String { (path as NSString).lastPathComponent }
}

/// Tabloda bir satır: bir uygulama ve yardımcı süreçleri ya da tek bir süreç.
struct ProcGroup: Identifiable, Equatable {
    let id: String             // uygulama paket yolu ya da "pid:123"
    let name: String
    let detail: String?        // görünen addan farklıysa çalıştırılabilir dosya adı ya da süreç sayısı
    let appPath: String?
    let pid: Int32             // ana süreç
    let members: [ProcInfo]
    let cpu: Double
    let memory: Int64
    let power: Double?
    var executablePath: String { members.first { $0.pid == pid }?.path ?? members.first?.path ?? "" }
}

struct SystemSnapshot: Equatable {
    var cpu: Double = 0                 // 0…1
    var cores: [Double] = []            // çekirdek başına 0…1
    var load: Double = 0
    var gpu: Double?                    // 0…1
    var cpuTemp: Double?
    var socTemp: Double?
    var memUsed: Int64 = 0
    var memTotal: Int64 = Int64(ProcessInfo.processInfo.physicalMemory)
    var memApp: Int64 = 0
    var memWired: Int64 = 0
    var memCompressed: Int64 = 0
    var pressure: Int = 1               // 1 normal, 2 uyarı, 4 kritik
    var swapUsed: Int64 = 0
    var diskTotal: Int64 = 0
    var diskFree: Int64 = 0
    var diskRead: Double = 0            // bayt/sn
    var diskWrite: Double = 0
    var netDown: Double = 0             // bayt/sn
    var netUp: Double = 0
    var battery: BatteryInfo?
    var thermal: ProcessInfo.ThermalState = .nominal
    var uptime: TimeInterval = 0
    var processCount = 0
    var groups: [ProcGroup] = []
    var procs: [Int32: ProcInfo] = [:]
}

// MARK: - Sıcaklık sensörleri (Apple silicon)

@_silgen_name("IOHIDEventSystemClientCreate")
private func IOHIDEventSystemClientCreate(_ allocator: CFAllocator?) -> Unmanaged<AnyObject>?
@_silgen_name("IOHIDEventSystemClientSetMatching")
private func IOHIDEventSystemClientSetMatching(_ client: AnyObject, _ matching: CFDictionary) -> Int32
@_silgen_name("IOHIDEventSystemClientCopyServices")
private func IOHIDEventSystemClientCopyServices(_ client: AnyObject) -> Unmanaged<CFArray>?
@_silgen_name("IOHIDServiceClientCopyProperty")
private func IOHIDServiceClientCopyProperty(_ service: AnyObject, _ key: CFString) -> Unmanaged<AnyObject>?
@_silgen_name("IOHIDServiceClientCopyEvent")
private func IOHIDServiceClientCopyEvent(_ service: AnyObject, _ type: Int64, _ options: Int32, _ timestamp: Int64) -> Unmanaged<AnyObject>?
@_silgen_name("IOHIDEventGetFloatValue")
private func IOHIDEventGetFloatValue(_ event: AnyObject, _ field: Int32) -> Double

/// Apple silicon sıcaklık sensörlerini HID olay sistemi üzerinden okur. Intel Mac'lerde boş döner.
final class TemperatureReader {
    private var services: [(name: String, service: AnyObject)] = []
    private var client: AnyObject?   // sensörler istemci yaşadığı sürece okunabilir

    init() {
        guard let client = IOHIDEventSystemClientCreate(kCFAllocatorDefault)?.takeRetainedValue() else { return }
        self.client = client
        // Sayfa 0xff00, kullanım 5: sıcaklık sensörleri
        _ = IOHIDEventSystemClientSetMatching(client, ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary)
        guard let list = IOHIDEventSystemClientCopyServices(client)?.takeRetainedValue() as? [AnyObject] else { return }
        services = list.compactMap { s in
            guard let name = IOHIDServiceClientCopyProperty(s, "Product" as CFString)?.takeRetainedValue() as? String
            else { return nil }
            return (name, s)
        }
    }

    /// (işlemci, SoC) ortalama sıcaklıkları.
    func read() -> (cpu: Double?, soc: Double?) {
        var die: [Double] = [], cluster: [Double] = [], soc: [Double] = []
        for (name, s) in services {
            guard let e = IOHIDServiceClientCopyEvent(s, 15, 0, 0)?.takeRetainedValue() else { continue }
            let v = IOHIDEventGetFloatValue(e, 15 << 16)
            guard v > 5, v < 130 else { continue }
            if name.hasPrefix("PMU tdie") || name.hasPrefix("PMU2 tdie") { die.append(v) }
            else if name.hasPrefix("pACC") || name.hasPrefix("eACC") { cluster.append(v) }
            else if name.hasPrefix("SOC") { soc.append(v) }
        }
        func avg(_ a: [Double]) -> Double? { a.isEmpty ? nil : a.reduce(0, +) / Double(a.count) }
        return (avg(die) ?? avg(cluster), avg(soc))
    }
}

// MARK: - Örnekleyici

/// Sistem göstergelerini okur. Fark gerektiren değerler (CPU, ağ, disk, enerji) için önceki örneği tutar.
/// Yalnızca kendi arka plan kuyruğunda kullanılır.
final class SystemSampler: @unchecked Sendable {
    private var lastTicks: [[UInt64]]?
    private var lastNet: (UInt64, UInt64)?
    private var lastDisk: (UInt64, UInt64)?
    private var lastUsage: [Int32: (cpuTime: UInt64, wakeups: UInt64)] = [:]
    private let timebase: Double = {
        var tb = mach_timebase_info()
        mach_timebase_info(&tb)
        return Double(tb.numer) / Double(tb.denom)
    }()
    private var lastTime: Date?
    private lazy var temps = TemperatureReader()
    private var appNames: [String: String] = [:]

    func sample() -> SystemSnapshot {
        var s = SystemSnapshot()
        let now = Date()
        let dt = lastTime.map { now.timeIntervalSince($0) } ?? 0
        lastTime = now

        // CPU: çekirdek başına tık farkları
        let ticks = Self.cpuTicks()
        if let prev = lastTicks, prev.count == ticks.count {
            var busyAll = 0.0, totalAll = 0.0
            for (c, p) in zip(ticks, prev) {
                let busy = Double((c[0] &- p[0]) &+ (c[1] &- p[1]) &+ (c[2] &- p[2]))
                let total = busy + Double(c[3] &- p[3])
                s.cores.append(total > 0 ? busy / total : 0)
                busyAll += busy
                totalAll += total
            }
            s.cpu = totalAll > 0 ? busyAll / totalAll : 0
        }
        lastTicks = ticks
        var loads = [Double](repeating: 0, count: 3)
        if getloadavg(&loads, 3) > 0 { s.load = loads[0] }
        s.gpu = Self.gpuUtilization()
        (s.cpuTemp, s.socTemp) = temps.read()

        // Bellek
        var vm = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        if kr == KERN_SUCCESS {
            let page = Int64(vm_kernel_page_size)
            s.memApp = Int64(vm.internal_page_count &- vm.purgeable_count) * page
            s.memWired = Int64(vm.wire_count) * page
            s.memCompressed = Int64(vm.compressor_page_count) * page
            s.memUsed = min(s.memTotal, s.memApp + s.memWired + s.memCompressed)
        }
        s.pressure = Int(Self.sysctlInt("kern.memorystatus_vm_pressure_level") ?? 1)
        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 { s.swapUsed = Int64(swap.xsu_used) }

        // Disk alanı ve okuma/yazma hızı
        if let v = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeTotalCapacityKey,
                                                                        .volumeAvailableCapacityForImportantUsageKey]) {
            s.diskTotal = Int64(v.volumeTotalCapacity ?? 0)
            s.diskFree = v.volumeAvailableCapacityForImportantUsage ?? 0
        }
        let disk = Self.diskBytes()
        if let p = lastDisk, dt > 0 {
            s.diskRead = Double(disk.0 &- p.0) / dt
            s.diskWrite = Double(disk.1 &- p.1) / dt
        }
        lastDisk = disk

        // Ağ
        let net = Self.networkBytes()
        if let p = lastNet, dt > 0, net.0 >= p.0, net.1 >= p.1 {
            s.netDown = Double(net.0 - p.0) / dt
            s.netUp = Double(net.1 - p.1) / dt
        }
        lastNet = net

        s.battery = Self.battery()
        s.thermal = ProcessInfo.processInfo.thermalState
        s.uptime = Self.uptime()

        // Süreçler
        let procs = processes(dt: dt)
        s.processCount = procs.count
        s.procs = Dictionary(procs.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        s.groups = group(procs)
        return s
    }

    // MARK: İşlemci ve GPU

    /// Her çekirdek için [user, system, nice, idle] tıkları.
    static func cpuTicks() -> [[UInt64]] {
        var cpuCount: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &cpuCount, &info, &infoCount) == KERN_SUCCESS,
              let info else { return [] }
        var out: [[UInt64]] = []
        for i in 0..<Int(cpuCount) {
            let b = Int(CPU_STATE_MAX) * i
            out.append([Int(CPU_STATE_USER), Int(CPU_STATE_SYSTEM), Int(CPU_STATE_NICE), Int(CPU_STATE_IDLE)]
                .map { UInt64(UInt32(bitPattern: info[b + $0])) })
        }
        vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info),
                      vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride))
        return out
    }

    static func registryValue(_ className: String, _ key: String) -> Any? {
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(className), &iter) == KERN_SUCCESS
        else { return nil }
        defer { IOObjectRelease(iter) }
        var entry = IOIteratorNext(iter)
        while entry != 0 {
            let value = IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            IOObjectRelease(entry)
            if let value { return value }
            entry = IOIteratorNext(iter)
        }
        return nil
    }

    static func gpuUtilization() -> Double? {
        guard let stats = registryValue("IOAccelerator", "PerformanceStatistics") as? [String: Any],
              let v = (stats["Device Utilization %"] as? NSNumber)?.doubleValue else { return nil }
        return v / 100
    }

    static let gpuCores: Int? = (registryValue("IOAccelerator", "gpu-core-count") as? NSNumber)?.intValue

    // MARK: Sistem bilgileri

    static func sysctlInt(_ name: String) -> Int64? {
        var v: Int64 = 0
        var size = MemoryLayout<Int64>.size
        guard sysctlbyname(name, &v, &size, nil, 0) == 0 else { return nil }
        return size == 4 ? Int64(Int32(truncatingIfNeeded: v)) : v
    }

    static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
        return String(cString: buf)
    }

    static func uptime() -> TimeInterval {
        var tv = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &tv, &size, nil, 0) == 0 else { return ProcessInfo.processInfo.systemUptime }
        return Date().timeIntervalSince1970 - (Double(tv.tv_sec) + Double(tv.tv_usec) / 1_000_000)
    }

    /// Fiziksel ağ arayüzlerinin (lo0 hariç) toplam gelen/giden baytları.
    static func networkBytes() -> (UInt64, UInt64) {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return (0, 0) }
        defer { freeifaddrs(head) }
        var down: UInt64 = 0, up: UInt64 = 0
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let a = p {
            defer { p = a.pointee.ifa_next }
            guard let addr = a.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_LINK),
                  let data = a.pointee.ifa_data else { continue }
            let name = String(cString: a.pointee.ifa_name)
            if name.hasPrefix("lo") || name.hasPrefix("utun") || name.hasPrefix("awdl") || name.hasPrefix("llw") { continue }
            let d = data.assumingMemoryBound(to: if_data.self).pointee
            down += UInt64(d.ifi_ibytes)
            up += UInt64(d.ifi_obytes)
        }
        return (down, up)
    }

    /// Tüm blok aygıtlarının toplam okunan/yazılan baytları.
    static func diskBytes() -> (UInt64, UInt64) {
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iter) == KERN_SUCCESS
        else { return (0, 0) }
        defer { IOObjectRelease(iter) }
        var r: UInt64 = 0, w: UInt64 = 0
        var entry = IOIteratorNext(iter)
        while entry != 0 {
            if let stats = IORegistryEntryCreateCFProperty(entry, "Statistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any] {
                r += (stats["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0
                w += (stats["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0
            }
            IOObjectRelease(entry)
            entry = IOIteratorNext(iter)
        }
        return (r, w)
    }

    static func battery() -> BatteryInfo? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any],
                  (d[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType else { continue }
            let cur = d[kIOPSCurrentCapacityKey] as? Int ?? 0
            let max = d[kIOPSMaxCapacityKey] as? Int ?? 100
            let charging = d[kIOPSIsChargingKey] as? Bool ?? false
            let plugged = (d[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
            var minutes: Int?
            if let t = d[charging ? kIOPSTimeToFullChargeKey : kIOPSTimeToEmptyKey] as? Int, t > 0 { minutes = t }
            var info = BatteryInfo(percent: max > 0 ? cur * 100 / max : cur, charging: charging, pluggedIn: plugged,
                                   minutesLeft: minutes)
            // Döngü sayısı, sağlık, sıcaklık ve güç: AppleSmartBattery
            let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
            if service != 0 {
                defer { IOObjectRelease(service) }
                func prop(_ k: String) -> Any? {
                    IORegistryEntryCreateCFProperty(service, k as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
                }
                func int(_ k: String) -> Int? { (prop(k) as? NSNumber)?.intValue }
                info.cycles = int("CycleCount")
                if let raw = int("AppleRawMaxCapacity") ?? int("NominalChargeCapacity"), let design = int("DesignCapacity"),
                   design > 0 {
                    info.health = min(100, raw * 100 / design)
                }
                if let t = int("Temperature") { info.temperature = Double(t) / 100 }
                if plugged, let w = (prop("AdapterDetails") as? [String: Any])?["Watts"] as? NSNumber, w.intValue > 0 {
                    info.adapterWatts = w.intValue
                }
                if let amp = int("InstantAmperage") ?? int("Amperage"), let volt = int("Voltage") {
                    let a = Int64(truncatingIfNeeded: amp)  // işaretli değer, boşalırken negatif
                    if a < 0 { info.drawWatts = Double(-a) * Double(volt) / 1_000_000 }
                }
            }
            return info
        }
        return nil
    }

    // MARK: Süreçler

    /// Tüm süreçler. ps her kullanıcının süreçlerini görebilir; güç ve gerçek bellek ayak izi
    /// yalnızca kullanıcının kendi süreçleri için libproc'tan okunur.
    private func processes(dt: TimeInterval) -> [ProcInfo] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/ps")
        p.arguments = ["-Axo", "pid=,ppid=,uid=,pcpu=,rss=,comm="]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()

        let me = getuid()
        var usage: [Int32: (cpuTime: UInt64, wakeups: UInt64)] = [:]
        var out: [ProcInfo] = []
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let f = line.split(separator: " ", maxSplits: 5, omittingEmptySubsequences: true)
            guard f.count == 6, let pid = Int32(f[0]), let ppid = Int32(f[1]), let uid = UInt32(f[2]),
                  var cpu = Double(f[3]), let rss = Int64(f[4]), pid > 0 else { continue }
            var path = String(f[5])
            var memory = rss * 1024
            var power: Double?
            if uid == me {
                var ri = rusage_info_v6()
                let r = withUnsafeMutablePointer(to: &ri) {
                    $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
                }
                if r == 0 {
                    memory = Int64(ri.ri_phys_footprint)
                    let now = (cpuTime: ri.ri_user_time + ri.ri_system_time,
                               wakeups: ri.ri_interrupt_wkups + ri.ri_pkg_idle_wkups)
                    usage[pid] = now
                    if let prev = lastUsage[pid], dt > 0, now.cpuTime >= prev.cpuTime, now.wakeups >= prev.wakeups {
                        // Anlık CPU yüzdesi (ps'nin yavaş azalan ortalaması yerine)
                        cpu = Double(now.cpuTime - prev.cpuTime) * timebase / 1e9 / dt * 100
                        // Enerji etkisi: işlemci kullanımı + uyandırma başına küçük bir maliyet
                        power = cpu + Double(now.wakeups - prev.wakeups) / dt * 0.05
                    }
                }
                // ps kısaltılmış ad verebilir; tam yolu libproc'tan al.
                var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
                if proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 { path = String(cString: buf) }
            }
            out.append(ProcInfo(pid: pid, ppid: ppid, uid: uid, cpu: cpu, memory: memory, path: path, power: power))
        }
        lastUsage = usage
        return out
    }

    /// Bir uygulama paketinin içindeki süreçleri (yardımcılar dahil) en dıştaki .app altında birleştirir.
    private func group(_ procs: [ProcInfo]) -> [ProcGroup] {
        var byApp: [String: [ProcInfo]] = [:]
        var singles: [ProcInfo] = []
        for p in procs {
            if let r = p.path.range(of: ".app/") {
                byApp[String(p.path[..<r.lowerBound]) + ".app", default: []].append(p)
            } else {
                singles.append(p)
            }
        }
        var groups: [ProcGroup] = []
        for (app, members) in byApp {
            let name = appName(app)
            let mainExec = app + "/Contents/MacOS/"
            let main = members.filter { $0.path.hasPrefix(mainExec) && !$0.path.dropFirst(mainExec.count).contains("/") }
                .min { $0.pid < $1.pid } ?? members.min { $0.pid < $1.pid }!
            let detail: String?
            if members.count > 1 {
                detail = L("%ld süreç", members.count)
            } else {
                detail = main.name.caseInsensitiveCompare(name) == .orderedSame ? nil : main.name
            }
            groups.append(makeGroup(id: app, name: name, detail: detail, appPath: app, main: main.pid, members: members))
        }
        for p in singles {
            groups.append(makeGroup(id: "pid:\(p.pid)", name: p.name, detail: nil, appPath: nil, main: p.pid, members: [p]))
        }
        return groups
    }

    private func makeGroup(id: String, name: String, detail: String?, appPath: String?, main: Int32,
                           members: [ProcInfo]) -> ProcGroup {
        let powers = members.compactMap(\.power)
        return ProcGroup(id: id, name: name, detail: detail, appPath: appPath, pid: main, members: members,
                         cpu: members.reduce(0) { $0 + $1.cpu }, memory: members.reduce(0) { $0 + $1.memory },
                         power: powers.isEmpty ? nil : powers.reduce(0, +))
    }

    private func appName(_ path: String) -> String {
        if let n = appNames[path] { return n }
        let n = (FileManager.default.displayName(atPath: path) as NSString).deletingPathExtension
        appNames[path] = n
        return n
    }
}

// MARK: - Model

struct HealthFactor: Identifiable {
    let text: String
    let penalty: Int
    var id: String { text }
}

enum ProcSort: String {
    case name, memory, cpu, power, pid
}

@MainActor
final class StatusModel: ObservableObject {
    @Published var snap = SystemSnapshot()
    @Published var cpuHistory: [Double] = []
    @Published var gpuHistory: [Double] = []
    @Published var memHistory: [Double] = []
    @Published var downHistory: [Double] = []
    @Published var upHistory: [Double] = []
    @Published var tempHistory: [Double] = []
    @Published var ready = false
    @Published var interface = ""
    @Published var sort: ProcSort = .memory
    @Published var ascending = false
    @Published var search = ""
    @Published var pinned: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "pinnedProcesses") ?? [])
    @Published var message: String?

    let chip: String
    let coreInfo: String
    private let sampler = SystemSampler()
    private let queue = DispatchQueue(label: "supurmac.status", qos: .utility)
    private var timer: Timer?
    private var cpuHighStreak = 0
    private let pathMonitor = NWPathMonitor()
    nonisolated static let historyLength = 60
    static let tempHistoryLength = 150   // 2 sn aralıkla 5 dakika

    init() {
        let brand = SystemSampler.sysctlString("machdep.cpu.brand_string") ?? "Mac"
        chip = brand.hasPrefix("Apple ") ? String(brand.dropFirst(6)) : brand
        let p = SystemSampler.sysctlInt("hw.perflevel0.logicalcpu"), e = SystemSampler.sysctlInt("hw.perflevel1.logicalcpu")
        let total = ProcessInfo.processInfo.activeProcessorCount
        if let p, let e, e > 0 {
            coreInfo = L("%ld çekirdek (%ldP + %ldE)", total, Int(p), Int(e))
        } else {
            coreInfo = L("%ld çekirdek", total)
        }
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let name: String
            if path.status != .satisfied { name = L("Bağlantı yok") }
            else if path.usesInterfaceType(.wifi) { name = "Wi-Fi" }
            else if path.usesInterfaceType(.wiredEthernet) { name = "Ethernet" }
            else if path.usesInterfaceType(.cellular) { name = L("Hücresel") }
            else { name = L("Diğer") }
            Task { @MainActor in self?.interface = name }
        }
        pathMonitor.start(queue: DispatchQueue(label: "supurmac.path"))
    }

    func start() {
        guard timer == nil else { return }
        tick()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func refreshNow() { tick() }

    private func tick() {
        let sampler = self.sampler
        queue.async {
            let s = sampler.sample()
            Task { @MainActor [weak self] in self?.apply(s) }
        }
    }

    private func apply(_ s: SystemSnapshot) {
        snap = s
        ready = true
        cpuHighStreak = s.cpu > 0.8 ? cpuHighStreak + 1 : 0
        func push(_ arr: inout [Double], _ v: Double, _ limit: Int = StatusModel.historyLength) {
            arr.append(v)
            if arr.count > limit { arr.removeFirst(arr.count - limit) }
        }
        push(&cpuHistory, s.cpu)
        push(&gpuHistory, s.gpu ?? 0)
        push(&memHistory, s.memTotal > 0 ? Double(s.memUsed) / Double(s.memTotal) : 0)
        push(&downHistory, s.netDown)
        push(&upHistory, s.netUp)
        if let t = s.cpuTemp { push(&tempHistory, t, Self.tempHistoryLength) }
    }

    var tempPeak: Double? { tempHistory.max() }

    /// Tablo satırları: sabitlenenler üstte, sonra seçili sıralama.
    var rows: [ProcGroup] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        let filtered = q.isEmpty ? snap.groups : snap.groups.filter {
            $0.name.lowercased().contains(q) || String($0.pid).hasPrefix(q)
                || $0.members.contains { $0.name.lowercased().contains(q) }
        }
        let sorted = filtered.sorted { a, b in
            let r: Bool
            switch sort {
            case .name: r = a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
            case .memory: r = a.memory < b.memory
            case .cpu: r = a.cpu < b.cpu
            case .power: r = (a.power ?? -1) < (b.power ?? -1)
            case .pid: r = a.pid < b.pid
            }
            return ascending ? r : !r
        }
        return sorted.filter { pinned.contains($0.id) } + sorted.filter { !pinned.contains($0.id) }
    }

    func setSort(_ s: ProcSort) {
        if sort == s { ascending.toggle() } else { sort = s; ascending = (s == .name) }
    }

    func togglePin(_ g: ProcGroup) {
        if pinned.contains(g.id) { pinned.remove(g.id) } else { pinned.insert(g.id) }
        UserDefaults.standard.set(Array(pinned), forKey: "pinnedProcesses")
    }

    /// En çok enerji (yoksa işlemci) kullanan satır.
    var topDrain: ProcGroup? {
        let me = getpid()
        return snap.groups.filter { g in !g.members.contains { $0.pid == me } }
            .max { ($0.power ?? $0.cpu) < ($1.power ?? $1.cpu) }
    }

    // MARK: Süreç sonlandırma

    static let protectedNames: Set<String> = ["kernel_task", "launchd", "WindowServer", "loginwindow", "logd",
                                              "opendirectoryd", "securityd", "coreservicesd", "SupurMac"]

    func isProtected(_ g: ProcGroup) -> Bool {
        g.pid <= 1 || g.pid == getpid() || g.members.contains { Self.protectedNames.contains($0.name) }
    }

    func terminate(_ g: ProcGroup, force: Bool) {
        guard !isProtected(g) else {
            flash(L("Sistem süreci, sonlandırılamaz"))
            return
        }
        var failed = false
        var denied: [Int32] = []
        func send(_ pid: Int32, _ sig: Int32) {
            guard kill(pid, sig) != 0 else { return }
            if errno == EPERM { denied.append(pid) } else if errno != ESRCH { failed = true }
        }
        if let app = NSRunningApplication(processIdentifier: g.pid), app.bundleURL != nil {
            if force {
                if !app.forceTerminate() { send(g.pid, SIGKILL) }
                // Uygulamadan bağımsız kalan yardımcıları da kapat.
                for m in g.members where m.pid != g.pid { send(m.pid, SIGKILL) }
            } else if !app.terminate() {
                send(g.pid, SIGTERM)
            }
        } else {
            for m in g.members { send(m.pid, force ? SIGKILL : SIGTERM) }
        }
        let done = force ? L("%@ zorla kapatıldı", g.name) : L("%@ kapatılması istendi", g.name)
        guard !denied.isEmpty else {
            flash(failed ? L("%@ sonlandırılamadı", g.name) : done)
            if !force && !failed { checkStillRunning(g) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.refreshNow() }
            return
        }
        // Başka kullanıcıya (root) ait: yönetici yardımcısıyla ya da tek seferlik parola sorusuyla.
        let name = g.name
        flash(L("Yönetici izniyle sonlandırılıyor…"))
        Task {
            let error: String? = await Task.detached(priority: .userInitiated) {
                if HelperTool.isInstalled {
                    for pid in denied {
                        let r = HelperTool.run(["terminate", String(pid), force ? "KILL" : "TERM"])
                        if r.ok || r.error.contains("not found") { continue }
                        if r.error.contains("protected") { return L("Sistem süreci, sonlandırılamaz") }
                        return r.error.isEmpty ? L("Çalıştırılamadı") : r.error
                    }
                    return nil
                }
                return HelperTool.killWithPrompt(denied, force: force, name: name)
            }.value
            flash(error.map { L("%@ sonlandırılamadı: %@", name, $0) } ?? done)
            if error == nil && !force { checkStillRunning(g) }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            refreshNow()
        }
    }

    /// Bazı süreçler (ör. mdworker_shared) kapatma isteğini yok sayar; bunu kullanıcıya söyle.
    private func checkStillRunning(_ g: ProcGroup) {
        let pids = g.members.map(\.pid)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            let alive = pids.contains { kill($0, 0) == 0 || errno == EPERM }
            if alive { self?.flash(L("%@ kapatma isteğini yok saydı; Zorla Çık'ı deneyin", g.name)) }
        }
    }

    func flash(_ text: String) {
        message = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            if self?.message == text { self?.message = nil }
        }
    }

    /// 100 üzerinden basit sağlık puanı ve puanı düşüren etkenler.
    var health: (score: Int, factors: [HealthFactor]) {
        var f: [HealthFactor] = []
        if cpuHighStreak >= 5 { f.append(.init(text: L("İşlemci yükü yüksek"), penalty: 15)) }
        if snap.pressure >= 4 { f.append(.init(text: L("Bellek baskısı kritik"), penalty: 30)) }
        else if snap.pressure >= 2 { f.append(.init(text: L("Bellek baskısı yüksek"), penalty: 15)) }
        if snap.diskTotal > 0 {
            let ratio = Double(snap.diskFree) / Double(snap.diskTotal)
            if ratio < 0.1 { f.append(.init(text: L("Disk alanı çok az: %@ boş", formatBytes(snap.diskFree)), penalty: 20)) }
            else if ratio < 0.2 { f.append(.init(text: L("Disk alanı azalıyor: %@ boş", formatBytes(snap.diskFree)), penalty: 10)) }
        }
        switch snap.thermal {
        case .critical: f.append(.init(text: L("Mac çok ısındı"), penalty: 25))
        case .serious: f.append(.init(text: L("Mac ısınıyor"), penalty: 15))
        case .fair: f.append(.init(text: L("Mac biraz ılık"), penalty: 5))
        default: break
        }
        if snap.uptime > 14 * 86_400 { f.append(.init(text: L("Uzun süredir yeniden başlatılmadı"), penalty: 5)) }
        if let h = snap.battery?.health, h < 80 { f.append(.init(text: L("Pil sağlığı düşük (%@)", pct(h)), penalty: 10)) }
        return (max(0, 100 - f.reduce(0) { $0 + $1.penalty }), f.sorted { $0.penalty > $1.penalty })
    }
}

// MARK: - Görünüm

struct TerminateRequest: Identifiable {
    let group: ProcGroup
    let force: Bool
    var id: String { group.id + (force ? "!" : "") }
}

struct StatusView: View {
    @ObservedObject var model: StatusModel
    @State private var explain: ProcGroup?
    @State private var confirm: TerminateRequest?

    private let columns = [GridItem(.adaptive(minimum: 160, maximum: .infinity), spacing: 12)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                LazyVGrid(columns: columns, spacing: 12) {
                    healthCard
                    cpuCard
                    gpuCard
                    memoryCard
                    if let b = model.snap.battery { batteryCard(b) }
                    diskCard
                    networkCard
                    thermalCard
                }
                ProcessTable(model: model, explain: $explain, confirm: $confirm)
            }
            .padding(16)
        }
        .navigationTitle(L("Durum"))
        .onAppear { model.start() }
        .onDisappear { model.stop() }
        .sheet(item: $explain) { g in
            ProcessExplainView(group: g, model: model, confirm: $confirm) { explain = nil }
        }
        .confirmationDialog(confirmTitle, isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }),
                            titleVisibility: .visible, presenting: confirm) { c in
            Button(c.force ? L("Zorla Çık") : L("Sonlandır"), role: .destructive) {
                model.terminate(c.group, force: c.force)
                confirm = nil
            }
            Button(L("Vazgeç"), role: .cancel) { confirm = nil }
        } message: { c in
            Text(c.force ? L("Süreç hemen kapatılır. Kaydedilmemiş çalışmalar kaybolur.")
                         : L("Sürecin kapanması istenir. Kaydedilmemiş çalışmalar kaybolabilir."))
        }
    }

    private var confirmTitle: String {
        guard let c = confirm else { return "" }
        return c.force ? L("%@ zorla kapatılsın mı?", c.group.name) : L("%@ sonlandırılsın mı?", c.group.name)
    }

    // MARK: Kartlar

    private var healthCard: some View {
        let h = model.health
        let color: Color = h.score >= 90 ? .green : h.score >= 75 ? .teal : h.score >= 55 ? .orange : .red
        let label = h.score >= 90 ? L("Mükemmel") : h.score >= 75 ? L("İyi") : h.score >= 55 ? L("Orta") : L("İlgi gerekiyor")
        return StatCard(icon: "heart.text.square", title: L("Sağlık"), badge: model.chip, tint: color) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 6) {
                    BigValue(value: model.ready ? "\(h.score)" : "–", unit: label)
                    Text(h.factors.first?.text ?? L("Şu anki değerler normal"))
                        .font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 4)
                ZStack {
                    Circle().stroke(color.opacity(0.18), lineWidth: 8)
                    Circle().trim(from: 0, to: model.ready ? CGFloat(h.score) / 100 : 0)
                        .stroke(color, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.easeOut(duration: 0.6), value: h.score)
                    Image(systemName: h.factors.isEmpty ? "checkmark" : "exclamationmark")
                        .font(.system(size: 18, weight: .bold)).foregroundStyle(color)
                }
                .frame(width: 46, height: 46)
            }
        } footer: {
            Text(L("Açık kalma süresi: %@", statusDuration(model.snap.uptime)))
        }
    }

    private var cpuCard: some View {
        let s = model.snap
        return StatCard(icon: "cpu", title: L("İşlemci"), badge: s.cpuTemp.map(temp), tint: .blue) {
            BigValue(value: number(s.cpu * 100), unit: "%")
            CoreBars(values: s.cores)
        } footer: {
            Text("\(loadWord(s.cpu)) · \(model.coreInfo)")
        }
    }

    private var gpuCard: some View {
        let s = model.snap
        return StatCard(icon: "square.stack.3d.up", title: L("GPU"),
                        badge: SystemSampler.gpuCores.map { L("%ld çekirdek", $0) }, tint: .mint) {
            BigValue(value: s.gpu.map { number($0 * 100) } ?? "–", unit: "%")
            Sparkline(values: model.gpuHistory, maxValue: 1, color: .mint)
        } footer: {
            Text(s.gpu.map(loadWord) ?? L("Ölçülemiyor"))
        }
    }

    private var memoryCard: some View {
        let s = model.snap
        let pressure = s.pressure >= 4 ? L("Baskı kritik") : s.pressure >= 2 ? L("Baskı yüksek") : L("Baskı normal")
        let tint: Color = s.pressure >= 4 ? .red : s.pressure >= 2 ? .orange : .purple
        let used = s.memTotal > 0 ? Double(s.memUsed) / Double(s.memTotal) : 0
        return StatCard(icon: "memorychip", title: L("Bellek"), badge: pressure, badgeTint: s.pressure >= 2 ? tint : nil,
                        tint: tint) {
            BigValue(value: model.ready ? number(used * 100) : "–", unit: "%")
            Sparkline(values: model.memHistory, maxValue: 1, color: tint)
                .help(L("Uygulama %@ · Sabit %@ · Sıkıştırılmış %@", formatBytes(s.memApp), formatBytes(s.memWired),
                        formatBytes(s.memCompressed)))
        } footer: {
            Text("\(formatBytes(s.memUsed)) / \(formatBytes(s.memTotal)) · " + L("%@ takas", formatBytes(s.swapUsed)))
        }
    }

    private func batteryCard(_ b: BatteryInfo) -> some View {
        let tint: Color = b.percent <= 15 ? .red : b.percent <= 30 ? .orange : .green
        var state = b.charging ? L("Şarj oluyor") : b.pluggedIn ? (b.percent >= 95 ? L("Dolu") : L("Prize takılı")) : L("Pilde")
        if let m = b.minutesLeft {
            let d = statusDuration(Double(m) * 60)
            state += " · " + (b.charging ? L("%@ sonra dolu", d) : L("%@ kaldı", d))
        }
        var power: String?
        if let w = b.adapterWatts { power = "⚡\(w)W" } else if let d = b.drawWatts { power = String(format: "−%.1fW", d) }
        var extra: [String] = []
        if let c = b.cycles { extra.append(L("%ld döngü", c)) }
        if let t = b.temperature { extra.append(temp(t)) }
        return StatCard(icon: b.charging ? "battery.100.bolt" : "battery.75", title: L("Pil"),
                        badge: b.health.map { L("Sağlık %@", pct($0)) }, tint: tint) {
            HStack(alignment: .firstTextBaseline) {
                BigValue(value: "\(b.percent)", unit: "%")
                if let power { Text(power).font(.callout.weight(.medium)).foregroundStyle(.secondary) }
            }
            ProgressView(value: Double(b.percent), total: 100).tint(tint)
            Text(([state] + extra).joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        } footer: {
            Text(model.topDrain.map { L("Şu an en çok tüketen: %@", $0.name) } ?? " ")
        }
    }

    private var diskCard: some View {
        let s = model.snap
        let usedBytes = s.diskTotal - s.diskFree
        let used = s.diskTotal > 0 ? Double(usedBytes) / Double(s.diskTotal) : 0
        let tint: Color = used > 0.9 ? .red : used > 0.8 ? .orange : .teal
        let parts = s.diskTotal > 0 ? formatBytes(s.diskFree).split(separator: " ", maxSplits: 1) : ["–"]
        return StatCard(icon: "internaldrive", title: L("Boş alan"), badge: s.diskTotal > 0 ? formatBytes(s.diskTotal) : nil,
                        tint: tint) {
            BigValue(value: parts.first.map(String.init) ?? "–", unit: parts.count > 1 ? String(parts[1]) : "")
            ProgressView(value: used).tint(tint)
            Text(L("Okuma %@ · Yazma %@", statusRate(s.diskRead), statusRate(s.diskWrite)))
                .font(.caption).foregroundStyle(.secondary)
        } footer: {
            Text(L("%@ kullanılıyor · %@", formatBytes(usedBytes), pct(Int((used * 100).rounded()))))
        }
    }

    private var networkCard: some View {
        let s = model.snap
        let peak = max(1024, (model.downHistory + model.upHistory).max() ?? 1)
        let parts = statusRate(s.netDown).split(separator: " ", maxSplits: 1)
        let bigValue = s.netDown < 1024 ? "< 1" : (parts.first.map(String.init) ?? "0")
        let bigUnit = s.netDown < 1024 ? "KB" + L("/sn") : (parts.count > 1 ? String(parts[1]) : "")
        return StatCard(icon: "network", title: L("Ağ"), badge: model.interface.isEmpty ? nil : model.interface, tint: .indigo) {
            BigValue(value: bigValue, unit: bigUnit)
            ZStack {
                Sparkline(values: model.downHistory, maxValue: peak, color: .indigo)
                Sparkline(values: model.upHistory, maxValue: peak, color: .pink, filled: false)
            }
        } footer: {
            HStack(spacing: 10) {
                Text(L("↓ İndirme")).foregroundStyle(.indigo)
                Text(L("↑ Gönderme %@", statusRate(s.netUp))).foregroundStyle(.pink)
            }
        }
    }

    private var thermalCard: some View {
        let s = model.snap
        let (text, tint): (String, Color) = switch s.thermal {
        case .critical: (L("Çok sıcak"), .red)
        case .serious: (L("Sıcak"), .orange)
        case .fair: (L("Ilık"), .yellow)
        default: (L("Normal"), .green)
        }
        let cpuT = s.cpuTemp ?? 0
        return StatCard(icon: "thermometer.medium", title: L("Isı"), badge: text, badgeTint: s.thermal == .nominal ? nil : tint,
                        tint: tint) {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                BigValue(value: s.cpuTemp.map { String(format: "%.0f", $0) } ?? "–", unit: "° " + L("CPU"))
                BigValue(value: s.socTemp.map { String(format: "%.0f", $0) } ?? "–", unit: "° " + L("SoC"), small: true)
            }
            ProgressView(value: min(1, cpuT / 100)).tint(cpuT > 85 ? .red : cpuT > 70 ? .orange : .green)
        } footer: {
            Text(model.tempPeak.map { L("%@ · 5 dk en yüksek %@", model.chip, temp($0)) } ?? model.chip)
        }
    }

    // MARK: Biçimlendirme

    private func number(_ v: Double) -> String { String(Int(v.rounded())) }
    private func temp(_ v: Double) -> String { String(format: "%.0f°C", v) }
    private func loadWord(_ v: Double) -> String {
        v < 0.15 ? L("boşta") : v < 0.5 ? L("normal") : v < 0.8 ? L("meşgul") : L("çok yoğun")
    }
}

func statusRate(_ bps: Double) -> String {
    bps < 1024 ? "< 1 KB" + L("/sn") : formatBytes(Int64(bps)) + L("/sn")
}

func statusDuration(_ seconds: TimeInterval) -> String {
    let f = DateComponentsFormatter()
    f.allowedUnits = seconds >= 86_400 ? [.day, .hour] : [.hour, .minute]
    f.unitsStyle = .short
    f.maximumUnitCount = 2
    var cal = Calendar.current
    cal.locale = Lang.locale
    f.calendar = cal
    return f.string(from: max(60, seconds)) ?? "–"
}

/// Yüzde: Türkçede "%45", İngilizcede "45%".
func pct(_ v: Int) -> String { Lang.current == "tr" ? "%\(v)" : "\(v)%" }

// MARK: - Kart bileşenleri

struct StatCard<Content: View, Footer: View>: View {
    let icon: String
    let title: String
    var badge: String?
    var badgeTint: Color?
    let tint: Color
    @ViewBuilder let content: Content
    @ViewBuilder let footer: Footer

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: icon).foregroundStyle(tint)
                Text(title.uppercased(with: Lang.locale)).font(.caption.weight(.bold)).kerning(0.8)
                Spacer()
                if let badge {
                    Text(badge).font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background((badgeTint ?? .secondary).opacity(0.15), in: RoundedRectangle(cornerRadius: 5))
                        .foregroundStyle(badgeTint ?? .secondary)
                        .lineLimit(1)
                }
            }
            content
            Spacer(minLength: 0)
            footer.font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 176, alignment: .topLeading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.separator.opacity(0.5)))
    }
}

struct BigValue: View {
    let value: String
    let unit: String
    var small = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(value).font(.system(size: small ? 22 : 34, weight: .semibold, design: .rounded)).monospacedDigit()
            Text(unit).font(small ? .callout : .title3).foregroundStyle(.secondary)
        }
        .lineLimit(1).minimumScaleFactor(0.6)
    }
}

/// Çekirdek başına kullanım çubukları (yüksekten düşüğe).
struct CoreBars: View {
    let values: [Double]

    var body: some View {
        let sorted = values.sorted(by: >)
        HStack(alignment: .bottom, spacing: 3) {
            ForEach(Array(sorted.enumerated()), id: \.offset) { _, v in
                RoundedRectangle(cornerRadius: 2)
                    .fill(v > 0.8 ? Color.orange : Color.blue.opacity(0.75))
                    .frame(height: max(3, 34 * v))
                    .frame(maxWidth: .infinity)
            }
        }
        .frame(height: 34, alignment: .bottom)
    }
}

struct Sparkline: View {
    let values: [Double]
    let maxValue: Double
    let color: Color
    var filled = true

    var body: some View {
        GeometryReader { geo in
            let n = StatusModel.historyLength
            let step = geo.size.width / CGFloat(max(1, n - 1))
            let offset = CGFloat(n - values.count) * step
            let points = values.enumerated().map { i, v in
                CGPoint(x: offset + CGFloat(i) * step,
                        y: geo.size.height * (1 - CGFloat(min(1, max(0, v / maxValue)))))
            }
            ZStack {
                if filled, let first = points.first, let last = points.last {
                    Path { p in
                        p.move(to: CGPoint(x: first.x, y: geo.size.height))
                        points.forEach { p.addLine(to: $0) }
                        p.addLine(to: CGPoint(x: last.x, y: geo.size.height))
                        p.closeSubpath()
                    }
                    .fill(LinearGradient(colors: [color.opacity(0.3), color.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                }
                Path { p in
                    guard let first = points.first else { return }
                    p.move(to: first)
                    points.dropFirst().forEach { p.addLine(to: $0) }
                }
                .stroke(color, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
            }
        }
        .frame(height: 34)
    }
}
