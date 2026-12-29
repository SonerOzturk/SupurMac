import AppKit
import Foundation

/// Bir öğenin silinme güvenliği.
enum Safety: String {
    case safe, review, blocked

    var title: String {
        switch self {
        case .safe: L("Güvenli")
        case .review: L("Gözden geçir")
        case .blocked: L("Korunuyor")
        }
    }

    var help: String {
        switch self {
        case .safe: L("Yeniden oluşturulabilen önbellek veya günlük, varsayılan olarak seçili")
        case .review: L("Hâlâ ihtiyaç duyduğunuz uygulama verisi veya geliştirme dosyaları olabilir")
        case .blocked: L("Bu öğe silinmez")
        }
    }

    var color: NSColor {
        switch self {
        case .safe: .systemGreen
        case .review: .systemOrange
        case .blocked: .systemGray
        }
    }
}

func formatBytes(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

enum FS {
    static let fm = FileManager.default
    static let home = fm.homeDirectoryForCurrentUser
    static let library = home.appendingPathComponent("Library")

    static func expand(_ path: String) -> URL {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    }

    static func exists(_ url: URL) -> Bool {
        fm.fileExists(atPath: url.path)
    }

    static func isDirectory(_ url: URL) -> Bool {
        var dir: ObjCBool = false
        return fm.fileExists(atPath: url.path, isDirectory: &dir) && dir.boolValue
    }

    /// Klasörün doğrudan içeriği (gizli dosyalar dahil). Okunamazsa nil.
    static func children(of url: URL) -> [URL]? {
        try? fm.contentsOfDirectory(at: url,
                                    includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
                                    options: [])
    }

    private static let sizeKeys: Set<URLResourceKey> = [
        .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .isDirectoryKey, .isSymbolicLinkKey,
    ]

    /// Diskte kapladığı yer (bayt). Okunamayan alt öğeler atlanır.
    static func size(of url: URL, cancelled: () -> Bool = { false }) -> Int64 {
        guard let v = try? url.resourceValues(forKeys: sizeKeys) else { return 0 }
        if v.isSymbolicLink == true { return 0 }
        if v.isDirectory != true {
            return Int64(v.totalFileAllocatedSize ?? v.fileAllocatedSize ?? 0)
        }
        guard let e = fm.enumerator(at: url, includingPropertiesForKeys: Array(sizeKeys),
                                    options: [], errorHandler: { _, _ in true })
        else { return 0 }
        var total: Int64 = 0
        var n = 0
        for case let u as URL in e {
            n += 1
            if n % 2000 == 0, cancelled() { break }
            guard let r = try? u.resourceValues(forKeys: sizeKeys),
                  r.isDirectory != true, r.isSymbolicLink != true else { continue }
            total += Int64(r.totalFileAllocatedSize ?? r.fileAllocatedSize ?? 0)
        }
        return total
    }

    static func sizeAsync(of url: URL) async -> Int64 {
        await Task.detached(priority: .utility) { size(of: url, cancelled: { Task.isCancelled }) }.value
    }

    /// Hiçbir zaman çöpe atılmaması gereken üst düzey klasörler.
    static let protectedPaths: Set<String> = {
        var s: Set<String> = ["/", "/Applications", "/System", "/Library", "/Users", "/usr", "/bin", "/sbin",
                              "/private", "/etc", "/var", "/opt", "/Volumes", "/cores"]
        let h = home.path
        s.insert(h)
        for sub in ["Library", "Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures", "Public",
                    "Applications", "Library/Application Support", "Library/Caches", "Library/Preferences",
                    "Library/Containers", "Library/Group Containers", "Library/Mobile Documents", ".Trash"] {
            s.insert(h + "/" + sub)
        }
        return s
    }()

    static func isProtected(_ url: URL) -> Bool {
        protectedPaths.contains(url.standardizedFileURL.path)
    }

    /// Çöp Sepeti'ne taşır; geri alınabilir.
    static func trash(_ url: URL) throws {
        try fm.trashItem(at: url, resultingItemURL: nil)
    }

    /// Kullanıcıya okunur hata nedeni.
    static func reason(for error: Error, url: URL) -> String {
        let ns = error as NSError
        if let attrs = try? fm.attributesOfItem(atPath: url.path) {
            if (attrs[.immutable] as? Bool) == true { return L("Kilitli") }
            if (attrs[.ownerAccountName] as? String) == "root" { return L("root'a ait") }
        }
        if ns.domain == NSCocoaErrorDomain {
            switch ns.code {
            case NSFileNoSuchFileError, NSFileReadNoSuchFileError: return L("Zaten yok")
            case NSFileWriteNoPermissionError, NSFileReadNoPermissionError: return L("İzin yok")
            default: break
            }
        }
        if ns.domain == NSPOSIXErrorDomain, ns.code == Int(EPERM) || ns.code == Int(EACCES) {
            return L("İzin yok")
        }
        return ns.localizedDescription
    }

    static func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    static func openFullDiskAccessSettings() {
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(u)
        }
    }

    /// Tam Disk Erişimi verilmiş mi? (korumalı bir klasörü okumayı dener)
    static var hasFullDiskAccess: Bool {
        let probe = library.appendingPathComponent("Containers/com.apple.stocks")
        let probe2 = library.appendingPathComponent("Safari")
        return (try? fm.contentsOfDirectory(atPath: probe.path)) != nil
            || (try? fm.contentsOfDirectory(atPath: probe2.path)) != nil
    }
}

/// Çalışan uygulamalar (paket kimliğine göre, küçük harf).
enum Running {
    static func bundleIDs() -> Set<String> {
        Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier?.lowercased() })
    }

    /// Paket kimlikleri ve uygulama adları (küçük harf): bazı önbellek klasörleri yalnızca adı taşır.
    static func identifiers() -> Set<String> {
        bundleIDs().union(NSWorkspace.shared.runningApplications.compactMap { $0.localizedName?.lowercased() })
    }

    /// Klasör adı uygulama adından farklı olanlar.
    private static let aliases = ["google": "com.google.chrome", "code": "com.microsoft.vscode",
                                  "codex": "com.openai.codex", "zen": "app.zen-browser.zen"]

    static func contains(_ owner: String?, in running: Set<String>) -> Bool {
        guard let o = owner?.lowercased() else { return false }
        return running.contains(o) || aliases[o].map(running.contains) == true
    }

    static func apps(withBundleID id: String) -> [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: id)
    }

    /// Uygulamayı kapatır; süre dolarsa false döner.
    static func quit(_ id: String, force: Bool = false, timeout: TimeInterval = 6) async -> Bool {
        let list = apps(withBundleID: id)
        guard !list.isEmpty else { return true }
        for app in list { _ = force ? app.forceTerminate() : app.terminate() }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if apps(withBundleID: id).allSatisfy({ $0.isTerminated }) { return true }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        return apps(withBundleID: id).isEmpty
    }
}

/// Kullanıcı ayarları.
enum Prefs {
    static let permanentCacheRemovalKey = "cacheRemovalPermanent"
    static let quickUninstallKey = "quickUninstall"

    /// Önbellekler kalıcı silinsin mi (uygulama kaldırma her zaman Çöp Sepeti'ni kullanır).
    static var permanentCacheRemoval: Bool { UserDefaults.standard.bool(forKey: permanentCacheRemovalKey) }
    static var quickUninstall: Bool { UserDefaults.standard.bool(forKey: quickUninstallKey) }
}

/// "Bir daha temizleme" listesi: tek tek yollar ve ada göre kurallar.
enum NeverClean {
    static let key = "neverClean"
    static let namesKey = "neverCleanNames"

    static var paths: Set<String> { Set(UserDefaults.standard.stringArray(forKey: key) ?? []) }
    static var names: Set<String> { Set(UserDefaults.standard.stringArray(forKey: namesKey) ?? []) }

    static func add(_ path: String) { update(key) { $0.insert(path) } }
    static func remove(_ path: String) { update(key) { $0.remove(path) } }
    static func addName(_ name: String) { update(namesKey) { $0.insert(name) } }
    static func removeName(_ name: String) { update(namesKey) { $0.remove(name) } }

    static func matches(_ url: URL) -> Bool {
        paths.contains(url.standardizedFileURL.path) || names.contains(url.lastPathComponent)
    }

    private static func update(_ k: String, _ change: (inout Set<String>) -> Void) {
        var s = Set(UserDefaults.standard.stringArray(forKey: k) ?? [])
        change(&s)
        UserDefaults.standard.set(s.sorted(), forKey: k)
    }
}

/// Finder ikonlarını bir kez yükler; satırlar yeniden çizilince tekrar sorgulanmaz.
enum IconCache {
    nonisolated(unsafe) private static let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 2000
        return c
    }()

    static func icon(_ path: String) -> NSImage {
        if let i = cache.object(forKey: path as NSString) { return i }
        let i = NSWorkspace.shared.icon(forFile: path)
        cache.setObject(i, forKey: path as NSString)
        return i
    }
}
