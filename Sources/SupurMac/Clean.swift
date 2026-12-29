import AppKit
import SwiftUI

struct CleanItem: Identifiable {
    let id = UUID()
    let url: URL
    let title: String
    let group: String
    let safety: Safety
    var size: Int64
    var selected: Bool
    var note: String?
    /// true: Çöp Sepeti'nin kendisi gibi, içerik kalıcı silinir.
    var permanentContents = false
    /// Önbelleğin sahibi olduğu düşünülen paket kimliği (çalışıyorsa atlanır).
    var owner: String?
    var action: CleanAction = .files
}

struct CleanFailure: Identifiable {
    let id = UUID()
    let title: String
    let path: String
    let reason: String
}

struct CleanResult {
    var freed: Int64 = 0
    var count = 0
    /// Çöp Sepeti'ne taşınamayan, doğrudan silinen öğeler (sistem verileri, simülatör sürümleri).
    var permanentCount = 0
    var failures: [CleanFailure] = []
    var toTrash = true
    var cancelled = false
}

// MARK: - Tarama kuralları

private struct Rule {
    enum Mode {
        /// Klasörün kendisi tek öğe.
        case whole
        /// Her alt öğe ayrı; büyükler alt klasörlerine bölünür.
        case eachChild
        /// ~/Library/Containers/*/Data/Library/Caches gibi: her kapsayıcının önbellek klasörü.
        case perContainer(String)
        /// Uygulama verisi içindeki Electron/Chromium önbellek klasörleri.
        case electronCaches
        /// İçerik kalıcı silinir (Çöp Sepeti).
        case trashContents
    }

    let group: String
    let path: String
    let mode: Mode
    let safety: Safety
    var title: String? = nil
    var note: String? = nil
}

private let rules: [Rule] = [
    // Uygulama önbellekleri
    Rule(group: "Uygulama önbellekleri", path: "~/Library/Caches", mode: .eachChild, safety: .safe),
    Rule(group: "Uygulama önbellekleri", path: "~/Library/Containers", mode: .perContainer("Data/Library/Caches"),
         safety: .safe),
    Rule(group: "Uygulama önbellekleri", path: "~/Library/Group Containers", mode: .perContainer("Library/Caches"),
         safety: .safe),
    Rule(group: "Uygulama önbellekleri", path: "~/Library/Application Support", mode: .electronCaches, safety: .safe),
    Rule(group: "Uygulama önbellekleri", path: "~/Library/HTTPStorages", mode: .eachChild, safety: .safe),

    // Günlükler
    Rule(group: "Günlükler ve çökme raporları", path: "~/Library/Logs", mode: .eachChild, safety: .safe),
    Rule(group: "Günlükler ve çökme raporları", path: "~/Library/Application Support/CrashReporter",
         mode: .whole, safety: .safe, title: "Çökme raporu verisi"),
    Rule(group: "Günlükler ve çökme raporları", path: "~/.npm/_logs", mode: .whole, safety: .safe,
         title: "npm günlükleri"),

    // Geliştirici
    Rule(group: "Geliştirici", path: "~/Library/Developer/Xcode/DerivedData", mode: .whole, safety: .safe,
         title: "Xcode DerivedData", note: "Xcode bir sonraki derlemede yeniden oluşturur"),
    Rule(group: "Geliştirici", path: "~/Library/Developer/CoreSimulator/Caches", mode: .whole, safety: .safe,
         title: "iOS Simülatör önbellekleri"),
    Rule(group: "Geliştirici", path: "~/Library/Logs/CoreSimulator", mode: .whole, safety: .safe,
         title: "iOS Simülatör günlükleri"),
    Rule(group: "Geliştirici", path: "~/Library/Developer/Xcode/iOS DeviceSupport", mode: .eachChild,
         safety: .review, note: "Cihaz bağlanınca yeniden oluşturulur"),
    Rule(group: "Geliştirici", path: "~/Library/Developer/Xcode/watchOS DeviceSupport", mode: .eachChild,
         safety: .review, note: "Cihaz bağlanınca yeniden oluşturulur"),
    Rule(group: "Geliştirici", path: "~/Library/Developer/Xcode/Archives", mode: .whole, safety: .review,
         title: "Xcode arşivleri", note: "Yayınlanmış sürümlerin arşivleri"),
    Rule(group: "Geliştirici", path: "~/.npm/_cacache", mode: .whole, safety: .safe, title: "npm önbelleği"),
    Rule(group: "Geliştirici", path: "~/.npm/_prebuilds", mode: .whole, safety: .safe,
         title: "npm hazır derlemeleri"),
    Rule(group: "Geliştirici", path: "~/.npm/_npx", mode: .whole, safety: .safe, title: "npx önbelleği"),
    Rule(group: "Geliştirici", path: "~/Library/pnpm/store", mode: .whole, safety: .review, title: "pnpm deposu"),
    Rule(group: "Geliştirici", path: "~/.bun/install/cache", mode: .whole, safety: .safe, title: "Bun önbelleği"),
    Rule(group: "Geliştirici", path: "~/.yarn/berry/cache", mode: .whole, safety: .safe, title: "Yarn önbelleği"),
    Rule(group: "Geliştirici", path: "~/.gradle/caches", mode: .whole, safety: .safe, title: "Gradle önbelleği"),
    Rule(group: "Geliştirici", path: "~/.cargo/registry/cache", mode: .whole, safety: .safe,
         title: "Cargo paket önbelleği"),
    Rule(group: "Geliştirici", path: "~/go/pkg/mod/cache", mode: .whole, safety: .safe, title: "Go modül önbelleği"),
    Rule(group: "Geliştirici", path: "~/.android/cache", mode: .whole, safety: .safe, title: "Android önbelleği"),
    Rule(group: "Geliştirici", path: "~/.cache", mode: .eachChild, safety: .review,
         note: "Araç önbelleği; modeller gibi yeniden indirmesi uzun süren veriler olabilir"),

    Rule(group: "Geliştirici", path: "~/.gradle/daemon", mode: .whole, safety: .safe, title: "Gradle hizmet günlükleri"),
    Rule(group: "Geliştirici", path: "~/Library/Unity/cache", mode: .whole, safety: .review,
         title: "Unity paket önbelleği", note: "Unity gerektiğinde yeniden indirir"),

    // Sistem
    Rule(group: "Sistem", path: "~/Library/Containers/com.apple.mail/Data/Library/Mail Downloads", mode: .whole,
         safety: .safe, title: "Mail ekleri", note: "Mail iletilerindeki ekler kaybolmaz, gerekince yeniden indirilir"),
    Rule(group: "Sistem", path: "~/Library/Application Support/com.apple.idleassetsd/Customer", mode: .whole,
         safety: .review, title: "İndirilmiş hava duvar kâğıdı videoları"),
    Rule(group: "Sistem", path: "~/Library/Saved Application State", mode: .whole, safety: .review,
         title: "Kayıtlı uygulama durumları", note: "Uygulamalar açılışta pencerelerini geri yükleyemez"),
    Rule(group: "Çöp Sepeti", path: "~/.Trash", mode: .trashContents, safety: .review,
         title: "Çöp Sepeti", note: "Kalıcı olarak silinir, geri alınamaz"),
]

/// Kendi önbelleğimiz ve sistemin canlı tuttuğu, silinince sorun çıkaran öğeler.
private let skipNames: Set<String> = [
    "local.supurmac", "com.apple.HomeKit", "CloudKit", "com.apple.ap.adprivacyd", "com.apple.homed",
    "FamilyCircle", "com.apple.containermanagerd", "com.apple.Safari.SafeBrowsing", ".DS_Store",
]

/// Electron/Chromium uygulamalarının yeniden oluşturduğu önbellek klasör adları.
private let browserCacheNames: Set<String> = [
    "Cache", "Code Cache", "GPUCache", "DawnCache", "DawnGraphiteCache", "DawnWebGPUCache", "GrShaderCache",
    "GraphiteDawnCache", "Cache_Data", "CachedData", "CachedExtensionVSIXs", "crx_cache", "extensions_crx_cache",
    "ShaderCache", "CacheStorage", "ScriptCache", "component_crx_cache", "Crashpad",
]

/// Bölünmeden tek öğe kalan "yaprak" önbellek klasörleri.
private let leafNames: Set<String> = browserCacheNames.union([
    "downloads", "_cacache", "Cache_Data", "tmp", "com.apple.python", "archive-v0", "wheels", "http", "http-v2",
])

/// Bu boyutun üstündeki klasörler alt klasörlerine bölünerek gösterilir.
private let splitThreshold: Int64 = 100 * 1_048_576
/// Bölünen klasörde bu boyutun altındaki alt öğeler "diğer" olarak üst öğede kalır.
private let minItemSize: Int64 = 1 * 1_048_576
private let maxSplitDepth = 5

/// Tarama sırasında bulunan bir aday: kök klasör, gösterilecek başlık ve sahibi.
private struct Target: Sendable {
    let ruleIndex: Int
    let url: URL
    let title: String
    let owner: String?
    let splittable: Bool
}

/// Boyutu ölçülmüş klasör ağacı (yalnızca bölme için gereken derinlikte).
private final class SizeNode: @unchecked Sendable {
    let url: URL
    var size: Int64 = 0
    var isDir = false
    var kids: [SizeNode] = []
    init(url: URL) { self.url = url }
}

private enum Scanner {
    /// Klasörü bir kez dolaşıp ağaç kurar; maxDepth'ten sonra yalnızca toplamı ölçer.
    static func tree(_ url: URL, depth: Int, maxDepth: Int, cancelled: () -> Bool) -> SizeNode {
        let node = SizeNode(url: url)
        node.isDir = FS.isDirectory(url) && !isSymlink(url)
        guard node.isDir else {
            node.size = FS.size(of: url)
            return node
        }
        if depth >= maxDepth || leafNames.contains(url.lastPathComponent) {
            node.size = FS.size(of: url, cancelled: cancelled)
            return node
        }
        for c in FS.children(of: url) ?? [] {
            if cancelled() { break }
            let k = tree(c, depth: depth + 1, maxDepth: maxDepth, cancelled: cancelled)
            node.size += k.size
            if k.size >= minItemSize { node.kids.append(k) }
        }
        node.kids.sort { $0.size > $1.size }
        return node
    }

    static func isSymlink(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
    }

    /// Büyük klasörleri alt öğelerine böler; (url, göreli başlık, boyut) döndürür.
    static func split(_ node: SizeNode, title: String, depth: Int = 0) -> [(URL, String, Int64)] {
        // Yalnızca az sayıda, anlamlı adlı alt klasöre ayrılıyorsa böl. Çok sayıda hash adlı öğe
        // (paket depoları, model blob'ları) veya içinde büyük dosya olan klasörler tek öğe kalır.
        let kids = node.kids
        let shouldSplit = node.isDir && node.size >= splitThreshold && depth < maxSplitDepth
            && !leafNames.contains(node.url.lastPathComponent)
            && node.url.pathExtension.isEmpty && !kids.isEmpty && kids.count <= 8
            && kids.allSatisfy { !looksLikeHash($0.url.lastPathComponent) }
        guard shouldSplit else { return [(node.url, title, node.size)] }
        var out: [(URL, String, Int64)] = []
        for k in node.kids {
            out += split(k, title: title + " › " + k.url.lastPathComponent, depth: depth + 1)
        }
        return out
    }

    /// "4f9c1a37…", "dmFMOjF3Ah0vgZ0E", "24H32" gibi makine üretimi adlar.
    static func looksLikeHash(_ name: String) -> Bool {
        let digits = name.filter(\.isNumber).count
        if name.count >= 12, !name.contains(" "), !name.contains("-") || digits * 3 >= name.count { return true }
        return digits * 2 >= name.count
    }

    /// Uygulama verisi içinde, en fazla 5 düzey derinlikte tarayıcı önbellek klasörleri.
    static func electronCaches(in base: URL) -> [(URL, String, String)] {
        var out: [(URL, String, String)] = []
        let skipTop: Set<String> = ["MobileSync", "CloudDocs", "Knowledge", "com.apple.TCC", "AddressBook",
                                    "CallHistoryDB", "Dock", "FileProvider", "Mole", "com.apple.idleassetsd"]
        for app in FS.children(of: base) ?? [] where FS.isDirectory(app) && !skipTop.contains(app.lastPathComponent) {
            guard let e = FS.fm.enumerator(at: app, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                                           options: [.skipsPackageDescendants], errorHandler: { _, _ in true })
            else { continue }
            for case let u as URL in e {
                if e.level > 5 { e.skipDescendants(); continue }
                guard (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
                if browserCacheNames.contains(u.lastPathComponent) {
                    let rel = u.path.dropFirst(base.path.count + 1).replacingOccurrences(of: "/", with: " › ")
                    out.append((u, rel, app.lastPathComponent))
                    e.skipDescendants()
                }
            }
        }
        return out
    }
}

@MainActor
final class CleanModel: ObservableObject {
    enum Phase { case idle, scanning, review, cleaning, done }

    @Published var phase: Phase = .idle
    @Published var status = ""
    @Published var items: [CleanItem] = []
    @Published var result = CleanResult()
    @Published var progress: Double = 0

    private var task: Task<Void, Never>?
    private var nameCache: [String: String] = [:]

    var groups: [String] {
        var seen: [String] = []
        for i in items where !seen.contains(i.group) { seen.append(i.group) }
        return seen
    }

    var selectedSize: Int64 { items.filter(\.selected).reduce(0) { $0 + $1.size } }
    var totalSize: Int64 { items.filter { $0.safety != .blocked }.reduce(0) { $0 + $1.size } }
    var selectedPermanentCount: Int { items.filter { $0.selected && $0.action.isPermanent }.count }

    func scan() {
        task?.cancel()
        phase = .scanning
        items = []
        progress = 0
        status = L("Önbellekler aranıyor")
        task = Task {
            let neverPaths = NeverClean.paths
            let neverNames = NeverClean.names
            let running = Running.identifiers()
            let extras = Task.detached { await Self.scanExtras() }
            defer { extras.cancel() }
            let targets = await Task.detached { Self.collectTargets() }.value
            var found: [CleanItem] = []
            var seen = Set<String>()
            var done = 0

            await withTaskGroup(of: (Target, [(URL, String, Int64)]).self) { group in
                var it = targets.makeIterator()
                func next() {
                    guard let t = it.next() else { return }
                    group.addTask {
                        let node = Scanner.tree(t.url, depth: 0, maxDepth: t.splittable ? maxSplitDepth : 0,
                                                cancelled: { Task.isCancelled })
                        let parts = t.splittable ? Scanner.split(node, title: t.title) : [(t.url, t.title, node.size)]
                        return (t, parts)
                    }
                }
                for _ in 0..<6 { next() }
                for await (t, parts) in group {
                    if Task.isCancelled { group.cancelAll(); break }
                    done += 1
                    progress = Double(done) / Double(max(targets.count, 1))
                    status = L("Taranıyor: %@", prettyTitle(t.title))
                    let rule = rules[t.ruleIndex]
                    for (url, title, size) in parts where size > 0 {
                        let path = url.standardizedFileURL.path
                        guard !neverPaths.contains(path), !neverNames.contains(url.lastPathComponent), seen.insert(path).inserted, !FS.isProtected(url) else { continue }
                        var item = CleanItem(url: url, title: prettyTitle(title), group: rule.group,
                                             safety: safety(for: rule, owner: t.owner), size: size, selected: false,
                                             note: rule.note, permanentContents: { if case .trashContents = rule.mode { return true }; return false }(),
                                             owner: t.owner)
                        if Running.contains(t.owner, in: running) {
                            item.note = "Uygulama çalışıyor, kapatınca temizleyin"
                        } else {
                            item.selected = item.safety == .safe
                        }
                        found.append(item)
                    }
                    if done % 8 == 0 { items = sorted(found) }
                    next()
                }
            }
            if Task.isCancelled { return }
            items = sorted(found)
            status = L("Projeler ve sistem verileri aranıyor")
            let more = await withTaskCancellationHandler { await extras.value } onCancel: { extras.cancel() }
            if Task.isCancelled { return }
            for (e, size) in more where size > 0 {
                let path = e.url.standardizedFileURL.path
                guard !neverPaths.contains(path), !neverNames.contains(e.url.lastPathComponent),
                      seen.insert(path).inserted, !FS.isProtected(e.url) else { continue }
                var item = CleanItem(url: e.url, title: L(e.title), group: e.group, safety: e.safety, size: size,
                                     selected: false, note: e.note, owner: e.owner, action: e.action)
                if Running.contains(e.owner, in: running) {
                    item.note = "Uygulama çalışıyor, kapatınca temizleyin"
                } else {
                    item.selected = item.safety == .safe
                }
                found.append(item)
            }
            items = sorted(found)
            progress = 1
            phase = .review
        }
    }

    /// Ek kaynakları paralel tarar ve boyutu bilinmeyenleri ölçer.
    nonisolated fileprivate static func scanExtras() async -> [(ExtraItem, Int64)] {
        await withTaskGroup(of: [(ExtraItem, Int64)].self) { group in
            for source in ExtraScan.sources {
                group.addTask {
                    source().map { ($0, $0.size ?? FS.size(of: $0.url, cancelled: { Task.isCancelled })) }
                }
            }
            return await group.reduce(into: []) { $0 += $1 }
        }
    }

    nonisolated fileprivate static func collectTargets() -> [Target] {
        var out: [Target] = []
        for (i, rule) in rules.enumerated() {
            let base = FS.expand(rule.path)
            guard FS.exists(base) else { continue }
            switch rule.mode {
            case .whole, .trashContents:
                out.append(Target(ruleIndex: i, url: base, title: rule.title ?? base.lastPathComponent,
                                  owner: nil, splittable: false))
            case .eachChild:
                for c in FS.children(of: base) ?? [] where !skipNames.contains(c.lastPathComponent) {
                    let name = c.lastPathComponent
                    let owner = name.split(separator: ".").count >= 3
                        ? (name.hasSuffix(".binarycookies") ? String(name.dropLast(14)) : name)
                        : rule.path == "~/Library/Caches" ? name : nil
                    out.append(Target(ruleIndex: i, url: c, title: name, owner: owner, splittable: true))
                }
            case .perContainer(let sub):
                for c in FS.children(of: base) ?? [] where !skipNames.contains(c.lastPathComponent) {
                    let caches = c.appendingPathComponent(sub)
                    guard FS.isDirectory(caches), !Scanner.isSymlink(caches) else { continue }
                    let name = c.lastPathComponent
                    out.append(Target(ruleIndex: i, url: caches, title: name, owner: name, splittable: true))
                }
            case .electronCaches:
                for (u, title, app) in Scanner.electronCaches(in: base) {
                    out.append(Target(ruleIndex: i, url: u, title: title, owner: app, splittable: false))
                }
            }
        }
        return out
    }

    private func safety(for rule: Rule, owner: String?) -> Safety {
        // Apple'ın ~/Library/Caches altındaki kendi önbellekleri bazen etkin veri tutar.
        if case .eachChild = rule.mode, rule.path == "~/Library/Caches", owner?.hasPrefix("com.apple.") == true {
            return .review
        }
        return rule.safety
    }

    /// "com.firma.Uygulama › Cache" → "Uygulama › Cache"
    private func prettyTitle(_ title: String) -> String {
        var parts = title.components(separatedBy: " › ")
        guard let first = parts.first else { return title }
        parts[0] = appName(for: L(first))
        return parts.joined(separator: " › ")
    }

    private func appName(for id: String) -> String {
        if let c = nameCache[id] { return c }
        var name = id
        if id.split(separator: ".").count >= 3,
           let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            name = u.deletingPathExtension().lastPathComponent
        }
        nameCache[id] = name
        return name
    }

    private func sorted(_ list: [CleanItem]) -> [CleanItem] {
        var order: [String] = []
        for g in rules.map(\.group) + ExtraScan.groupOrder where !order.contains(g) { order.append(g) }
        return list.sorted {
            let a = order.firstIndex(of: $0.group) ?? 0, b = order.firstIndex(of: $1.group) ?? 0
            return a != b ? a < b : $0.size > $1.size
        }
    }

    func preset(_ kind: String) {
        for i in items.indices {
            switch kind {
            case "all": items[i].selected = items[i].safety != .blocked
            case "none": items[i].selected = false
            default: items[i].selected = items[i].safety == .safe && items[i].note?.contains("çalışıyor") != true
            }
        }
    }

    func neverClean(_ item: CleanItem) {
        NeverClean.add(item.url.path)
        items.removeAll { $0.id == item.id }
    }

    /// Bu adı taşıyan tüm klasörleri bir daha gösterme (ör. her projedeki "Cache").
    func neverCleanName(_ item: CleanItem) {
        let name = item.url.lastPathComponent
        NeverClean.addName(name)
        items.removeAll { $0.url.lastPathComponent == name }
    }

    func clean() {
        let selected = items.filter { $0.selected && $0.safety != .blocked }
        guard !selected.isEmpty else { return }
        phase = .cleaning
        progress = 0
        let toTrash = !Prefs.permanentCacheRemoval
        result = CleanResult(toTrash: toTrash)
        task = Task {
            let running = Running.identifiers()
            var admin: [(CleanItem, String)] = []
            for (n, item) in selected.enumerated() {
                if Task.isCancelled { result.cancelled = true; break }
                status = L("Temizleniyor: %@", item.title)
                progress = Double(n) / Double(selected.count)
                if Running.contains(item.owner, in: running) {
                    result.failures.append(.init(title: item.title, path: item.url.path, reason: L("Uygulama çalışıyor")))
                    continue
                }
                // Yönetici isteyenler sonda, tek parola sorusuyla topluca çalışır.
                if case .admin(let command) = item.action { admin.append((item, command)); continue }
                let failures = await Task.detached { Self.remove(item, toTrash: toTrash) }.value
                if failures.isEmpty {
                    result.freed += item.size
                    if item.action.isPermanent { result.permanentCount += 1 } else { result.count += 1 }
                } else {
                    result.failures.append(contentsOf: failures)
                }
            }
            if !admin.isEmpty, !result.cancelled {
                status = L("Sistem verileri temizleniyor")
                let commands = admin.map(\.1)
                let errors = await Task.detached { HelperTool.runBatch(commands) }.value
                for (item, command) in admin {
                    if let reason = errors[command] {
                        result.failures.append(.init(title: item.title, path: item.url.path, reason: reason))
                    } else {
                        result.freed += item.size
                        result.permanentCount += 1
                    }
                }
            }
            progress = 1
            phase = .done
        }
    }

    func cancel() { task?.cancel() }

    nonisolated private static func remove(_ item: CleanItem, toTrash: Bool) -> [CleanFailure] {
        let fm = FileManager.default
        var failures: [CleanFailure] = []
        func fail(_ url: URL, _ error: Error) {
            failures.append(.init(title: item.title, path: url.path, reason: FS.reason(for: error, url: url)))
        }
        if case .simulatorRuntime(let id) = item.action {
            let r = OptimizeEngine.shell("/usr/bin/xcrun", ["simctl", "runtime", "delete", id])
            if !r.ok {
                failures.append(.init(title: item.title, path: item.url.path,
                                      reason: r.error.isEmpty ? L("Komut başarısız oldu") : r.error))
            }
            return failures
        }
        if item.permanentContents {
            for c in FS.children(of: item.url) ?? [] {
                do { try fm.removeItem(at: c) } catch { fail(c, error) }
            }
            return failures
        }
        // Kapsayıcının Caches klasörünün kendisi kalmalı; yalnızca içi temizlenir.
        if item.url.lastPathComponent == "Caches" {
            for c in FS.children(of: item.url) ?? [] {
                do { if toTrash { try FS.trash(c) } else { try fm.removeItem(at: c) } } catch { fail(c, error) }
            }
            return failures
        }
        do {
            if toTrash { try FS.trash(item.url) } else { try fm.removeItem(at: item.url) }
        } catch {
            // Klasörün kendisi taşınamıyorsa (ör. kapsayıcının Caches klasörü) içini tek tek dene.
            if FS.isDirectory(item.url), let kids = FS.children(of: item.url) {
                for c in kids {
                    do { if toTrash { try FS.trash(c) } else { try fm.removeItem(at: c) } } catch { fail(c, error) }
                }
            } else {
                fail(item.url, error)
            }
        }
        return failures
    }
}

struct CleanView: View {
    @ObservedObject var model: CleanModel
    @AppStorage(Prefs.permanentCacheRemovalKey) private var permanent = false
    @State private var expanded: Set<UUID> = []

    var body: some View {
        VStack(spacing: 0) {
            switch model.phase {
            case .idle:
                Spacer()
                Hero(icon: "sparkles", title: L("Mac'inizi temizleyin"),
                     subtitle: L("Önbellekleri, günlükleri ve geliştirici artıklarını tarar.\nHiçbir şey siz onaylamadan silinmez."))
                Button(L("Taramayı Başlat")) { model.scan() }
                    .buttonStyle(.borderedProminent).controlSize(.large).padding(.top, 20)
                Spacer()
                DiskAccessBanner(text: L("Bazı önbellekler Tam Disk Erişimi olmadan okunamaz.")).padding()
            case .scanning:
                Spacer()
                Hero(icon: "sparkles", title: L("%@ bulundu", formatBytes(model.totalSize)), subtitle: model.status,
                     busy: true)
                ProgressView(value: model.progress).frame(width: 300).padding(.top, 16)
                Button(L("Durdur")) { model.cancel(); model.phase = .idle }.padding(.top, 8)
                Spacer()
            case .review:
                review
            case .cleaning:
                Spacer()
                Hero(icon: "trash", title: L("Temizleniyor"), subtitle: model.status, busy: true)
                ProgressView(value: model.progress).frame(width: 300).padding(.top, 16)
                Button(L("Durdur")) { model.cancel() }.padding(.top, 8)
                Spacer()
            case .done:
                done
            }
        }
        .navigationTitle(L("Temizle"))
    }

    private var review: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading) {
                    Text(L("%@ temizlenebilir", formatBytes(model.totalSize))).font(.title2.weight(.semibold))
                    Text(L("%@ seçili", formatBytes(model.selectedSize))).foregroundStyle(.secondary)
                }
                Spacer()
                Picker("", selection: Binding(get: { "" }, set: { model.preset($0) })) {
                    Text(L("Seçim…")).tag("")
                    Text(L("Önerilen")).tag("recommended")
                    Text(L("Tümü")).tag("all")
                    Text(L("Hiçbiri")).tag("none")
                }
                .frame(width: 130)
                Button { expanded = [] } label: { Image(systemName: "rectangle.compress.vertical") }
                    .help(L("Tümünü daralt"))
                Button { model.scan() } label: { Image(systemName: "arrow.clockwise") }.help(L("Yeniden tara"))
            }
            .padding()

            if model.items.isEmpty {
                Spacer()
                Text(L("Temizlenecek bir şey bulunamadı")).foregroundStyle(.secondary)
                Spacer()
            } else {
                List {
                    ForEach(model.groups, id: \.self) { group in
                        let idx = model.items.indices.filter { model.items[$0].group == group }
                        Section {
                            ForEach(idx, id: \.self) { i in row(i) }
                        } header: {
                            HStack {
                                Text(L(group))
                                Spacer()
                                let sel = idx.filter { model.items[$0].selected }.count
                                Text(L("%ld/%ld seçili", sel, idx.count)).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            Divider()
            HStack {
                Label(permanent ? L("Önbellekler kalıcı silinir") : L("Önbellekler Çöp Sepeti'ne taşınır (geri alınabilir)"),
                      systemImage: permanent ? "exclamationmark.triangle" : "trash")
                    .foregroundStyle(permanent ? .orange : .secondary)
                    .help(L("Ayarlar'dan değiştirilebilir"))
                if !permanent, model.selectedPermanentCount > 0 {
                    Label(L("%ld sistem öğesi kalıcı silinir", model.selectedPermanentCount),
                          systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                Spacer()
                Button(!permanent ? L("%@ Çöpe Taşı", formatBytes(model.selectedSize))
                                         : L("%@ Kalıcı Sil", formatBytes(model.selectedSize))) { model.clean() }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.selectedSize == 0)
            }
            .padding()
        }
    }

    private func row(_ i: Int) -> some View {
        let item = model.items[i]
        let isOpen = Binding(get: { expanded.contains(item.id) },
                             set: { if $0 { expanded.insert(item.id) } else { expanded.remove(item.id) } })
        return DisclosureGroup(isExpanded: isOpen) {
            if expanded.contains(item.id) {
                FileTree(url: item.url)
            }
        } label: {
            HStack {
                Toggle("", isOn: $model.items[i].selected).labelsHidden().disabled(item.safety == .blocked)
                Image(nsImage: IconCache.icon(item.url.path)).resizable().frame(width: 20, height: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title).lineLimit(1)
                    Text(item.note.map { L($0) } ?? item.url.path.replacingOccurrences(of: FS.home.path, with: "~"))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                SafetyBadge(safety: item.safety)
                Spacer()
                Text(formatBytes(item.size)).monospacedDigit().foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
            .contextMenu {
                Button(L("Finder'da Göster")) { FS.reveal(item.url) }
                Button(L("Yolu Kopyala")) { copyToPasteboard(item.url.path) }
                Divider()
                Button(L("Bunu Bir Daha Temizleme")) { model.neverClean(item) }
                Button(L("“%@” Adlı Hiçbir Klasörü Temizleme", item.url.lastPathComponent)) { model.neverCleanName(item) }
            }
            .help(item.url.path)
        }
    }

    private var done: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 20)
            Hero(icon: model.result.failures.isEmpty ? "checkmark" : "exclamationmark",
                 title: L("%@ temizlendi", formatBytes(model.result.freed)),
                 subtitle: (model.result.toTrash
                     ? L("%ld öğe Çöp Sepeti'ne taşındı. Yer, Çöp Sepeti boşaltılınca açılır.", model.result.count)
                     : L("%ld öğe kalıcı olarak silindi.", model.result.count))
                     + (model.result.toTrash && model.result.permanentCount > 0
                        ? "\n" + L("%ld sistem öğesi kalıcı olarak silindi.", model.result.permanentCount) : "")
                     + (model.result.cancelled ? "\n" + L("İşlem durduruldu.") : ""))
            if !model.result.failures.isEmpty {
                List {
                    Section(L("Temizlenemeyenler (%ld)", model.result.failures.count)) {
                        ForEach(model.result.failures) { f in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(f.title)
                                    Text(f.path).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                Text(f.reason).foregroundStyle(.orange)
                            }
                            .contextMenu { Button(L("Finder'da Göster")) { FS.reveal(URL(fileURLWithPath: f.path)) } }
                        }
                    }
                }
                .frame(maxHeight: 260)
                .padding()
            }
            Button(L("Yeniden Tara")) { model.scan() }.buttonStyle(.borderedProminent).padding()
            Spacer(minLength: 20)
        }
    }
}

// MARK: - Silinecek içeriğin alt ağacı

/// Bir klasörün içeriğini boyuta göre sıralı, açılıp kapanabilir ağaç olarak gösterir.
struct FileTree: View {
    let url: URL
    @State private var entries: [TreeEntry]?
    @State private var showAll = false
    private let pageSize = 50

    struct TreeEntry: Identifiable {
        var id: String { url.path }
        let url: URL
        let isDir: Bool
        var size: Int64?
    }

    var body: some View {
        Group {
            if let entries {
                if entries.isEmpty {
                    Text(L("Boş klasör")).font(.caption).foregroundStyle(.secondary)
                }
                ForEach(showAll ? entries : Array(entries.prefix(pageSize))) { e in
                    if e.isDir {
                        FolderNode(entry: e)
                    } else {
                        TreeRow(entry: e)
                    }
                }
                if entries.count > pageSize && !showAll {
                    Button(L("%ld öğe daha göster", entries.count - pageSize)) { showAll = true }
                        .buttonStyle(.link).font(.caption)
                }
            } else {
                HStack { ProgressView().controlSize(.mini); Text(L("Okunuyor…")).font(.caption) }
            }
        }
        .task(id: url) { await load() }
    }

    private func load() async {
        guard FS.isDirectory(url) else {
            entries = [TreeEntry(url: url, isDir: false, size: FS.size(of: url))]
            return
        }
        let kids = (FS.children(of: url) ?? []).filter { $0.lastPathComponent != ".DS_Store" }
        var list = kids.map { u in
            let v = try? u.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey])
            let dir = v?.isDirectory == true && v?.isSymbolicLink != true && v?.isPackage != true
            return TreeEntry(url: u, isDir: dir, size: nil)
        }
        entries = list
        // Boyutları ölç; büyükler üste gelsin.
        for i in list.indices {
            if Task.isCancelled { return }
            list[i].size = await FS.sizeAsync(of: list[i].url)
            if i % 20 == 19 || i == list.count - 1 {
                entries = list.sorted { ($0.size ?? -1) > ($1.size ?? -1) }
            }
        }
    }

    struct FolderNode: View {
        let entry: TreeEntry
        @State private var open = false

        var body: some View {
            DisclosureGroup(isExpanded: $open) {
                if open { FileTree(url: entry.url) }
            } label: {
                TreeRow(entry: entry)
            }
        }
    }

    struct TreeRow: View {
        let entry: TreeEntry

        var body: some View {
            HStack(spacing: 6) {
                Image(nsImage: IconCache.icon(entry.url.path)).resizable().frame(width: 16, height: 16)
                Text(entry.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                Spacer()
                if let s = entry.size {
                    Text(formatBytes(s)).font(.callout).monospacedDigit().foregroundStyle(.secondary)
                } else {
                    ProgressView().controlSize(.mini)
                }
            }
            .font(.callout)
            .contextMenu {
                Button(L("Finder'da Göster")) { FS.reveal(entry.url) }
                Button(L("Yolu Kopyala")) { copyToPasteboard(entry.url.path) }
            }
            .help(entry.url.path)
        }
    }
}

func copyToPasteboard(_ s: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(s, forType: .string)
}

// MARK: - Komut satırı raporu (Supurge --scan): tarayıcıyı arayüzsüz doğrulamak için.

enum CleanCLI {
    /// Temizle sayfasının kullandığı modelin sonucu: gruplar, seçimler ve notlar. Hiçbir şey silmez.
    @MainActor static func reportModel() {
        let model = CleanModel()
        let start = Date()
        model.scan()
        while model.phase == .scanning, Date().timeIntervalSince(start) < 120 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        print("Toplam \(formatBytes(model.totalSize)) · seçili \(formatBytes(model.selectedSize)) · \(model.items.count) öğe · "
              + "kalıcı seçili \(model.selectedPermanentCount) · \(Int(Date().timeIntervalSince(start))) sn")
        for g in model.groups {
            print("== \(L(g))")
            for i in model.items where i.group == g {
                print(" \(i.selected ? "[x]" : "[ ]") \(formatBytes(i.size)) · \(i.title) · \(i.safety) · \(i.note.map { L($0) } ?? i.url.path)")
            }
        }
    }

    static func report(limit: Int = 80) {
        let targets = CleanModel.debugTargets()
        var rows: [(String, Int64, String)] = []
        for t in targets {
            let node = Scanner.tree(t.url, depth: 0, maxDepth: t.splittable ? maxSplitDepth : 0, cancelled: { false })
            let parts = t.splittable ? Scanner.split(node, title: t.title) : [(t.url, t.title, node.size)]
            for (u, title, size) in parts where size > 0 {
                rows.append((rules[t.ruleIndex].group, size, title + "  [" + u.path + "]"))
            }
        }
        for source in ExtraScan.sources {
            for e in source() {
                let size = e.size ?? FS.size(of: e.url)
                if size > 0 { rows.append((e.group, size, e.title + "  [" + e.url.path + "]")) }
            }
        }
        rows.sort { $0.1 > $1.1 }
        let total = rows.filter { $0.0 != ExtraScan.separate }.reduce(0) { $0 + $1.1 }
        for (g, list) in Dictionary(grouping: rows, by: \.0).sorted(by: { $0.key < $1.key }) {
            print("  \(g): \(formatBytes(list.reduce(0) { $0 + $1.1 })) · \(list.count)")
        }
        print("Toplam: \(formatBytes(total)) · \(rows.count) öğe")
        for r in rows.prefix(limit) { print(formatBytes(r.1).padding(toLength: 10, withPad: " ", startingAt: 0), r.0, "·", r.2) }
    }
}

extension CleanModel {
    nonisolated fileprivate static func debugTargets() -> [Target] { collectTargets() }
}
