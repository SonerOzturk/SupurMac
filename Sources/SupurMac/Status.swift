import AppKit
import Darwin
import IOKit
import IOKit.ps
import SwiftUI

// MARK: - Ölçümler

struct ProcessRow: Identifiable, Equatable {
    let pid: Int32
    let name: String
    let cpu: Double
    let memory: Int64
    var id: Int32 { pid }
}

struct BatteryInfo: Equatable {
    var percent: Int
    var charging: Bool
    var pluggedIn: Bool
    var minutesLeft: Int?      // boşalana ya da dolana kadar
    var cycles: Int?
    var health: Int?           // tasarım kapasitesine göre %
    var temperature: Double?   // °C
}

struct SystemSnapshot: Equatable {
    var cpu: Double = 0                 // 0…1
    var load: Double = 0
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
    var processes: [ProcessRow] = []
}

/// Sistem göstergelerini okur. Fark gerektiren değerler (CPU, ağ, disk) için önceki örneği tutar.
/// Yalnızca kendi arka plan kuyruğunda kullanılır.
final class SystemSampler: @unchecked Sendable {
    private var lastTicks: [UInt64]?
    private var lastNet: (UInt64, UInt64)?
    private var lastDisk: (UInt64, UInt64)?
    private var lastTime: Date?

    func sample() -> SystemSnapshot {
        var s = SystemSnapshot()
        let now = Date()
        let dt = lastTime.map { now.timeIntervalSince($0) } ?? 0
        lastTime = now

        // CPU: tüm çekirdeklerin tıklarının farkı
        let ticks = Self.cpuTicks()
        if let prev = lastTicks, prev.count == ticks.count {
            let busy = Double((ticks[0] &- prev[0]) &+ (ticks[1] &- prev[1]) &+ (ticks[2] &- prev[2]))
            let total = busy + Double(ticks[3] &- prev[3])
            s.cpu = total > 0 ? busy / total : 0
        }
        lastTicks = ticks
        var loads = [Double](repeating: 0, count: 3)
        if getloadavg(&loads, 3) > 0 { s.load = loads[0] }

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
        s.processes = Self.topProcesses(limit: 8)
        return s
    }

    // user, system, nice, idle toplamları
    static func cpuTicks() -> [UInt64] {
        var cpuCount: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &cpuCount, &info, &infoCount) == KERN_SUCCESS,
              let info else { return [0, 0, 0, 0] }
        var t: [UInt64] = [0, 0, 0, 0]
        for i in 0..<Int(cpuCount) {
            let b = Int(CPU_STATE_MAX) * i
            t[0] += UInt64(UInt32(bitPattern: info[b + Int(CPU_STATE_USER)]))
            t[1] += UInt64(UInt32(bitPattern: info[b + Int(CPU_STATE_SYSTEM)]))
            t[2] += UInt64(UInt32(bitPattern: info[b + Int(CPU_STATE_NICE)]))
            t[3] += UInt64(UInt32(bitPattern: info[b + Int(CPU_STATE_IDLE)]))
        }
        vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info),
                      vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride))
        return t
    }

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
            // Döngü sayısı, sağlık ve sıcaklık: AppleSmartBattery
            let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
            if service != 0 {
                defer { IOObjectRelease(service) }
                func prop(_ k: String) -> Int? {
                    (IORegistryEntryCreateCFProperty(service, k as CFString, kCFAllocatorDefault, 0)?
                        .takeRetainedValue() as? NSNumber)?.intValue
                }
                info.cycles = prop("CycleCount")
                if let raw = prop("AppleRawMaxCapacity") ?? prop("NominalChargeCapacity"),
                   let design = prop("DesignCapacity"), design > 0 {
                    info.health = min(100, raw * 100 / design)
                }
                if let t = prop("Temperature") { info.temperature = Double(t) / 100 }
            }
            return info
        }
        return nil
    }

    /// İşlemciyi en çok kullanan süreçler (ps çıktısından).
    static func topProcesses(limit: Int) -> [ProcessRow] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/ps")
        p.arguments = ["-Aceo", "pid=,pcpu=,rss=,comm=", "-r"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        var rows: [ProcessRow] = []
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
            guard parts.count == 4, let pid = Int32(parts[0]), let cpu = Double(parts[1]), let rss = Int64(parts[2]) else { continue }
            if pid == 0 { continue }
            rows.append(ProcessRow(pid: pid, name: String(parts[3]), cpu: cpu, memory: rss * 1024))
            if rows.count >= limit { break }
        }
        return rows
    }
}

// MARK: - Model

struct HealthFactor: Identifiable {
    let text: String
    let penalty: Int
    var id: String { text }
}

@MainActor
final class StatusModel: ObservableObject {
    @Published var snap = SystemSnapshot()
    @Published var cpuHistory: [Double] = []
    @Published var memHistory: [Double] = []
    @Published var downHistory: [Double] = []
    @Published var upHistory: [Double] = []
    @Published var ready = false

    let hardware: String
    private let sampler = SystemSampler()
    private let queue = DispatchQueue(label: "supurmac.status", qos: .utility)
    private var timer: Timer?
    private var cpuHighStreak = 0
    static let historyLength = 60

    init() {
        let model = SystemSampler.sysctlString("hw.model") ?? "Mac"
        let chip = SystemSampler.sysctlString("machdep.cpu.brand_string") ?? ""
        let cores = ProcessInfo.processInfo.activeProcessorCount
        let ram = formatBytes(Int64(ProcessInfo.processInfo.physicalMemory))
        let os = ProcessInfo.processInfo.operatingSystemVersion
        hardware = "\(model) · \(chip) · \(L("%ld çekirdek", cores)) · \(ram) · macOS \(os.majorVersion).\(os.minorVersion)"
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
        func push(_ arr: inout [Double], _ v: Double) {
            arr.append(v)
            if arr.count > Self.historyLength { arr.removeFirst(arr.count - Self.historyLength) }
        }
        push(&cpuHistory, s.cpu)
        push(&memHistory, s.memTotal > 0 ? Double(s.memUsed) / Double(s.memTotal) : 0)
        push(&downHistory, s.netDown)
        push(&upHistory, s.netUp)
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
        return (max(0, 100 - f.reduce(0) { $0 + $1.penalty }), f)
    }
}

// MARK: - Görünüm

struct StatusView: View {
    @ObservedObject var model: StatusModel

    private let columns = [GridItem(.adaptive(minimum: 250, maximum: .infinity), spacing: 14)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                LazyVGrid(columns: columns, spacing: 14) {
                    cpuCard
                    memoryCard
                    diskCard
                    networkCard
                    if let b = model.snap.battery { batteryCard(b) }
                    thermalCard
                }
                processesCard
            }
            .padding(20)
        }
        .navigationTitle(L("Durum"))
        .onAppear { model.start() }
        .onDisappear { model.stop() }
    }

    // Sağlık puanı
    private var header: some View {
        let h = model.health
        let color: Color = h.score >= 90 ? .green : h.score >= 75 ? .teal : h.score >= 55 ? .orange : .red
        let label = h.score >= 90 ? L("Mükemmel") : h.score >= 75 ? L("İyi") : h.score >= 55 ? L("Orta") : L("İlgi gerekiyor")
        return HStack(spacing: 18) {
            ZStack {
                Circle().stroke(color.opacity(0.18), lineWidth: 10)
                Circle().trim(from: 0, to: model.ready ? CGFloat(h.score) / 100 : 0)
                    .stroke(color, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeOut(duration: 0.6), value: h.score)
                Text(model.ready ? "\(h.score)" : "–").font(.system(size: 30, weight: .bold, design: .rounded))
            }
            .frame(width: 92, height: 92)
            VStack(alignment: .leading, spacing: 5) {
                Text(label).font(.title2.weight(.semibold))
                if h.factors.isEmpty {
                    Label(L("Şu anki değerler normal"), systemImage: "checkmark.seal").foregroundStyle(.secondary)
                } else {
                    ForEach(h.factors) { f in
                        Label(L("%@, −%ld puan", f.text, f.penalty), systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.secondary).font(.callout)
                    }
                }
                Text(model.hardware).font(.caption).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                Text(L("Açık kalma süresi: %@", duration(model.snap.uptime))).font(.caption).foregroundStyle(.tertiary)
            }
            Spacer()
        }
        .padding(16)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14))
    }

    private var cpuCard: some View {
        let s = model.snap
        let loadWord = s.cpu < 0.15 ? L("boşta") : s.cpu < 0.5 ? L("normal") : s.cpu < 0.8 ? L("meşgul") : L("çok yoğun")
        return MetricCard(icon: "cpu", title: L("İşlemci"), value: percent(s.cpu), tint: .blue,
                          subtitle: L("Yük ortalaması %@ · %@", String(format: "%.2f", s.load), loadWord)) {
            Sparkline(values: model.cpuHistory, maxValue: 1, color: .blue)
        }
    }

    private var memoryCard: some View {
        let s = model.snap
        let pressure = s.pressure >= 4 ? L("Baskı kritik") : s.pressure >= 2 ? L("Baskı yüksek") : L("Baskı normal")
        let tint: Color = s.pressure >= 4 ? .red : s.pressure >= 2 ? .orange : .purple
        return MetricCard(icon: "memorychip", title: L("Bellek"),
                          value: "\(formatBytes(s.memUsed)) / \(formatBytes(s.memTotal))", tint: tint,
                          subtitle: [pressure, L("%@ takas", formatBytes(s.swapUsed))].joined(separator: " · ")) {
            Sparkline(values: model.memHistory, maxValue: 1, color: tint)
            Text(L("Uygulama %@ · Sabit %@ · Sıkıştırılmış %@", formatBytes(s.memApp), formatBytes(s.memWired),
                   formatBytes(s.memCompressed)))
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    private var diskCard: some View {
        let s = model.snap
        let used = s.diskTotal > 0 ? Double(s.diskTotal - s.diskFree) / Double(s.diskTotal) : 0
        let tint: Color = used > 0.9 ? .red : used > 0.8 ? .orange : .teal
        return MetricCard(icon: "internaldrive", title: L("Disk"), value: L("%@ boş", formatBytes(s.diskFree)), tint: tint,
                          subtitle: L("Okuma %@ · Yazma %@", rate(s.diskRead), rate(s.diskWrite))) {
            ProgressView(value: used).tint(tint)
            Text(L("%@ / %@ kullanılıyor", formatBytes(s.diskTotal - s.diskFree), formatBytes(s.diskTotal)))
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    private var networkCard: some View {
        let s = model.snap
        let peak = max(1, (model.downHistory + model.upHistory).max() ?? 1)
        return MetricCard(icon: "network", title: L("Ağ"), value: "↓ \(rate(s.netDown))", tint: .indigo,
                          subtitle: L("Gönderme %@", rate(s.netUp))) {
            ZStack {
                Sparkline(values: model.downHistory, maxValue: peak, color: .indigo)
                Sparkline(values: model.upHistory, maxValue: peak, color: .pink, filled: false)
            }
        }
    }

    private func batteryCard(_ b: BatteryInfo) -> some View {
        let state = b.charging ? L("Şarj oluyor") : b.pluggedIn ? L("Prize takılı") : L("Pilde")
        var detail = [state]
        if let m = b.minutesLeft {
            detail.append(b.charging ? L("%@ sonra dolu", duration(Double(m) * 60)) : L("%@ kaldı", duration(Double(m) * 60)))
        }
        var extra: [String] = []
        if let h = b.health { extra.append(L("Sağlık %@", pct(h))) }
        if let c = b.cycles { extra.append(L("%ld döngü", c)) }
        if let t = b.temperature { extra.append(String(format: "%.1f °C", t)) }
        let tint: Color = b.percent <= 15 ? .red : b.percent <= 30 ? .orange : .green
        return MetricCard(icon: b.charging ? "battery.100.bolt" : "battery.75", title: L("Pil"), value: pct(b.percent),
                          tint: tint, subtitle: detail.joined(separator: " · ")) {
            ProgressView(value: Double(b.percent), total: 100).tint(tint)
            if !extra.isEmpty { Text(extra.joined(separator: " · ")).font(.caption2).foregroundStyle(.secondary) }
        }
    }

    private var thermalCard: some View {
        let t = model.snap.thermal
        let (text, tint): (String, Color) = switch t {
        case .critical: (L("Çok sıcak"), .red)
        case .serious: (L("Sıcak"), .orange)
        case .fair: (L("Ilık"), .yellow)
        default: (L("Normal"), .green)
        }
        return MetricCard(icon: "thermometer.medium", title: L("Isı durumu"), value: text, tint: tint,
                          subtitle: L("macOS'un bildirdiği ısı düzeyi")) {
            HStack(spacing: 4) {
                ForEach(0..<4) { i in
                    Capsule().fill(i <= t.rawValue ? tint : Color.secondary.opacity(0.2)).frame(height: 6)
                }
            }
        }
    }

    private var processesCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(L("En çok işlemci kullananlar"), systemImage: "list.number").font(.headline)
                Spacer()
                Text(L("%@ = bir çekirdeğin tamamı", pct(100))).font(.caption).foregroundStyle(.secondary)
            }
            if model.snap.processes.isEmpty {
                Text(L("Ölçülüyor…")).foregroundStyle(.secondary)
            }
            ForEach(model.snap.processes) { p in
                let app = NSRunningApplication(processIdentifier: p.pid)
                HStack(spacing: 10) {
                    Group {
                        if let icon = app?.icon { Image(nsImage: icon).resizable() }
                        else { Image(systemName: "gearshape").foregroundStyle(.secondary) }
                    }
                    .frame(width: 20, height: 20)
                    Text(app?.localizedName ?? p.name).lineLimit(1)
                    Spacer()
                    Text(formatBytes(p.memory)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                        .frame(width: 80, alignment: .trailing)
                    Text(decimalPercent(p.cpu)).font(.callout.monospacedDigit())
                        .foregroundStyle(p.cpu > 80 ? .orange : .primary)
                        .frame(width: 64, alignment: .trailing)
                }
                .contextMenu {
                    if let url = app?.bundleURL { Button(L("Finder'da Göster")) { FS.reveal(url) } }
                    if let app, app.activationPolicy == .regular {
                        Button(L("Çık")) { app.terminate() }
                    }
                }
            }
        }
        .padding(16)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14))
    }

    private func decimalPercent(_ v: Double) -> String {
        let n = v.formatted(.number.precision(.fractionLength(1)).locale(Lang.locale))
        return Lang.current == "tr" ? "%" + n : n + "%"
    }

    private func percent(_ v: Double) -> String { pct(Int((v * 100).rounded())) }

    private func rate(_ bps: Double) -> String {
        bps < 1024 ? "0 KB" + L("/sn") : formatBytes(Int64(bps)) + L("/sn")
    }

    private func duration(_ seconds: TimeInterval) -> String {
        let f = DateComponentsFormatter()
        f.allowedUnits = seconds >= 86_400 ? [.day, .hour] : [.hour, .minute]
        f.unitsStyle = .abbreviated
        f.maximumUnitCount = 2
        var cal = Calendar.current
        cal.locale = Lang.locale
        f.calendar = cal
        return f.string(from: max(60, seconds)) ?? "–"
    }
}

struct MetricCard<Content: View>: View {
    let icon: String
    let title: String
    let value: String
    let tint: Color
    let subtitle: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: icon).foregroundStyle(tint)
                Text(title).font(.headline)
                Spacer()
            }
            Text(value).font(.system(size: 22, weight: .semibold, design: .rounded)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.7)
            Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14))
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
                    .fill(color.opacity(0.15))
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

/// Yüzde: Türkçede "%45", İngilizcede "45%".
func pct(_ v: Int) -> String { Lang.current == "tr" ? "%\(v)" : "\(v)%" }
