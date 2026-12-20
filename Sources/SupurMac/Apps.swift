import AppKit
import SwiftUI

struct AppEntry: Identifiable, Hashable {
    var id: String { url.path }
    let url: URL
    let name: String
    let bundleID: String
    let version: String
    var size: Int64?
    var lastUsed: Date?

    static func == (a: AppEntry, b: AppEntry) -> Bool { a.id == b.id && a.size == b.size }
    func hash(into h: inout Hasher) { h.combine(id) }
}

struct Remnant: Identifiable {
    var id: String { url.path }
    let url: URL
    let kind: String
    let safety: Safety
    var size: Int64
    var selected: Bool
}

struct UninstallReport {
    var appName = ""
    var appRemoved = false
    var freed: Int64 = 0
    var removed = 0
    var failures: [CleanFailure] = []
}

@MainActor
final class AppsModel: ObservableObject {
    enum Sort: String, CaseIterable { case name = "Ada göre", size = "Boyuta göre", used = "Son kullanıma göre" }

    @Published var apps: [AppEntry] = []
    @Published var loading = false
    /// Arka planda yüklenen uygulama ikonları; gelene kadar genel uygulama ikonu gösterilir.
    @Published var icons: [String: NSImage] = [:]
    static let placeholderIcon = NSWorkspace.shared.icon(for: .applicationBundle)
    @Published var search = ""
    @Published var sort: Sort = .name
    @Published var selection: AppEntry.ID?
    @Published var remnants: [Remnant] = []
    @Published var scanningRemnants = false
    @Published var removeApp = true
    @Published var busy = false
    @Published var status = ""
    @Published var report: UninstallReport?
    @Published var runningPrompt: AppEntry?
    @Published var summary: String?

    private var remnantTask: Task<Void, Never>?

    var visible: [AppEntry] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        let list = q.isEmpty ? apps : apps.filter { $0.name.lowercased().contains(q) || $0.bundleID.lowercased().contains(q) }
        switch sort {
        case .name: return list.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        case .size: return list.sorted { ($0.size ?? -1) > ($1.size ?? -1) }
        case .used: return list.sorted { ($0.lastUsed ?? .distantPast) < ($1.lastUsed ?? .distantPast) }
        }
    }

    var selectedApp: AppEntry? { apps.first { $0.id == selection } }

    func load() {
        guard !loading else { return }
        loading = true
        Task {
            let found = await Task.detached { Self.findApps() }.value
            apps = found
            loading = false
            // İkonları aynı anda yükle, tek seferde yansıt.
            let loaded = await Task.detached(priority: .userInitiated) { () -> [String: NSImage] in
                var out: [String: NSImage] = [:]
                let lock = NSLock()
                DispatchQueue.concurrentPerform(iterations: found.count) { i in
                    let img = IconCache.icon(found[i].url.path)
                    lock.lock(); out[found[i].id] = img; lock.unlock()
                }
                return out
            }.value
            icons = loaded
            // Boyutları arka planda ölç, aynı anda en fazla 4 uygulama.
            await withTaskGroup(of: (String, Int64).self) { group in
                var it = found.makeIterator()
                func next() {
                    if let a = it.next() { group.addTask { (a.id, await FS.sizeAsync(of: a.url)) } }
                }
                for _ in 0..<4 { next() }
                // Sonuçları biriktirip en fazla 0,3 sn'de bir yansıt; her sonuçta listeyi yeniden çizme.
                var pending: [String: Int64] = [:]
                var last = Date()
                for await (id, size) in group {
                    pending[id] = size
                    if Date().timeIntervalSince(last) > 0.3 {
                        applySizes(pending); pending = [:]; last = Date()
                    }
                    next()
                }
                applySizes(pending)
            }
        }
    }

    private func applySizes(_ sizes: [String: Int64]) {
        guard !sizes.isEmpty else { return }
        var list = apps
        for (id, size) in sizes {
            if let i = list.firstIndex(where: { $0.id == id }) { list[i].size = size }
        }
        apps = list  // tek yayın, tek yeniden çizim
    }

    nonisolated static func debugFindApps() -> [AppEntry] { findApps() }

    nonisolated private static func findApps() -> [AppEntry] {
        let roots = [URL(fileURLWithPath: "/Applications"), FS.home.appendingPathComponent("Applications")]
        var bundles: [URL] = []
        for root in roots {
            for c in FS.children(of: root) ?? [] {
                if c.pathExtension == "app" {
                    bundles.append(c)
                } else if FS.isDirectory(c), c.pathExtension.isEmpty {
                    // Bir alt klasör düzeyi (ör. /Applications/Adobe X/X.app)
                    bundles += (FS.children(of: c) ?? []).filter { $0.pathExtension == "app" }
                }
            }
        }
        var seen = Set<String>()
        var result: [AppEntry] = []
        for url in bundles {
            guard let b = Bundle(url: url), let id = b.bundleIdentifier else { continue }
            if id.hasPrefix("com.apple.") || id.hasPrefix("local.supurmac") { continue }
            if !seen.insert(url.path).inserted { continue }
            let name = (b.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (b.object(forInfoDictionaryKey: "CFBundleName") as? String)
                ?? url.deletingPathExtension().lastPathComponent
            let version = (b.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? ""
            let used = NSMetadataItem(url: url)?.value(forAttribute: "kMDItemLastUsedDate") as? Date
            result.append(AppEntry(url: url, name: name, bundleID: id, version: version, lastUsed: used))
        }
        return result
    }

    func select(_ id: AppEntry.ID?) {
        selection = id
        remnants = []
        remnantTask?.cancel()
        guard let app = selectedApp else { return }
        scanningRemnants = true
        remnantTask = Task {
            let found = await Task.detached { Self.findRemnants(for: app) }.value
            if Task.isCancelled { return }
            remnants = found
            scanningRemnants = false
            for r in found {
                let size = await FS.sizeAsync(of: r.url)
                if Task.isCancelled { return }
                if let i = remnants.firstIndex(where: { $0.id == r.id }) { remnants[i].size = size }
            }
        }
    }

    /// Uygulamaya ait artıkları bulur: ~/Library, ana klasördeki yapılandırma klasörleri ve /Library.
    /// Paket kimliğiyle eşleşenler güvenli; adla eşleşenler ve kullanıcı verisi "gözden geçir" olarak işaretlenir.
    nonisolated static func findRemnants(for app: AppEntry) -> [Remnant] {
        let fm = FileManager.default
        let lib = FS.library
        let sysLib = URL(fileURLWithPath: "/Library")
        let lid = app.bundleID.lowercased()
        let info = NSDictionary(contentsOf: app.url.appendingPathComponent("Contents/Info.plist"))
        let executable = (info?["CFBundleExecutable"] as? String) ?? ""

        // Ad varyantları: "Visual Studio Code" → visual studio code, visualstudiocode, visual-studio-code
        let generic: Set<String> = ["google", "microsoft", "adobe", "apple", "mozilla", "electron", "helper", "update",
                                    "updater", "app", "application", "data", "cache", "caches", "config", "settings",
                                    "tools", "user", "shared", "common", "launcher", "main", "default", "code"]
        let cliTools = Self.commandLineTools()
        // Çalıştırılabilir dosya adı, aynı adlı bir komut satırı aracı yoksa kullanılır
        // ("Claude Code URL Handler"ın çalıştırılabiliri "claude" CLI ile çakışır).
        var sources = [app.url.deletingPathExtension().lastPathComponent, app.name]
        if !executable.isEmpty, !cliTools.contains(executable.lowercased()) { sources.append(executable) }
        var names = Set<String>()
        for raw in sources {
            let n = raw.lowercased().trimmingCharacters(in: .whitespaces)
            guard n.count >= 4 else { continue }
            names.insert(n)
            names.insert(n.replacingOccurrences(of: " ", with: ""))
            names.insert(n.replacingOccurrences(of: " ", with: "-"))
            names.insert(n.replacingOccurrences(of: " ", with: "_"))
        }
        // Paket kimliğinin son parçası da ad sayılır: com.openai.codex → "codex", org.filezilla-project.filezilla → "filezilla"
        let weakLast: Set<String> = ["desktop", "client", "macos", "agent", "player", "editor", "studio", "browser",
                                     "viewer", "manager", "assistant", "mobile", "pro", "lite", "beta"]
        if let last = lid.split(separator: ".").last, last.count >= 5, !weakLast.contains(String(last)) {
            names.insert(String(last))
        }
        names.subtract(generic)
        let unixNames = names

        var out: [String: Remnant] = [:]
        func add(_ url: URL, _ kind: String, _ safety: Safety) {
            let path = url.standardizedFileURL.path
            guard out[path] == nil, fm.fileExists(atPath: path), !FS.isProtected(url),
                  !path.hasPrefix(app.url.path) else { return }
            out[path] = Remnant(url: url, kind: kind, safety: safety, size: 0, selected: safety == .safe)
        }
        func isID(_ fileName: String) -> Bool {
            let n = fileName.lowercased()
            let stem = (n as NSString).deletingPathExtension
            return n == lid || stem == lid || n.hasPrefix(lid + ".")
        }
        func isName(_ fileName: String) -> Bool { names.contains(fileName.lowercased()) }
        func isUnixName(_ fileName: String) -> Bool { unixNames.contains(fileName.lowercased()) }
        /// ~/.config, ~/.foo gibi klasörler: aynı adlı bir komut satırı aracı varsa ona aittir, dokunma.
        func addUnix(_ url: URL, _ matched: String, _ kind: String, _ safety: Safety) {
            let key = matched.lowercased().replacingOccurrences(of: ".", with: "")
            if cliTools.contains(key) {
                add(url, "Komut satırı aracıyla paylaşılıyor", .blocked)
            } else {
                add(url, kind, safety)
            }
        }

        /// Bir klasörün doğrudan içeriğini paket kimliği ve (isteğe bağlı) ada göre tara.
        func scan(_ base: URL, _ kind: String, id idSafety: Safety, name nameSafety: Safety? = nil) {
            for c in FS.children(of: base) ?? [] {
                if isID(c.lastPathComponent) { add(c, kind, idSafety) }
                else if let ns = nameSafety, isName(c.lastPathComponent) { add(c, kind, ns) }
            }
        }

        // ~/Library
        scan(lib.appendingPathComponent("Application Support"), "Uygulama verisi", id: .review, name: .review)
        scan(lib.appendingPathComponent("Caches"), "Önbellek", id: .safe, name: .safe)
        scan(lib.appendingPathComponent("Preferences"), "Tercihler", id: .safe)
        scan(lib.appendingPathComponent("Preferences/ByHost"), "Tercihler", id: .safe)
        scan(lib.appendingPathComponent("Containers"), "Kapsayıcı", id: .review)
        scan(lib.appendingPathComponent("Saved Application State"), "Kayıtlı durum", id: .safe)
        scan(lib.appendingPathComponent("HTTPStorages"), "Web depolama", id: .safe)
        scan(lib.appendingPathComponent("WebKit"), "Web verisi", id: .safe)
        scan(lib.appendingPathComponent("Cookies"), "Çerezler", id: .safe)
        scan(lib.appendingPathComponent("Logs"), "Günlük", id: .safe, name: .safe)
        scan(lib.appendingPathComponent("Application Scripts"), "Uygulama betikleri", id: .safe)
        scan(lib.appendingPathComponent("LaunchAgents"), "Arka plan görevi", id: .safe)

        // Şirket klasörü içindeki uygulama klasörü: ~/Library/Application Support/Firma/Uygulama
        for company in FS.children(of: lib.appendingPathComponent("Application Support")) ?? []
        where FS.isDirectory(company) && !isID(company.lastPathComponent) && !isName(company.lastPathComponent) {
            for c in FS.children(of: company) ?? [] where isName(c.lastPathComponent) || isID(c.lastPathComponent) {
                add(c, "Uygulama verisi", .review)
            }
        }

        // Grup kapsayıcıları: TAKIM.com.firma.uygulama; başka uygulamalarla paylaşılabilir.
        for c in FS.children(of: lib.appendingPathComponent("Group Containers")) ?? [] {
            let n = c.lastPathComponent.lowercased()
            if n.hasSuffix("." + lid) || n == "group." + lid { add(c, "Grup kapsayıcı", .review) }
        }

        // Çökme raporları: Uygulama-2026-…ips, Uygulama_2026-…crash
        for dir in [lib.appendingPathComponent("Logs/DiagnosticReports"),
                    lib.appendingPathComponent("Application Support/CrashReporter")] {
            for c in FS.children(of: dir) ?? [] {
                let n = c.lastPathComponent.lowercased()
                if names.contains(where: { n.hasPrefix($0 + "-") || n.hasPrefix($0 + "_") || n.hasPrefix($0 + ".") }) {
                    add(c, "Çökme raporu", .safe)
                }
            }
        }

        // Eklentiler: içindeki Info.plist'in paket kimliği uygulamanınkiyle başlıyorsa
        let pluginDirs = ["Internet Plug-Ins", "QuickLook", "Services", "PreferencePanes", "Screen Savers", "Spotlight",
                          "Audio/Plug-Ins/Components", "Audio/Plug-Ins/VST", "Audio/Plug-Ins/VST3", "Audio/Plug-Ins/HAL",
                          "Input Methods", "Mail/Bundles", "Address Book Plug-Ins", "ColorPickers", "Automator"]
        for root in [lib, sysLib] {
            for d in pluginDirs {
                for c in FS.children(of: root.appendingPathComponent(d)) ?? [] {
                    let pid = (NSDictionary(contentsOf: c.appendingPathComponent("Contents/Info.plist"))?["CFBundleIdentifier"]
                               as? String)?.lowercased()
                    if let pid, pid == lid || pid.hasPrefix(lid + ".") || isID(c.lastPathComponent) {
                        add(c, root == lib ? "Eklenti" : "Sistem eklentisi", .safe)
                    }
                }
            }
        }

        // Başlangıç ögeleri: plist içindeki Label paket kimliğiyle başlıyorsa
        for (dir, kind) in [(lib.appendingPathComponent("LaunchAgents"), "Arka plan görevi"),
                            (sysLib.appendingPathComponent("LaunchAgents"), "Sistem görevi"),
                            (sysLib.appendingPathComponent("LaunchDaemons"), "Sistem görevi")] {
            for c in FS.children(of: dir) ?? [] where c.pathExtension == "plist" {
                if isID(c.lastPathComponent) {
                    add(c, kind, .safe)
                } else if let label = (NSDictionary(contentsOf: c)?["Label"] as? String)?.lowercased(),
                          label == lid || label.hasPrefix(lid + ".") {
                    add(c, kind, .safe)
                }
            }
        }

        // Ana klasördeki yapılandırma ve veri klasörleri (Unix tarzı)
        let home = FS.home
        for c in FS.children(of: home.appendingPathComponent(".config")) ?? []
        where isUnixName(c.lastPathComponent) || isID(c.lastPathComponent) {
            addUnix(c, c.lastPathComponent, "Yapılandırma", .review)
        }
        for c in FS.children(of: home) ?? [] where c.lastPathComponent.hasPrefix(".") {
            let n = String(c.lastPathComponent.dropFirst())
            if isUnixName(n) || isID(n) { addUnix(c, n, "Yapılandırma", .review) }
        }
        for sub in [".cache", ".local/share", ".local/state"] {
            for c in FS.children(of: home.appendingPathComponent(sub)) ?? []
            where isUnixName(c.lastPathComponent) || isID(c.lastPathComponent) {
                addUnix(c, c.lastPathComponent, sub == ".cache" ? "Önbellek" : "Uygulama verisi",
                        sub == ".cache" ? .safe : .review)
            }
        }

        // /Library (yönetici izni gerekir; silerken macOS parola sorar)
        scan(sysLib.appendingPathComponent("Application Support"), "Sistem verisi", id: .review, name: .review)
        scan(sysLib.appendingPathComponent("Caches"), "Sistem önbelleği", id: .safe)
        scan(sysLib.appendingPathComponent("Preferences"), "Sistem tercihleri", id: .safe)
        scan(sysLib.appendingPathComponent("PrivilegedHelperTools"), "Yardımcı araç", id: .safe)
        scan(sysLib.appendingPathComponent("Logs"), "Sistem günlüğü", id: .safe, name: .safe)

        // Kurulum kayıtları (.pkg ile kurulan uygulamalar)
        for c in FS.children(of: URL(fileURLWithPath: "/private/var/db/receipts")) ?? [] {
            let n = c.lastPathComponent.lowercased()
            if n.hasPrefix(lid + ".") || n.hasPrefix(lid + "pkg") { add(c, "Kurulum kaydı", .review) }
        }

        let order = ["Uygulama verisi", "Kapsayıcı", "Grup kapsayıcı", "Önbellek", "Tercihler", "Yapılandırma"]
        return out.values.sorted {
            let a = order.firstIndex(of: $0.kind) ?? 99, b = order.firstIndex(of: $1.kind) ?? 99
            return a != b ? a < b : ($0.kind == $1.kind ? $0.url.path < $1.url.path : $0.kind < $1.kind)
        }
    }

    /// PATH'teki yaygın klasörlerde kurulu komut satırı araçlarının adları (küçük harf).
    nonisolated static func commandLineTools() -> Set<String> {
        let home = FS.home.path
        let dirs = ["/usr/local/bin", "/opt/homebrew/bin", "\(home)/.local/bin", "\(home)/.npm-global/bin",
                    "\(home)/.bun/bin", "\(home)/.cargo/bin", "\(home)/go/bin", "\(home)/bin"]
            + (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        var out = Set<String>()
        for d in Set(dirs) where !d.hasPrefix("/System") && d != "/usr/bin" && d != "/bin" && d != "/usr/sbin" && d != "/sbin" {
            for n in (try? FileManager.default.contentsOfDirectory(atPath: d)) ?? [] { out.insert(n.lowercased()) }
        }
        // nvm/npm global kurulumları
        for n in (try? FileManager.default.contentsOfDirectory(atPath: "\(home)/.nvm/versions/node")) ?? [] {
            for b in (try? FileManager.default.contentsOfDirectory(atPath: "\(home)/.nvm/versions/node/\(n)/bin")) ?? [] {
                out.insert(b.lowercased())
            }
        }
        return out
    }

    /// Ana klasör dışındaki (sistem) öğeler için Finder üzerinden çöpe taşıma; gerekirse yönetici parolası istenir.
    nonisolated static func needsFinder(_ url: URL) -> Bool { !url.path.hasPrefix(FS.home.path + "/") }

    var selectedBytes: Int64 {
        remnants.filter(\.selected).reduce(0) { $0 + $1.size } + (removeApp ? (selectedApp?.size ?? 0) : 0)
    }

    func uninstallTapped() {
        guard let app = selectedApp else { return }
        if removeApp, !Running.apps(withBundleID: app.bundleID).isEmpty {
            runningPrompt = app
        } else {
            uninstall(app, quitFirst: false)
        }
    }

    func uninstall(_ app: AppEntry, quitFirst: Bool, force: Bool = false) {
        runningPrompt = nil
        busy = true
        summary = nil
        let chosen = remnants.filter { $0.selected && $0.safety != .blocked }
        let alsoApp = removeApp
        Task {
            var rep = UninstallReport(appName: app.name)
            if quitFirst {
                status = L("%@ kapatılıyor", app.name)
                let ok = await Running.quit(app.bundleID, force: force)
                if !ok {
                    rep.failures.append(.init(title: app.name, path: app.url.path, reason: L("Uygulama kapanmadı")))
                    finish(rep, app: app)
                    return
                }
            }
            if alsoApp {
                status = L("%@ kaldırılıyor", app.name)
                do {
                    // NSWorkspace gerekirse yönetici parolası ister.
                    _ = try await NSWorkspace.shared.recycle([app.url])
                    rep.appRemoved = true
                    rep.freed += app.size ?? 0
                } catch {
                    rep.failures.append(.init(title: app.name, path: app.url.path,
                                              reason: FS.reason(for: error, url: app.url)))
                }
            }
            status = L("%@ verileri temizleniyor", app.name)
            // Ana klasördekiler doğrudan; başarısız olanlar ve /Library öğeleri tek seferde Finder ile
            // (macOS gerekirse yönetici parolasını bir kez sorar).
            var viaFinder: [Remnant] = []
            for r in chosen {
                if Self.needsFinder(r.url) { viaFinder.append(r); continue }
                let ok = await Task.detached { (try? FS.trash(r.url)) != nil }.value
                if ok { rep.removed += 1; rep.freed += r.size } else { viaFinder.append(r) }
            }
            if !viaFinder.isEmpty {
                status = L("Yönetici izni gerekebilir")
                for r in viaFinder {
                    do {
                        _ = try await NSWorkspace.shared.recycle([r.url])
                        rep.removed += 1; rep.freed += r.size
                    } catch {
                        rep.failures.append(.init(title: L(r.kind), path: r.url.path, reason: FS.reason(for: error, url: r.url)))
                        // Kullanıcı parola penceresini iptal ettiyse kalanları zorlamayalım.
                        if (error as NSError).code == NSUserCancelledError { break }
                    }
                }
            }
            finish(rep, app: app)
        }
    }

    private func finish(_ rep: UninstallReport, app: AppEntry) {
        // Hızlı kaldırmada sonuç penceresi yerine alt satırda kısa özet; hata varsa yine pencere açılır.
        if Prefs.quickUninstall && rep.failures.isEmpty {
            summary = (rep.appRemoved ? L("%@ kaldırıldı", rep.appName) : L("%@ verileri temizlendi", rep.appName))
                + " · " + formatBytes(rep.freed)
        } else {
            report = rep
        }
        busy = false
        status = ""
        if rep.appRemoved {
            apps.removeAll { $0.id == app.id }
            selection = nil
            remnants = []
        } else {
            select(app.id)
        }
    }
}

struct AppsView: View {
    @ObservedObject var model: AppsModel

    var body: some View {
        HSplitView {
            list.frame(minWidth: 300, idealWidth: 360)
            detail.frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle(L("Uygulamalar"))
        .onAppear { if model.apps.isEmpty { model.load() } }
        .alert(item: Binding(get: { model.runningPrompt }, set: { model.runningPrompt = $0 })) { app in
            Alert(title: Text(L("%@ çalışıyor", app.name)),
                  message: Text(L("%@ önce kapatılacak, sonra Çöp Sepeti'ne taşınacak. Kaydedilmemiş değişiklikler kaybolabilir.", app.name)),
                  primaryButton: .default(Text(L("Kapat ve Kaldır"))) { model.uninstall(app, quitFirst: true) },
                  secondaryButton: .cancel(Text(L("Vazgeç"))))
        }
        .sheet(isPresented: Binding(get: { model.report != nil }, set: { if !$0 { model.report = nil } })) {
            if let r = model.report { ReportSheet(report: r) { model.report = nil } }
        }
    }

    private var list: some View {
        VStack(spacing: 0) {
            HStack {
                TextField(L("Ara"), text: $model.search).textFieldStyle(.roundedBorder)
                Picker("", selection: $model.sort) {
                    ForEach(AppsModel.Sort.allCases, id: \.self) { Text(L($0.rawValue)).tag($0) }
                }
                .labelsHidden().frame(width: 150)
            }
            .padding(10)
            if model.loading {
                Spacer(); ProgressView(L("Uygulamalar bulunuyor")); Spacer()
            } else {
                List(model.visible, selection: Binding(get: { model.selection }, set: { model.select($0) })) { app in
                    HStack {
                        Image(nsImage: model.icons[app.id] ?? AppsModel.placeholderIcon)
                            .resizable().frame(width: 28, height: 28)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(app.name).lineLimit(1)
                            Text(app.lastUsed.map { L("açıldı %@", $0.formatted(Date.RelativeFormatStyle(presentation: .named).locale(Lang.locale))) }
                                 ?? L("hiç açılmadı"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let s = app.size {
                            Text(formatBytes(s)).monospacedDigit().foregroundStyle(.secondary)
                        } else {
                            ProgressView().controlSize(.mini)
                        }
                    }
                    .tag(app.id)
                    .contextMenu { Button(L("Finder'da Göster")) { FS.reveal(app.url) } }
                }
            }
            Divider()
            HStack {
                Text(L("%ld uygulama", model.apps.count)).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button { model.apps = []; model.load() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).help(L("Yenile"))
            }
            .padding(8)
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let app = model.selectedApp {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 14) {
                    Image(nsImage: IconCache.icon(app.url.path)).resizable().frame(width: 64, height: 64)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(app.name).font(.title2.weight(.semibold))
                        Text("\(app.version) · \(app.bundleID)").foregroundStyle(.secondary).textSelection(.enabled)
                        Text(app.url.path).font(.caption).foregroundStyle(.tertiary).lineLimit(1)
                    }
                }
                .padding()
                DiskAccessBanner(text: L("Tüm konumları kontrol etmek için disk erişimi verin.")).padding(.horizontal)
                List {
                    Section {
                        Toggle(isOn: $model.removeApp) {
                            HStack {
                                Text(L("Uygulamanın kendisi"))
                                Spacer()
                                Text(app.size.map(formatBytes) ?? "…").foregroundStyle(.secondary)
                            }
                        }
                    }
                    Section {
                        if model.scanningRemnants {
                            ProgressView().frame(maxWidth: .infinity)
                        } else if model.remnants.isEmpty {
                            Text(L("Artık dosya bulunamadı")).foregroundStyle(.secondary)
                        }
                        ForEach($model.remnants) { $r in
                            Toggle(isOn: $r.selected) {
                                HStack {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(L(r.kind))
                                        Text(r.url.path.replacingOccurrences(of: FS.home.path, with: "~"))
                                            .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                    }
                                    SafetyBadge(safety: r.safety)
                                    Spacer()
                                    Text(r.size > 0 ? formatBytes(r.size) : L("Boş")).monospacedDigit().foregroundStyle(.secondary)
                                }
                            }
                            .disabled(r.safety == .blocked)
                            .help(r.safety == .blocked ? L("Aynı adlı bir komut satırı aracı bu klasörü kullanıyor; korunur") : r.url.path)
                            .contextMenu { Button(L("Finder'da Göster")) { FS.reveal(r.url) } }
                        }
                    } header: {
                        HStack {
                            Text(L("Artıklar"))
                            Spacer()
                            Button(L("Kullanıcı verisini de sil")) {
                                for i in model.remnants.indices where model.remnants[i].safety != .blocked { model.remnants[i].selected = true }
                            }.buttonStyle(.link).font(.caption)
                        }
                    }
                }
                Divider()
                HStack {
                    if model.busy {
                        ProgressView().controlSize(.small); Text(model.status).foregroundStyle(.secondary)
                    } else if let s = model.summary {
                        Label(s, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                    Spacer()
                    Button(model.removeApp ? L("Kaldır (%@)", formatBytes(model.selectedBytes))
                                           : L("Yalnızca Verileri Temizle (%@)", formatBytes(model.selectedBytes))) {
                        model.uninstallTapped()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.busy || (!model.removeApp && !model.remnants.contains { $0.selected }))
                }
                .padding()
            }
        } else {
            VStack {
                Spacer()
                Hero(icon: "square.grid.2x2", title: L("Bir uygulama seçin"),
                     subtitle: L("Uygulama ve ~/Library'deki artıkları birlikte Çöp Sepeti'ne taşınır."))
                if let s = model.summary {
                    Label(s, systemImage: "checkmark.circle.fill").foregroundStyle(.green).padding(.top, 12)
                }
                Spacer()
            }
            .frame(maxWidth: .infinity)
        }
    }
}

struct ReportSheet: View {
    let report: UninstallReport
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(report.appRemoved ? L("%@ kaldırıldı", report.appName) : L("%@ verileri temizlendi", report.appName))
                .font(.title2.weight(.semibold))
            Text(L("%@ toplam · %ld artık Çöp Sepeti'ne taşındı", formatBytes(report.freed), report.removed))
                .foregroundStyle(.secondary)
            if !report.failures.isEmpty {
                Text(L("Kaldırılamayanlar")).font(.headline)
                ForEach(report.failures) { f in
                    HStack {
                        Text(f.path.replacingOccurrences(of: FS.home.path, with: "~")).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(f.reason).foregroundStyle(.orange)
                    }
                    .font(.callout)
                }
            }
            HStack { Spacer(); Button(L("Tamam"), action: close).keyboardShortcut(.defaultAction) }
        }
        .padding(20)
        .frame(width: 460)
    }
}
