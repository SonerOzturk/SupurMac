import AppKit
import SwiftUI

// MARK: - Görevler

enum OptGroup: String, CaseIterable {
    case maintenance, speed, records

    var title: String {
        switch self {
        case .maintenance: L("Sistem bakımı")
        case .speed: L("Hız ve bellek")
        case .records: L("Kayıtlar ve veritabanları")
        }
    }

    var icon: String {
        switch self {
        case .maintenance: "wrench.and.screwdriver"
        case .speed: "hare"
        case .records: "cylinder.split.1x2"
        }
    }
}

enum OptTaskID: String, CaseIterable {
    // Kullanıcı düzeyi
    case quickLook, openWith, savedState, quarantine, brokenAgents, brokenPrefs, mailIndex, fontCache
    // Yönetici izni gerekenler
    case dns, purge, periodic, spotlight, permissions

    var group: OptGroup {
        switch self {
        case .dns, .periodic, .permissions, .brokenAgents, .brokenPrefs: .maintenance
        case .quickLook, .purge, .fontCache, .spotlight: .speed
        case .openWith, .savedState, .quarantine, .mailIndex: .records
        }
    }

    var title: String {
        switch self {
        case .quickLook: L("Hızlı Bakış ve küçük resim önbelleğini yenile")
        case .openWith: L("Silinmiş uygulamaları “Birlikte Aç” listesinden kaldır")
        case .savedState: L("Eski pencere durumlarını temizle")
        case .quarantine: L("İndirme karantina geçmişini temizle")
        case .brokenAgents: L("Bozuk arka plan görevlerini kaldır")
        case .brokenPrefs: L("Bozuk tercih dosyalarını kaldır")
        case .mailIndex: L("Mail veritabanını sıkıştır")
        case .fontCache: L("Yazı tipi önbelleğini yenile")
        case .dns: L("DNS önbelleğini boşalt")
        case .purge: L("Etkin olmayan belleği boşalt")
        case .periodic: L("Dönemsel sistem bakımını çalıştır")
        case .spotlight: L("Spotlight dizinini yeniden oluştur")
        case .permissions: L("Ana klasör izinlerini onar")
        }
    }

    var help: String {
        switch self {
        case .quickLook: L("Önizlemeler yanlış ya da boş görünüyorsa işe yarar.")
        case .openWith: L("Launch Services kaydındaki silinmiş uygulama girdileri temizlenir.")
        case .savedState: L("30 günden eski, kapatılmış uygulamalara ait pencere durumları Çöp Sepeti'ne taşınır.")
        case .quarantine: L("İndirilen dosyaların kaydını tutan veritabanı boşaltılır.")
        case .brokenAgents: L("Çalıştıracağı program artık olmayan ~/Library/LaunchAgents öğeleri Çöp Sepeti'ne taşınır.")
        case .brokenPrefs: L("Okunamayan .plist dosyaları Çöp Sepeti'ne taşınır; uygulama bir sonraki açılışta yenisini oluşturur.")
        case .mailIndex: L("Mail kapalıyken zarf dizini sıkıştırılır; Mail daha hızlı açılır.")
        case .fontCache: L("Yazı tipleri bozuk görünüyorsa işe yarar. Yeniden oluşturulana kadar uygulamalar biraz yavaş açılabilir.")
        case .dns: L("Web siteleri açılmıyor ya da eski adrese gidiyorsa işe yarar.")
        case .purge: L("Yalnızca bellek baskısı yüksekken çalışır.")
        case .periodic: L("macOS'un günlük, haftalık ve aylık bakım betikleri çalıştırılır.")
        case .spotlight: L("Arama sonuçları eksikse kullanın. Dizin yeniden oluşturulurken Mac bir süre meşgul olur.")
        case .permissions: L("Ana klasördeki sahiplik ve erişim izinleri varsayılana döndürülür.")
        }
    }

    var needsAdmin: Bool {
        switch self {
        case .dns, .purge, .periodic, .spotlight, .permissions: true
        default: false
        }
    }

    /// Ağır ya da nadiren gereken görevler varsayılan olarak kapalıdır.
    var defaultOn: Bool {
        switch self {
        case .spotlight, .permissions, .fontCache: false
        default: true
        }
    }
}

enum OptState: Equatable {
    case idle
    case inspecting
    case ready(String)       // yapılacak işin özeti
    case notNeeded(String)   // atlanacak, nedeni
    case running
    case done(String)
    case failed(String)

    var isRunnable: Bool { if case .ready = self { return true }; return false }
}

/// Görevlerin incelenmesi ve çalıştırılması. Hepsi arka planda çağrılır.
enum OptimizeEngine {
    static let lsregister = "/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/LaunchServices.framework/Versions/A/Support/lsregister"
    static var quarantineDB: URL { FS.library.appendingPathComponent("Preferences/com.apple.LaunchServices.QuarantineEventsV2") }

    struct Plan { var state: OptState; var targets: [URL] = [] }

    static func inspect(_ id: OptTaskID, pressure: Int) -> Plan {
        switch id {
        case .quickLook:
            return Plan(state: .ready(L("Önbellek yenilenecek")))
        case .openWith:
            return FileManager.default.isExecutableFile(atPath: lsregister)
                ? Plan(state: .ready(L("Kayıt temizlenecek")))
                : Plan(state: .notNeeded(L("Bu Mac'te kullanılamıyor")))
        case .savedState:
            let cutoff = Date().addingTimeInterval(-30 * 86_400)
            let running = Running.bundleIDs()
            let old = (FS.children(of: FS.library.appendingPathComponent("Saved Application State")) ?? []).filter { u in
                let bid = u.deletingPathExtension().lastPathComponent
                guard !running.contains(bid) else { return false }
                let date = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                return (date ?? .distantFuture) < cutoff
            }
            return old.isEmpty ? Plan(state: .notNeeded(L("Eski kayıt yok")))
                : Plan(state: .ready(L("%ld eski pencere durumu", old.count)), targets: old)
        case .quarantine:
            guard FS.exists(quarantineDB) else { return Plan(state: .notNeeded(L("Kayıt yok"))) }
            let out = shell("/usr/bin/sqlite3", [quarantineDB.path, "select count(*) from LSQuarantineEvent;"])
            let n = Int(out.output.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
            return n == 0 ? Plan(state: .notNeeded(L("Kayıt yok"))) : Plan(state: .ready(L("%ld kayıt", n)))
        case .brokenAgents:
            let broken = brokenLaunchAgents()
            return broken.isEmpty ? Plan(state: .notNeeded(L("Bozuk görev yok")))
                : Plan(state: .ready(broken.map { $0.deletingPathExtension().lastPathComponent }.joined(separator: ", ")),
                       targets: broken)
        case .brokenPrefs:
            let broken = brokenPreferences()
            return broken.isEmpty ? Plan(state: .notNeeded(L("Bozuk dosya yok")))
                : Plan(state: .ready(broken.map(\.lastPathComponent).joined(separator: ", ")), targets: broken)
        case .mailIndex:
            if !Running.apps(withBundleID: "com.apple.mail").isEmpty { return Plan(state: .notNeeded(L("Mail açık"))) }
            let dbs = mailIndexes()
            if dbs.isEmpty { return Plan(state: .notNeeded(L("Mail verisi bulunamadı ya da Tam Disk Erişimi yok"))) }
            let size = dbs.reduce(Int64(0)) { $0 + FS.size(of: $1) }
            return Plan(state: .ready(L("%@ veritabanı", formatBytes(size))), targets: dbs)
        case .fontCache:
            return Plan(state: .ready(L("Önbellek yenilenecek")))
        case .dns:
            return Plan(state: .ready(L("Önbellek boşaltılacak")))
        case .purge:
            return pressure >= 2 ? Plan(state: .ready(L("Bellek baskısı yüksek")))
                : Plan(state: .notNeeded(L("Bellek baskısı normal")))
        case .periodic:
            return FileManager.default.isExecutableFile(atPath: "/usr/sbin/periodic")
                ? Plan(state: .ready(L("Bakım betikleri çalışacak")))
                : Plan(state: .notNeeded(L("Bu macOS sürümünde yok")))
        case .spotlight:
            return Plan(state: .ready(L("Dizin yeniden oluşturulacak")))
        case .permissions:
            return Plan(state: .ready(L("İzinler onarılacak")))
        }
    }

    /// Kullanıcı düzeyindeki görevi çalıştırır; sonuç metni döner.
    static func runUser(_ id: OptTaskID, targets: [URL]) -> OptState {
        switch id {
        case .quickLook:
            let a = shell("/usr/bin/qlmanage", ["-r"]), b = shell("/usr/bin/qlmanage", ["-r", "cache"])
            return a.ok || b.ok ? .done(L("Yenilendi")) : .failed(a.error)
        case .openWith:
            let r = shell(lsregister, ["-gc"])
            return r.ok ? .done(L("Temizlendi")) : .failed(r.error)
        case .savedState, .brokenPrefs:
            return trashAll(targets)
        case .brokenAgents:
            let uid = getuid()
            for t in targets { _ = shell("/bin/launchctl", ["bootout", "gui/\(uid)", t.path]) }
            return trashAll(targets)
        case .quarantine:
            let r = shell("/usr/bin/sqlite3", [quarantineDB.path, "delete from LSQuarantineEvent; vacuum;"])
            return r.ok ? .done(L("Temizlendi")) : .failed(r.error)
        case .mailIndex:
            let before = targets.reduce(Int64(0)) { $0 + FS.size(of: $1) }
            for db in targets {
                let r = shell("/usr/bin/sqlite3", [db.path, "vacuum;"])
                if !r.ok { return .failed(r.error) }
            }
            let after = targets.reduce(Int64(0)) { $0 + FS.size(of: $1) }
            return .done(L("%@ kazanıldı", formatBytes(max(0, before - after))))
        case .fontCache:
            let r = shell("/usr/bin/atsutil", ["databases", "-removeUser"])
            _ = shell("/usr/bin/atsutil", ["server", "-shutdown"])
            _ = shell("/usr/bin/atsutil", ["server", "-ping"])
            return r.ok ? .done(L("Yenilendi")) : .failed(r.error)
        default:
            return .failed(L("Yönetici izni gerekiyor"))
        }
    }

    /// Yönetici gerektiren görevleri tek parola sorusuyla çalıştırır.
    static func runAdmin(_ ids: [OptTaskID]) -> [OptTaskID: OptState] {
        guard !ids.isEmpty else { return [:] }
        // Yönetici yardımcısı kuruluysa parola sormadan çalıştır.
        if HelperTool.isInstalled {
            var out: [OptTaskID: OptState] = [:]
            for id in ids {
                let cmd: String
                switch id {
                case .dns: cmd = "flush-dns"
                case .purge: cmd = "purge"
                case .periodic: cmd = "periodic"
                case .spotlight: cmd = "rebuild-spotlight"
                case .permissions: cmd = "repair-permissions"
                default: continue
                }
                let r = HelperTool.run([cmd])
                out[id] = r.ok ? .done(L("Tamamlandı")) : .failed(r.error.isEmpty ? L("Komut başarısız oldu") : r.error)
            }
            return out
        }
        let uid = getuid()
        var lines = ["#!/bin/sh",
                     "run() { id=\"$1\"; shift; if \"$@\" >/dev/null 2>&1; then echo \"OK:$id\"; else echo \"FAIL:$id\"; fi; }"]
        for id in ids {
            switch id {
            case .dns: lines.append("run dns /bin/sh -c '/usr/bin/dscacheutil -flushcache; /usr/bin/killall -HUP mDNSResponder'")
            case .purge: lines.append("run purge /usr/sbin/purge")
            case .periodic: lines.append("run periodic /usr/sbin/periodic daily weekly monthly")
            case .spotlight: lines.append("run spotlight /usr/bin/mdutil -E /")
            case .permissions: lines.append("run permissions /usr/sbin/diskutil resetUserPermissions / \(uid)")
            default: break
            }
        }
        // Betik yalnızca bu kullanıcının okuyabildiği geçici klasöre yazılır.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("SupurMac-\(UUID().uuidString)")
        let script = dir.appendingPathComponent("optimize.sh")
        defer { try? FileManager.default.removeItem(at: dir) }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try lines.joined(separator: "\n").write(to: script, atomically: true, encoding: .utf8)
        } catch {
            return Dictionary(uniqueKeysWithValues: ids.map { ($0, OptState.failed(error.localizedDescription)) })
        }
        let prompt = L("%@ sistem bakımı yapmak istiyor.", Lang.appName).replacingOccurrences(of: "\"", with: "")
        let apple = "do shell script \"/bin/sh \" & quoted form of \"\(script.path)\" with prompt \"\(prompt)\" with administrator privileges"
        let r = shell("/usr/bin/osascript", ["-e", apple])
        var out: [OptTaskID: OptState] = [:]
        for line in r.output.split(separator: "\n") {
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2, let id = ids.first(where: { $0.rawValue == parts[1] }) else { continue }
            out[id] = parts[0] == "OK" ? .done(L("Tamamlandı")) : .failed(L("Komut başarısız oldu"))
        }
        let reason = r.error.contains("-128") ? L("Parola sorusu iptal edildi") : (r.error.isEmpty ? L("Çalıştırılamadı") : r.error)
        for id in ids where out[id] == nil { out[id] = .failed(reason) }
        return out
    }

    // MARK: Yardımcılar

    static func trashAll(_ urls: [URL]) -> OptState {
        var moved = 0
        var lastError = ""
        for u in urls {
            do { try FS.trash(u); moved += 1 } catch { lastError = FS.reason(for: error, url: u) }
        }
        if moved == urls.count { return .done(L("%ld öğe Çöp Sepeti'ne taşındı", moved)) }
        return moved == 0 ? .failed(lastError) : .done(L("%ld / %ld öğe taşındı", moved, urls.count))
    }

    static func brokenLaunchAgents() -> [URL] {
        (FS.children(of: FS.library.appendingPathComponent("LaunchAgents")) ?? []).filter { u in
            guard u.pathExtension == "plist", let d = NSDictionary(contentsOf: u) else { return false }
            let program = (d["Program"] as? String) ?? (d["ProgramArguments"] as? [String])?.first
            guard let program, program.hasPrefix("/") else { return false }  // göreli yollar ve kabuk komutları denetlenemez
            return !FileManager.default.fileExists(atPath: program)
        }
    }

    static func brokenPreferences() -> [URL] {
        let dirs = [FS.library.appendingPathComponent("Preferences"), FS.library.appendingPathComponent("Preferences/ByHost")]
        // Apple'ın tercih dosyaları atlanır: bazıları gizlilik korumalıdır (okuma izin sorusunda bekler)
        // ve sistem bileşenlerine ait olduklarından kaldırılmaları risklidir.
        let candidates = dirs.flatMap { FS.children(of: $0) ?? [] }.filter { u in
            let n = u.lastPathComponent
            return u.pathExtension == "plist" && !FS.isDirectory(u) && !n.hasPrefix("com.apple.")
                && !n.hasPrefix("local.supurmac") && !n.hasPrefix(".GlobalPreferences")
        }
        return candidates.filter { u in
            // Boyutu 0 olan dosya kesin bozuktur; içeriği okumaya gerek yok.
            if (try? u.resourceValues(forKeys: [.fileSizeKey]))?.fileSize == 0 { return true }
            return readWithTimeout(u, seconds: 0.5).map {
                (try? PropertyListSerialization.propertyList(from: $0, format: nil)) == nil
            } ?? false   // okunamayan ya da yanıt vermeyen dosyaya dokunma
        }
    }

    /// Dosyayı ayrı bir iş parçacığında okur; süre dolarsa vazgeçer (gizlilik sorusunda takılmayı önler).
    static func readWithTimeout(_ url: URL, seconds: Double) -> Data? {
        final class Box: @unchecked Sendable { var data: Data? }
        let box = Box()
        let sem = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            box.data = try? Data(contentsOf: url)
            sem.signal()
        }
        return sem.wait(timeout: .now() + seconds) == .success ? box.data : nil
    }

    static func mailIndexes() -> [URL] {
        (FS.children(of: FS.library.appendingPathComponent("Mail")) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("V") }
            .map { $0.appendingPathComponent("MailData/Envelope Index") }
            .filter { FileManager.default.isReadableFile(atPath: $0.path) }
    }

    struct ShellResult { var ok: Bool; var output: String; var error: String }

    @discardableResult
    static func shell(_ path: String, _ args: [String]) -> ShellResult {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        do { try p.run() } catch { return ShellResult(ok: false, output: "", error: error.localizedDescription) }
        let o = out.fileHandleForReading.readDataToEndOfFile()
        let e = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return ShellResult(ok: p.terminationStatus == 0, output: String(decoding: o, as: UTF8.self),
                           error: String(decoding: e, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

/// Takılan sistem bileşenlerini yeniden başlatan tek tık düzeltmeler.
enum QuickFix: String, CaseIterable, Identifiable {
    case dock, finder, menuBar, notifications, spotlight, clipboard
    var id: String { rawValue }

    var title: String {
        switch self {
        case .dock: L("Dock")
        case .finder: L("Finder")
        case .menuBar: L("Menü çubuğu")
        case .notifications: L("Bildirim Merkezi")
        case .spotlight: L("Spotlight")
        case .clipboard: L("Evrensel Pano")
        }
    }

    var icon: String {
        switch self {
        case .dock: "dock.rectangle"
        case .finder: "face.smiling"
        case .menuBar: "menubar.rectangle"
        case .notifications: "bell.badge"
        case .spotlight: "magnifyingglass"
        case .clipboard: "doc.on.clipboard"
        }
    }

    var process: String {
        switch self {
        case .dock: "Dock"
        case .finder: "Finder"
        case .menuBar: "SystemUIServer"
        case .notifications: "NotificationCenter"
        case .spotlight: "Spotlight"
        case .clipboard: "pboard"
        }
    }
}

// MARK: - Model

@MainActor
final class OptimizeModel: ObservableObject {
    static let disabledKey = "optimizeDisabled"
    static let lastRunKey = "optimizeLastRun"

    @Published var states: [OptTaskID: OptState] = [:]
    @Published var enabled: Set<OptTaskID>
    @Published var running = false
    @Published var inspecting = false
    @Published var summary: String?
    @Published var fixed: Set<QuickFix> = []
    private var targets: [OptTaskID: [URL]] = [:]

    init() {
        let disabled = UserDefaults.standard.stringArray(forKey: Self.disabledKey)
        if let disabled {
            enabled = Set(OptTaskID.allCases.filter { !disabled.contains($0.rawValue) })
        } else {
            enabled = Set(OptTaskID.allCases.filter(\.defaultOn))
        }
    }

    var lastRun: Date? { UserDefaults.standard.object(forKey: Self.lastRunKey) as? Date }

    func toggle(_ id: OptTaskID, _ on: Bool) {
        if on { enabled.insert(id) } else { enabled.remove(id) }
        UserDefaults.standard.set(OptTaskID.allCases.filter { !enabled.contains($0) }.map(\.rawValue), forKey: Self.disabledKey)
    }

    var runnable: [OptTaskID] { OptTaskID.allCases.filter { enabled.contains($0) && (states[$0]?.isRunnable ?? false) } }

    func inspect() {
        guard !running, !inspecting else { return }
        inspecting = true
        summary = nil
        for id in OptTaskID.allCases { states[id] = .inspecting }
        Task {
            let pressure = Int(SystemSampler.sysctlInt("kern.memorystatus_vm_pressure_level") ?? 1)
            let plans = await Task.detached(priority: .userInitiated) {
                OptTaskID.allCases.map { ($0, OptimizeEngine.inspect($0, pressure: pressure)) }
            }.value
            for (id, plan) in plans {
                states[id] = plan.state
                targets[id] = plan.targets
            }
            inspecting = false
        }
    }

    func run() {
        let ids = runnable
        guard !ids.isEmpty, !running else { return }
        running = true
        summary = nil
        Task {
            for id in ids where !id.needsAdmin {
                states[id] = .running
                let t = targets[id] ?? []
                states[id] = await Task.detached(priority: .userInitiated) { OptimizeEngine.runUser(id, targets: t) }.value
            }
            let admin = ids.filter(\.needsAdmin)
            if !admin.isEmpty {
                for id in admin { states[id] = .running }
                let results = await Task.detached(priority: .userInitiated) { OptimizeEngine.runAdmin(admin) }.value
                for (id, s) in results { states[id] = s }
            }
            let failed = ids.filter { if case .failed = states[$0] { return true }; return false }.count
            summary = failed == 0 ? L("Bakım tamamlandı: %ld görev", ids.count)
                : L("Bakım bitti: %ld başarılı, %ld başarısız", ids.count - failed, failed)
            UserDefaults.standard.set(Date(), forKey: Self.lastRunKey)
            running = false
        }
    }

    func quickFix(_ f: QuickFix) {
        Task {
            let ok = await Task.detached { OptimizeEngine.shell("/usr/bin/killall", [f.process]).ok }.value
            if ok {
                fixed.insert(f)
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                fixed.remove(f)
            }
        }
    }
}

// MARK: - Görünüm

struct OptimizeView: View {
    @ObservedObject var model: OptimizeModel

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    ForEach(OptGroup.allCases, id: \.self) { group in
                        groupCard(group)
                    }
                    quickFixes
                }
                .padding(20)
            }
            Divider()
            footer
        }
        .navigationTitle(L("Optimize"))
        .onAppear { if model.states.isEmpty { model.inspect() } }
    }

    private var header: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle().fill(LinearGradient(colors: [.orange, .pink], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 64, height: 64)
                if model.running || model.inspecting {
                    ProgressView().tint(.white)
                } else {
                    Image(systemName: "bolt.heart").font(.system(size: 28, weight: .semibold)).foregroundStyle(.white)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(model.summary ?? (model.running ? L("Bakım yapılıyor…") : L("Mac'inizi bakımdan geçirin")))
                    .font(.title2.weight(.semibold))
                Text(L("Önbellekleri yeniler, bozuk kayıtları kaldırır ve sistem bakım görevlerini çalıştırır. Kilit simgeli görevler için macOS bir kez parola sorar."))
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let d = model.lastRun {
                    Text(L("Son bakım: %@", d.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(Lang.locale))))
                        .font(.caption).foregroundStyle(.tertiary)
                }
            }
            Spacer()
        }
    }

    private func groupCard(_ group: OptGroup) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(group.title, systemImage: group.icon).font(.headline)
            ForEach(OptTaskID.allCases.filter { $0.group == group }, id: \.self) { id in
                taskRow(id)
                if id != OptTaskID.allCases.last(where: { $0.group == group }) { Divider() }
            }
        }
        .padding(16)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14))
    }

    private func taskRow(_ id: OptTaskID) -> some View {
        let state = model.states[id] ?? .idle
        return HStack(alignment: .top, spacing: 10) {
            Toggle("", isOn: Binding(get: { model.enabled.contains(id) }, set: { model.toggle(id, $0) }))
                .toggleStyle(.checkbox).labelsHidden()
                .disabled(model.running)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(id.title)
                    if id.needsAdmin {
                        Image(systemName: "lock.fill").font(.caption2).foregroundStyle(.secondary)
                            .help(L("Yönetici izni gerekir"))
                    }
                }
                Text(id.help).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            stateView(state).frame(maxWidth: 220, alignment: .trailing)
        }
        .opacity(model.enabled.contains(id) ? 1 : 0.55)
    }

    @ViewBuilder
    private func stateView(_ s: OptState) -> some View {
        switch s {
        case .idle: EmptyView()
        case .inspecting: ProgressView().controlSize(.small)
        case .running: HStack(spacing: 6) { ProgressView().controlSize(.small); Text(L("Çalışıyor")).font(.caption) }
        case .ready(let t): Text(t).font(.caption).foregroundStyle(.blue).lineLimit(2).truncationMode(.tail).help(t)
        case .notNeeded(let t): Label(t, systemImage: "checkmark.circle").font(.caption).foregroundStyle(.secondary).lineLimit(2)
        case .done(let t): Label(t, systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green).lineLimit(2)
        case .failed(let t): Label(t, systemImage: "xmark.octagon.fill").font(.caption).foregroundStyle(.red).lineLimit(2).help(t)
        }
    }

    private var quickFixes: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(L("Aksaklık düzeltmeleri: yeniden başlat"), systemImage: "bandage").font(.headline)
            Text(L("Takılan ya da yanıt vermeyen bileşeni yeniden başlatır; açık belgeleriniz etkilenmez."))
                .font(.caption).foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8)], spacing: 8) {
                ForEach(QuickFix.allCases) { f in
                    Button { model.quickFix(f) } label: {
                        HStack {
                            Image(systemName: model.fixed.contains(f) ? "checkmark.circle.fill" : f.icon)
                                .foregroundStyle(model.fixed.contains(f) ? .green : .accentColor)
                                .frame(width: 18)
                            Text(model.fixed.contains(f) ? L("Yenilendi") : f.title).lineLimit(1)
                            Spacer(minLength: 0)
                            Image(systemName: "arrow.clockwise").font(.caption).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .controlSize(.large)
                    .help(L("%@ yeniden başlat", f.title))
                }
            }
        }
        .padding(16)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14))
    }

    private var footer: some View {
        HStack {
            Button { model.inspect() } label: { Label(L("Yeniden Denetle"), systemImage: "arrow.clockwise") }
                .disabled(model.running || model.inspecting)
            Spacer()
            let n = model.runnable.count
            let admin = model.runnable.contains(where: \.needsAdmin)
            if admin { Image(systemName: "lock.fill").foregroundStyle(.secondary).help(L("Yönetici izni gerekir")) }
            Button(L("Seçilenleri Çalıştır (%ld)", n)) { model.run() }
                .buttonStyle(.borderedProminent)
                .disabled(n == 0 || model.running || model.inspecting)
        }
        .padding(12)
    }
}
