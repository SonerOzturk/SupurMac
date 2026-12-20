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
            // Boyutları arka planda ölç, aynı anda en fazla 4 uygulama.
            await withTaskGroup(of: (String, Int64).self) { group in
                var it = found.makeIterator()
                func next() {
                    if let a = it.next() { group.addTask { (a.id, await FS.sizeAsync(of: a.url)) } }
                }
                for _ in 0..<4 { next() }
                for await (id, size) in group {
                    if let i = apps.firstIndex(where: { $0.id == id }) { apps[i].size = size }
                    next()
                }
            }
        }
    }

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

    /// Uygulamaya ait ~/Library artıklarını paket kimliği ve ada göre bulur.
    nonisolated static func findRemnants(for app: AppEntry) -> [Remnant] {
        let lib = FS.library
        let id = app.bundleID
        let lid = id.lowercased()
        let name = app.url.deletingPathExtension().lastPathComponent
        // Kısa veya genel adlarla eşleşme yanlış dosya silebilir.
        let nameUsable = name.count >= 4 && !["google", "microsoft", "adobe", "apple", "mozilla"].contains(name.lowercased())
        var out: [URL: Remnant] = [:]

        func add(_ url: URL, _ kind: String, _ safety: Safety) {
            guard FS.exists(url), out[url] == nil, !FS.isProtected(url) else { return }
            out[url] = Remnant(url: url, kind: kind, safety: safety, size: 0, selected: safety == .safe)
        }

        /// Bir klasörde paket kimliğiyle (veya kimlik + ".") başlayan öğeler.
        func scan(_ dir: String, _ kind: String, _ safety: Safety, byName: Bool = false, nameSafety: Safety = .review) {
            let base = lib.appendingPathComponent(dir)
            for c in FS.children(of: base) ?? [] {
                let n = c.lastPathComponent.lowercased()
                let stem = (n as NSString).deletingPathExtension
                if n == lid || stem == lid || n.hasPrefix(lid + ".") {
                    add(c, kind, safety)
                } else if byName, nameUsable, n == name.lowercased() {
                    add(c, kind, nameSafety)
                }
            }
        }

        scan("Application Support", "Uygulama verisi", .review, byName: true)
        scan("Caches", "Önbellek", .safe, byName: true, nameSafety: .safe)
        scan("Preferences", "Tercihler", .safe)
        scan("Preferences/ByHost", "Tercihler", .safe)
        scan("Containers", "Kapsayıcı", .review)
        scan("Saved Application State", "Kayıtlı durum", .safe)
        scan("HTTPStorages", "Web depolama", .safe)
        scan("WebKit", "Web verisi", .safe)
        scan("Cookies", "Çerezler", .safe)
        scan("Logs", "Günlük", .safe, byName: true, nameSafety: .safe)
        scan("Application Scripts", "Uygulama betikleri", .safe)
        scan("LaunchAgents", "Arka plan görevi", .safe)

        // Grup kapsayıcıları: TAKIM.com.firma.uygulama biçimi; başka uygulamalarla paylaşılabilir.
        for c in FS.children(of: lib.appendingPathComponent("Group Containers")) ?? [] {
            let n = c.lastPathComponent.lowercased()
            if n.hasSuffix("." + lid) || n == "group." + lid {
                add(c, "Grup kapsayıcı", .review)
            }
        }
        // Başlangıç ögesi plist'lerinin içinde paket kimliği geçebilir.
        for c in FS.children(of: lib.appendingPathComponent("LaunchAgents")) ?? [] where out[c] == nil {
            if let d = NSDictionary(contentsOf: c), let label = d["Label"] as? String,
               label.lowercased().hasPrefix(lid) {
                add(c, "Arka plan görevi", .safe)
            }
        }
        return out.values.sorted { $0.kind == $1.kind ? $0.url.path < $1.url.path : $0.kind < $1.kind }
    }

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
        let chosen = remnants.filter(\.selected)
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
            for r in chosen {
                let failure: CleanFailure? = await Task.detached {
                    do { try FS.trash(r.url); return nil } catch {
                        return CleanFailure(title: L(r.kind), path: r.url.path, reason: FS.reason(for: error, url: r.url))
                    }
                }.value
                if let f = failure { rep.failures.append(f) } else { rep.removed += 1; rep.freed += r.size }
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
                        Image(nsImage: NSWorkspace.shared.icon(forFile: app.url.path))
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
                    Image(nsImage: NSWorkspace.shared.icon(forFile: app.url.path)).resizable().frame(width: 64, height: 64)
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
                            .contextMenu { Button(L("Finder'da Göster")) { FS.reveal(r.url) } }
                        }
                    } header: {
                        HStack {
                            Text(L("Artıklar"))
                            Spacer()
                            Button(L("Kullanıcı verisini de sil")) {
                                for i in model.remnants.indices { model.remnants[i].selected = true }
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
