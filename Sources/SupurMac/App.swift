import AppKit
import SwiftUI

@main
struct SupurMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    /// Dil değişince menü komutları da yeniden kurulsun.
    @AppStorage(Lang.key) private var language = ""

    init() {
        if CommandLine.arguments.contains("--apps") {
            let t = Date()
            let list = AppsModel.debugFindApps()
            print("findApps: \(list.count) uygulama, \(Date().timeIntervalSince(t)) sn")
            exit(0)
        }
        if let i = CommandLine.arguments.firstIndex(of: "--remnants"), i + 1 < CommandLine.arguments.count {
            let q = CommandLine.arguments[i + 1].lowercased()
            for app in AppsModel.debugFindApps() where app.name.lowercased().contains(q) || app.bundleID.lowercased() == q {
                print("## \(app.name) (\(app.bundleID))")
                for r in AppsModel.findRemnants(for: app) {
                    print("  [\(r.safety.rawValue)] \(r.kind): \(r.url.path)")
                }
            }
            exit(0)
        }
        if CommandLine.arguments.contains("--helper-script") {
            print(HelperTool.script, terminator: "")
            exit(0)
        }
        if CommandLine.arguments.contains("--optimize-check") {
            // Yalnızca denetler, hiçbir şey çalıştırmaz.
            let pressure = Int(SystemSampler.sysctlInt("kern.memorystatus_vm_pressure_level") ?? 1)
            for id in OptTaskID.allCases {
                print("\(id.rawValue): \(OptimizeEngine.inspect(id, pressure: pressure).state)")
            }
            let sampler = SystemSampler()
            _ = sampler.sample()
            Thread.sleep(forTimeInterval: 1)
            let s = sampler.sample()
            print("cpu \(s.cpu) cores \(s.cores.count) gpu \(String(describing: s.gpu)) temp \(String(describing: s.cpuTemp)) soc \(String(describing: s.socTemp))")
            print("battery \(String(describing: s.battery))")
            print("processes \(s.processCount) groups \(s.groups.count)")
            for g in s.groups.sorted(by: { $0.memory > $1.memory }).prefix(8) {
                print("  \(g.name) [\(g.detail ?? "")] mem \(formatBytes(g.memory)) cpu \(g.cpu) pwr \(String(describing: g.power)) pid \(g.pid)")
            }
            if let g = s.groups.first(where: { $0.name == "Finder" }) {
                print(ProcessExplainer.explain(g, procs: s.procs).text)
            }
            exit(0)
        }
        if CommandLine.arguments.contains("--scan-model") {
            MainActor.assumeIsolated { CleanCLI.reportModel() }
            exit(0)
        }
        if CommandLine.arguments.contains("--scan") {
            CleanCLI.report()
            exit(0)
        }
    }

    var body: some Scene {
        WindowGroup(Lang.appName) {
            RootView()
                .frame(minWidth: 880, minHeight: 580)
        }
        .defaultSize(width: 1040, height: 700)
        .commands {
            CommandGroup(replacing: .newItem) {}
            // Uygulama menüsündeki adlar seçili dile göre (SüpürMac / SupurMac).
            CommandGroup(replacing: .appInfo) {
                Button(AppMenuText.about) { NSApp.orderFrontStandardAboutPanel(nil) }
            }
            CommandGroup(replacing: .appVisibility) {
                Button(AppMenuText.hide) { NSApp.hide(nil) }.keyboardShortcut("h")
                Button(AppMenuText.hideOthers) { NSApp.hideOtherApplications(nil) }.keyboardShortcut("h", modifiers: [.command, .option])
                Button(AppMenuText.showAll) { NSApp.unhideAllApplications(nil) }
            }
            CommandGroup(replacing: .appTermination) {
                Button(AppMenuText.quit) { NSApp.terminate(nil) }.keyboardShortcut("q")
            }
        }

        Settings { SettingsView().frame(width: 560, height: 620) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        // SwiftUI menüyü açılıştan hemen sonra kurar; adı ondan sonra uygula.
        DispatchQueue.main.async { AppName.apply() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { AppName.apply() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

enum AppMenuText {
    private static var tr: Bool { Lang.current == "tr" }
    static var about: String { tr ? "\(Lang.appName) Hakkında" : "About \(Lang.appName)" }
    static var hide: String { tr ? "Gizle: \(Lang.appName)" : "Hide \(Lang.appName)" }
    static var hideOthers: String { tr ? "Diğerlerini Gizle" : "Hide Others" }
    static var showAll: String { tr ? "Tümünü Göster" : "Show All" }
    static var quit: String { tr ? "Çık: \(Lang.appName)" : "Quit \(Lang.appName)" }
}

/// Uygulamanın görünen adını seçili dile göre menüye ve pencereye uygular
/// (Finder/Dock adı sistem diline göre InfoPlist.strings'ten gelir).
enum AppName {
    static func apply() {
        let name = Lang.appName
        for w in NSApp.windows where w.isVisible && w.styleMask.contains(.titled) && !(w is NSPanel) {
            if w.title == "SüpürMac" || w.title == "SupurMac" || w.title.isEmpty { w.title = name }
        }
        guard let appMenu = NSApp.mainMenu?.items.first?.submenu else { return }
        appMenu.title = name
    }
}

enum AppSection: String, CaseIterable, Identifiable {
    case clean, apps, analyze, status, optimize, settings
    var id: String { rawValue }

    var title: String {
        switch self {
        case .clean: L("Temizle")
        case .apps: L("Uygulamalar")
        case .analyze: L("Analiz")
        case .status: L("Durum")
        case .optimize: L("Optimize")
        case .settings: L("Ayarlar")
        }
    }

    var icon: String {
        switch self {
        case .clean: "sparkles"
        case .apps: "square.grid.2x2"
        case .analyze: "chart.pie"
        case .status: "gauge.with.dots.needle.67percent"
        case .optimize: "bolt.heart"
        case .settings: "gearshape"
        }
    }

    var subtitle: String {
        switch self {
        case .clean: L("Önbellek, günlük ve geliştirici artıkları")
        case .apps: L("Uygulamaları artıklarıyla birlikte kaldırın")
        case .analyze: L("Diskte yer kaplayan klasörleri bulun")
        case .status: L("İşlemci, bellek, disk, ağ ve pil durumu")
        case .optimize: L("Bakım görevleri ve aksaklık düzeltmeleri")
        case .settings: ""
        }
    }
}

struct SettingsView: View {
    @AppStorage(Lang.key) private var language = ""
    @AppStorage(Prefs.permanentCacheRemovalKey) private var permanent = false
    @AppStorage(Prefs.quickUninstallKey) private var quickUninstall = false
    @State private var neverPathsRaw: [String] = NeverClean.paths.sorted()
    @State private var neverNamesRaw: [String] = NeverClean.names.sorted()
    @State private var fullDiskAccess = FS.hasFullDiskAccess

    var body: some View {
        Form {
            Section(L("Genel")) {
                Picker(selection: $language) {
                    Text(L("Sistem dili")).tag("")
                    Text("Türkçe").tag("tr")
                    Text("English").tag("en")
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("Dil"))
                        Text(L("Değişiklik hemen uygulanır")).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

            Section(L("Temizlik")) {
                Picker(selection: $permanent) {
                    VStack(alignment: .leading) {
                        Text(L("Çöp Sepeti'ne taşı"))
                        Text(L("Çöp Sepeti boşaltılana kadar geri alınabilir")).font(.caption).foregroundStyle(.secondary)
                    }.tag(false)
                    VStack(alignment: .leading) {
                        Text(L("Kalıcı olarak sil"))
                        Text(L("Doğrudan silinir, Çöp Sepeti'nden geri alınamaz")).font(.caption).foregroundStyle(.secondary)
                    }.tag(true)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("Önbellek silme"))
                        Text(L("Yalnızca önbellekleri etkiler; uygulama kaldırma her zaman Çöp Sepeti'ni kullanır"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .pickerStyle(.radioGroup)
            }

            Section {
                if neverPathsRaw.isEmpty && neverNamesRaw.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("Henüz hariç tutulan öğe yok"))
                        Text(L("Temizlik listesinde bir öğeye sağ tıklayıp “Bunu Bir Daha Temizleme”yi seçin"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                ForEach(neverNamesRaw, id: \.self) { name in
                    excludedRow(icon: "folder.badge.minus", title: L("Adı “%@” olan tüm klasörler", name), path: nil) {
                        NeverClean.removeName(name)
                    }
                }
                ForEach(neverPathsRaw, id: \.self) { path in
                    excludedRow(icon: "folder", title: URL(fileURLWithPath: path).lastPathComponent,
                                path: path.replacingOccurrences(of: FS.home.path, with: "~")) {
                        NeverClean.remove(path)
                    }
                }
            } header: {
                Text(L("Temizlikten hariç tutulanlar"))
            } footer: {
                Text(L("Buradaki öğeler her temizlikte atlanır")).font(.caption).foregroundStyle(.secondary)
            }

            Section(L("Uygulama kaldırma")) {
                Toggle(isOn: $quickUninstall) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("Hızlı kaldırma"))
                        Text(L("Sonuç penceresini atla, özeti alt satırda göster. Hata olursa ayrıntılar yine açılır."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

            Section(L("Sistem izinleri")) {
                HStack {
                    Image(systemName: fullDiskAccess ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                        .foregroundStyle(fullDiskAccess ? .green : .orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("Tam Disk Erişimi"))
                        Text(fullDiskAccess ? L("Korumalı klasörlerdeki önbellekler ve artıklar taranır")
                                            : L("Daha fazla önbellek ve artık bulmak için açın"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(L("Sistem Ayarları'nı Aç")) { FS.openFullDiskAccessSettings() }
                    Button { fullDiskAccess = FS.hasFullDiskAccess } label: { Image(systemName: "arrow.clockwise") }
                        .help(L("Yeniden kontrol et"))
                }
                HelperSettingsRow()
            }
        }
        .formStyle(.grouped)
        .navigationTitle(L("Ayarlar"))
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            fullDiskAccess = FS.hasFullDiskAccess
        }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in
            let p = NeverClean.paths.sorted(), n = NeverClean.names.sorted()
            if p != neverPathsRaw { neverPathsRaw = p }
            if n != neverNamesRaw { neverNamesRaw = n }
        }
    }

    private func excludedRow(icon: String, title: String, path: String?, remove: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: icon).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).lineLimit(1)
                if let path { Text(path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
            }
            Spacer()
            Button(L("Sonraki temizlikte izin ver"), action: remove)
        }
    }
}

struct RootView: View {
    @AppStorage(Lang.key) private var language = ""
    @State private var section: AppSection? = .clean
    @StateObject private var clean = CleanModel()
    @StateObject private var apps = AppsModel()
    @StateObject private var analyze = AnalyzeModel()
    @StateObject private var status = StatusModel()
    @StateObject private var optimize = OptimizeModel()

    var body: some View {
        NavigationSplitView {
            List(AppSection.allCases, selection: $section) { s in
                Label(s.title, systemImage: s.icon).tag(s)
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 190)
        } detail: {
            switch section ?? .clean {
            case .clean: CleanView(model: clean)
            case .apps: AppsView(model: apps)
            case .analyze: AnalyzeView(model: analyze)
            case .status: StatusView(model: status)
            case .optimize: OptimizeView(model: optimize)
            case .settings: SettingsView()
            }
        }
        // Uygulama listesini açılışta arka planda hazırla; sekmeye geçince beklenmesin.
        .task { if apps.apps.isEmpty { apps.load() } }
        // Dil değişince tüm metinler yeniden çizilsin.
        .id(language)
        .onChange(of: language) {
            // SwiftUI menüyü yeniden kurabiliyor; ad hemen ve kısa bir gecikmeyle tekrar uygulanır.
            AppName.apply()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { AppName.apply() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { AppName.apply() }
        }
    }
}

// MARK: - Ortak görünümler

struct SafetyBadge: View {
    let safety: Safety

    var body: some View {
        Text(safety.title)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Color(nsColor: safety.color).opacity(0.18), in: Capsule())
            .foregroundStyle(Color(nsColor: safety.color))
            .help(safety.help)
    }
}

struct DiskAccessBanner: View {
    let text: String
    @State private var granted = FS.hasFullDiskAccess

    var body: some View {
        if !granted {
            HStack(spacing: 10) {
                Image(systemName: "lock.shield").foregroundStyle(.orange)
                Text(text).font(.callout)
                Spacer()
                Button(L("Disk Erişimini Aç")) { FS.openFullDiskAccessSettings() }
                Button(L("Kontrol Et")) { granted = FS.hasFullDiskAccess }
            }
            .padding(10)
            .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
        }
    }
}

struct Hero: View {
    let icon: String
    let title: String
    let subtitle: String
    var busy = false

    var body: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle().fill(LinearGradient(colors: [.teal, .blue], startPoint: .topLeading,
                                             endPoint: .bottomTrailing))
                    .frame(width: 110, height: 110)
                if busy {
                    ProgressView().controlSize(.large).tint(.white)
                } else {
                    Image(systemName: icon).font(.system(size: 46, weight: .semibold)).foregroundStyle(.white)
                }
            }
            Text(title).font(.title2.weight(.semibold))
            Text(subtitle).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
    }
}

/// Ayarlar'da yönetici yardımcısının durumu, kurma ve kaldırma.
struct HelperSettingsRow: View {
    @State private var status = HelperTool.status
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: status == .installed ? "checkmark.shield.fill" : "lock.shield")
                    .foregroundStyle(status == .installed ? .green : status == .outdated ? .orange : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("Yönetici yardımcısı"))
                    Text(statusText).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                if status != .notInstalled {
                    Button(L("Kaldır")) { act(install: false) }.disabled(busy)
                }
                if status != .installed {
                    Button(status == .outdated ? L("Güncelle") : L("Kur")) { act(install: true) }
                        .buttonStyle(.borderedProminent).disabled(busy)
                }
            }
            Text(L("Root olarak çalışan süreçleri sonlandırmak ve Optimize'daki yönetici görevlerini parola sormadan çalıştırmak için. /Library/PrivilegedHelperTools klasörüne yalnızca belirli komutları kabul eden küçük bir betik kurulur ve /etc/sudoers.d altına yalnızca bu betiğe izin veren bir kural eklenir. Kurmazsanız bu işlemler her seferinde parola sorar."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.red)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            status = HelperTool.status
        }
    }

    private var statusText: String {
        switch status {
        case .installed: L("Kurulu: root süreçleri ve yönetici görevleri parola sormadan çalışır")
        case .outdated: L("Eski sürüm kurulu; güncelleyin")
        case .notInstalled: L("Kurulu değil")
        }
    }

    private func act(install: Bool) {
        busy = true
        error = nil
        Task {
            let e = await Task.detached(priority: .userInitiated) {
                install ? HelperTool.install() : HelperTool.uninstall()
            }.value
            error = e
            status = HelperTool.status
            busy = false
        }
    }
}
