import AppKit
import Foundation

/// Bir temizlik öğesinin nasıl silineceği.
enum CleanAction: Hashable, Sendable {
    /// Dosya/klasör: Çöp Sepeti'ne taşınır ya da ayara göre kalıcı silinir.
    case files
    /// Yönetici yardımcısının sabit komutlarından biri (kalıcı).
    case admin(String)
    /// `simctl runtime delete <kimlik>` (kalıcı; Xcode'dan yeniden indirilebilir).
    case simulatorRuntime(String)

    var isPermanent: Bool { self != .files }
}

/// Sabit önbellek yollarının dışında kalan, içeriğe bakarak bulunan öğeler.
struct ExtraItem: Sendable {
    let group: String
    let url: URL
    let title: String
    let safety: Safety
    var note: String?
    var owner: String?
    var action: CleanAction = .files
    /// Bilinen boyut; nil ise ölçülür.
    var size: Int64?
}

enum ExtraScan {
    static let projects = "Proje derleme dosyaları"
    static let developer = "Geliştirici"
    static let ai = "Yapay zekâ araçları"
    static let leftovers = "Silinmiş uygulama artıkları"
    static let installers = "Kurulum dosyaları"
    static let system = "Sistem verileri"
    static let separate = "Ayrı yönetin"
    static let groupOrder = [projects, ai, leftovers, installers, system, separate]

    /// Birbirinden bağımsız taramalar; çağıran bunları paralel çalıştırır.
    static let sources: [@Sendable () -> [ExtraItem]] = [
        simulatorRuntimes, homebrewOldVersions, projectArtifacts, aiTools, orphans, installerFiles, systemData, managed,
    ]

    // MARK: Geliştirici

    @Sendable private static func simulatorRuntimes() -> [ExtraItem] {
        // Xcode kurulu değilken xcrun, araç yükleme penceresi açar; önce varlığını denetle.
        guard OptimizeEngine.shell("/usr/bin/xcode-select", ["-p"]).ok else { return [] }
        let r = OptimizeEngine.shell("/usr/bin/xcrun", ["simctl", "runtime", "list", "-j"])
        guard r.ok, let obj = try? JSONSerialization.jsonObject(with: Data(r.output.utf8)) as? [String: [String: Any]]
        else { return [] }
        return obj.compactMap { id, info in
            guard UUID(uuidString: id) != nil, info["deletable"] as? Bool == true,
                  let size = (info["sizeBytes"] as? NSNumber)?.int64Value, let path = info["path"] as? String
            else { return nil }
            let platform = info["platformIdentifier"] as? String ?? ""
            let name = platform.contains("watch") ? "watchOS" : platform.contains("appletv") ? "tvOS"
                : platform.contains("xr") ? "visionOS" : "iOS"
            return ExtraItem(group: developer, url: URL(fileURLWithPath: path),
                             title: "\(name) \(info["version"] as? String ?? "") Simulator", safety: .review,
                             note: "Kalıcı silinir; gerekirse Xcode'dan yeniden indirilir",
                             owner: "com.apple.iphonesimulator", action: .simulatorRuntime(id), size: size)
        }
    }

    /// Homebrew'da etkin sürümün (opt bağlantısının) dışında kalan eski sürümler.
    @Sendable private static func homebrewOldVersions() -> [ExtraItem] {
        var out: [ExtraItem] = []
        for prefix in ["/opt/homebrew", "/usr/local"] {
            for formula in FS.children(of: URL(fileURLWithPath: prefix + "/Cellar")) ?? [] {
                let versions = (FS.children(of: formula) ?? []).filter {
                    FS.isDirectory($0) && !$0.lastPathComponent.hasPrefix(".")
                }
                let opt = URL(fileURLWithPath: prefix + "/opt/" + formula.lastPathComponent)
                // Etkin sürüm kesin belli değilse hiçbirine dokunma.
                let current = opt.resolvingSymlinksInPath().path
                guard versions.count > 1, versions.contains(where: { $0.resolvingSymlinksInPath().path == current })
                else { continue }
                for v in versions where v.resolvingSymlinksInPath().path != current {
                    out.append(ExtraItem(group: developer, url: v,
                                         title: "\(formula.lastPathComponent) \(v.lastPathComponent)", safety: .review,
                                         note: "Homebrew'daki eski sürüm; yenisi kurulu"))
                }
            }
        }
        return out
    }

    /// Ev klasöründeki projelerin yeniden üretilebilen derleme klasörleri. Yalnızca türü yanındaki proje
    /// dosyasından ya da kendi içeriğinden kesin anlaşılan klasörler alınır.
    @Sendable private static func projectArtifacts() -> [ExtraItem] {
        let skipTop: Set<String> = ["Library", "Applications", "Movies", "Music", "Pictures", "Public"]
        var out: [ExtraItem] = []
        func walk(_ dir: URL, _ depth: Int) {
            guard depth <= 7, !Task.isCancelled, let kids = FS.children(of: dir) else { return }
            let names = Set(kids.map(\.lastPathComponent))
            for k in kids {
                guard let v = try? k.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]),
                      v.isDirectory == true, v.isSymbolicLink != true, v.isPackage != true else { continue }
                let name = k.lastPathComponent
                if let note = artifactNote(k, name: name, siblings: names) {
                    let rel = k.path.replacingOccurrences(of: FS.home.path + "/", with: "")
                    out.append(ExtraItem(group: projects, url: k, title: rel, safety: .review, note: note))
                } else if !name.hasPrefix("."), name != "node_modules" {
                    walk(k, depth + 1)
                }
            }
        }
        for top in FS.children(of: FS.home) ?? [] {
            let name = top.lastPathComponent
            guard !name.hasPrefix("."), !skipTop.contains(name), FS.isDirectory(top),
                  (try? top.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else { continue }
            walk(top, 1)
        }
        return out
    }

    private static func artifactNote(_ url: URL, name: String, siblings: Set<String>) -> String? {
        func has(_ sub: String) -> Bool { FS.exists(url.appendingPathComponent(sub)) }
        switch name {
        case ".build" where siblings.contains("Package.swift"): return "Swift derlemesi; sonraki derlemede yeniden oluşur"
        case "node_modules" where siblings.contains("package.json"): return "npm install ile yeniden kurulur"
        case "Library" where siblings.contains("ProjectSettings") && siblings.contains("Assets"):
            return "Unity içe aktarma önbelleği; proje bir sonraki açılışta uzun sürede yeniden oluşturur"
        case "target" where siblings.contains("Cargo.toml"): return "Rust derlemesi; yeniden oluşur"
        case "Pods" where siblings.contains("Podfile"): return "pod install ile yeniden kurulur"
        case ".next" where siblings.contains("package.json"): return "Next.js derlemesi; yeniden oluşur"
        case ".dart_tool" where siblings.contains("pubspec.yaml"): return "Flutter derlemesi; yeniden oluşur"
        case ".gradle" where siblings.contains("settings.gradle") || siblings.contains("settings.gradle.kts")
            || siblings.contains("build.gradle") || siblings.contains("build.gradle.kts"):
            return "Gradle derlemesi; yeniden oluşur"
        case ".venv", "venv":
            return has("pyvenv.cfg") ? "Python ortamı; silinirse paketler yeniden kurulmalı" : nil
        case "build":
            // "build" elle konmuş çıktılar da içerebilir; yalnızca bilinen derleme araçlarınınki.
            let known = siblings.contains("build.gradle") || siblings.contains("build.gradle.kts")
                || siblings.contains("pubspec.yaml") || has("CMakeCache.txt") || has("XCBuildData")
                || has("Build/Intermediates.noindex")
            return known ? "Derleme çıktısı; içinde saklamak istediğiniz bir paket olmadığına bakın" : nil
        default:
            // Xcode'un başka bir yere yazılmış DerivedData klasörü.
            if has("Build/Intermediates.noindex") || (has("ModuleCache.noindex") && has("Build")) {
                return "Xcode derleme verisi; sonraki derlemede yeniden oluşur"
            }
            return nil
        }
    }

    // MARK: Yapay zekâ araçları

    @Sendable private static func aiTools() -> [ExtraItem] {
        [("~/.codex/.tmp/plugins", "Codex geçici dosyaları", "com.openai.codex"),
         ("~/.claude/cache", "Claude Code önbelleği", nil)].compactMap { path, title, owner in
            let u = FS.expand(path)
            return FS.exists(u) ? ExtraItem(group: ai, url: u, title: title, safety: .safe, owner: owner) : nil
        }
    }

    // MARK: Silinmiş uygulama artıkları

    @Sendable private static func orphans() -> [ExtraItem] {
        let installed = installedVendors()
        let domains: Set<String> = ["com", "org", "net", "io", "ai", "app", "dev", "me", "co", "de", "fr", "uk", "us",
                                    "tr", "it", "jp", "cn", "tv", "cc", "ru", "nl", "se", "eu", "in", "is", "im"]
        let monthAgo = Date().addingTimeInterval(-30 * 86400)
        var out: [ExtraItem] = []
        for folder in ["Application Support", "Preferences", "Containers", "Group Containers", "WebKit",
                       "Application Scripts"] {
            for u in FS.children(of: FS.library.appendingPathComponent(folder)) ?? [] {
                var id = u.lastPathComponent
                if folder == "Preferences" {
                    guard id.hasSuffix(".plist") else { continue }
                    id = String(id.dropLast(6))
                }
                var parts = id.lowercased().split(separator: ".").map(String.init)
                // "7S8W4W365S.ai.firma.uygulama" ve "group.com.firma.uygulama"
                if let f = parts.first, f.count == 10, f.allSatisfy({ $0.isLetter || $0.isNumber }) { parts.removeFirst() }
                if parts.first == "group" { parts.removeFirst() }
                guard parts.count >= 3, domains.contains(parts[0]), parts[1] != "apple" else { continue }
                let vendor = parts[0] + "." + parts[1]
                guard vendor != "is.workflow",   // Apple Kestirmeler'in eski kimliği
                      !installed.contains(vendor),
                      NSWorkspace.shared.urlForApplication(withBundleIdentifier: parts.joined(separator: ".")) == nil,
                      let m = try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                      m < monthAgo else { continue }
                out.append(ExtraItem(group: leftovers, url: u, title: parts.joined(separator: ".") + " › " + folder,
                                     safety: .review, note: "Uygulaması bulunamadı; ayar ya da veri içerebilir"))
            }
        }
        return out
    }

    /// Kurulu uygulamaların, çalışan süreçlerin ve arka plan hizmetlerinin firma önekleri ("com.adobe").
    private static func installedVendors() -> Set<String> {
        var ids = Running.bundleIDs()
        func apps(_ dir: URL, _ depth: Int) {
            for u in FS.children(of: dir) ?? [] {
                if u.pathExtension == "app" {
                    if let id = Bundle(url: u)?.bundleIdentifier { ids.insert(id.lowercased()) }
                } else if depth < 4, u.pathExtension.isEmpty, FS.isDirectory(u) {
                    apps(u, depth + 1)
                }
            }
        }
        apps(URL(fileURLWithPath: "/Applications"), 0)
        apps(FS.home.appendingPathComponent("Applications"), 0)
        for d in ["/Library/LaunchDaemons", "/Library/LaunchAgents", "/Library/PrivilegedHelperTools",
                  FS.library.appendingPathComponent("LaunchAgents").path] {
            for u in FS.children(of: URL(fileURLWithPath: d)) ?? [] { ids.insert(u.lastPathComponent.lowercased()) }
        }
        return Set(ids.compactMap { id in
            let p = id.split(separator: ".")
            return p.count >= 2 ? p[0] + "." + p[1] : nil
        })
    }

    // MARK: Kurulum dosyaları

    @Sendable private static func installerFiles() -> [ExtraItem] {
        let twoWeeksAgo = Date().addingTimeInterval(-14 * 86400)
        var out: [ExtraItem] = []
        for folder in ["Downloads", "Desktop"] {
            for u in FS.children(of: FS.home.appendingPathComponent(folder)) ?? [] {
                let ext = u.pathExtension.lowercased()
                guard ["dmg", "pkg", "mpkg", "iso", "xip", "zip"].contains(ext),
                      let v = try? u.resourceValues(forKeys: [.addedToDirectoryDateKey, .contentModificationDateKey]),
                      let date = v.addedToDirectoryDate ?? v.contentModificationDate, date < twoWeeksAgo,
                      ext != "zip" || zipHoldsApp(u) else { continue }
                out.append(ExtraItem(group: installers, url: u, title: u.lastPathComponent, safety: .review,
                                     note: "İki haftadan eski kurulum dosyası; kurulu uygulama etkilenmez"))
            }
        }
        return out
    }

    /// Arşivin en üstünde (ya da bir klasör altında) bir .app paketi var mı?
    private static func zipHoldsApp(_ url: URL) -> Bool {
        OptimizeEngine.shell("/usr/bin/zipinfo", ["-1", url.path]).output.split(separator: "\n").contains { line in
            line.split(separator: "/").prefix(2).contains { $0.hasSuffix(".app") }
        }
    }

    // MARK: Sistem verileri

    @Sendable private static func systemData() -> [ExtraItem] {
        var out: [ExtraItem] = []
        func add(_ path: String, _ title: String, _ command: String, _ safety: Safety, _ note: String,
                 owner: String? = nil, size: Int64? = nil) {
            let u = URL(fileURLWithPath: path)
            guard FS.exists(u) else { return }
            out.append(ExtraItem(group: system, url: u, title: title, safety: safety, note: note, owner: owner,
                                 action: .admin(command), size: size))
        }
        add("/Library/Developer/CoreSimulator/Caches", "Simülatör sistem önbelleği", "clean-simulator-caches", .safe,
            "Kalıcı silinir, yönetici izni ister; simülatör ilk açılışta yeniden oluşturur",
            owner: "com.apple.iphonesimulator")
        add("/private/var/db/diagnostics/Persist", "Birleşik sistem günlükleri", "erase-logs", .review,
            "Kalıcı silinir, yönetici izni ister; sorun giderme geçmişi kaybolur")
        add("/private/var/log", "Eski sistem günlükleri", "clean-system-logs", .review,
            "Kalıcı silinir, yönetici izni ister; yalnızca arşivlenmiş eski günlükler", size: rotatedLogSize())
        return out
    }

    /// Yardımcıdaki clean-system-logs ile aynı kural: .gz, .bz2 ve ".0"–".9" ile biten dosyalar.
    private static func rotatedLogSize() -> Int64 {
        guard let e = FS.fm.enumerator(at: URL(fileURLWithPath: "/private/var/log"), includingPropertiesForKeys: nil,
                                       options: [], errorHandler: { _, _ in true }) else { return 0 }
        var total: Int64 = 0
        for case let u as URL in e {
            let ext = u.pathExtension
            if ext == "gz" || ext == "bz2" || (ext.count == 1 && ext.first!.isNumber), !FS.isDirectory(u) {
                total += FS.size(of: u)
            }
        }
        return total
    }

    // MARK: Yalnızca bilgi

    @Sendable private static func managed() -> [ExtraItem] {
        let u = FS.library.appendingPathComponent("Application Support/Claude/vm_bundles")
        guard FS.exists(u) else { return [] }
        return [ExtraItem(group: separate, url: u, title: "Claude sanal makinesi", safety: .blocked,
                          note: "Yalnızca bilgi için; Claude uygulamasının içinden yönetin")]
    }
}
