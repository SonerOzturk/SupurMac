import Foundation

/// Yönetici yardımcısı: root'a ait, yalnızca sabit işlemleri yapan küçük bir betik ve onu parola sormadan
/// çalıştırmaya izin veren tek satırlık bir sudo kuralı. Root süreçlerini sonlandırmak ve Optimize'daki
/// yönetici görevleri için kullanılır. Kurulum ve kaldırma macOS'un parola sorusuyla yapılır.
enum HelperTool {
    static let path = "/Library/PrivilegedHelperTools/local.supurmac.helper"
    static let sudoersPath = "/etc/sudoers.d/supurmac"   // sudo, adında nokta olan dosyaları yok sayar
    static let version = "2"

    /// Yardımcının tam içeriği. Kurulu dosya bununla karşılaştırılarak güncel olup olmadığı anlaşılır.
    static let script = """
    #!/bin/sh
    # SupurMac admin helper (v\(version)). Runs as root through sudo; accepts only the fixed commands below.
    set -u
    PATH=/usr/bin:/bin:/usr/sbin:/sbin
    export PATH

    digits() { case "$1" in ''|*[!0-9]*) return 1 ;; *) return 0 ;; esac; }

    case "${1:-}" in
      version)
        echo \(version) ;;
      terminate)
        pid="${2:-}"
        sig="${3:-TERM}"
        digits "$pid" || { echo "invalid pid" >&2; exit 2; }
        [ "$pid" -gt 1 ] || { echo "protected" >&2; exit 3; }
        case "$sig" in TERM|KILL) ;; *) echo "invalid signal" >&2; exit 2 ;; esac
        name="$(/bin/ps -o comm= -p "$pid" 2>/dev/null)"
        [ -n "$name" ] || { echo "not found" >&2; exit 4; }
        case "${name##*/}" in
          kernel_task|launchd|WindowServer|loginwindow|logd|opendirectoryd|securityd|coreservicesd|configd|\\
          notifyd|diskarbitrationd|fseventsd|syslogd|powerd|watchdogd|mds|UserEventAgent|sudo|SupurMac)
            echo "protected" >&2; exit 3 ;;
        esac
        /bin/kill "-$sig" "$pid" ;;
      flush-dns)
        /usr/bin/dscacheutil -flushcache && /usr/bin/killall -HUP mDNSResponder ;;
      purge)
        /usr/sbin/purge ;;
      periodic)
        [ -x /usr/sbin/periodic ] || exit 0
        /usr/sbin/periodic daily weekly monthly ;;
      rebuild-spotlight)
        /usr/bin/mdutil -E / ;;
      clean-simulator-caches)
        d=/Library/Developer/CoreSimulator/Caches
        [ -d "$d" ] && [ ! -L "$d" ] || exit 0
        /usr/bin/find "$d" -mindepth 1 -maxdepth 1 -exec /bin/rm -rf {} + ;;
      erase-logs)
        /usr/bin/log erase ;;
      clean-system-logs)
        /usr/bin/find /private/var/log -xdev -type f \\( -name '*.gz' -o -name '*.bz2' -o -name '*.[0-9]' \\) -delete ;;
      repair-permissions)
        # Kullanıcı kimliği argümandan değil, sudo'yu çağıran kullanıcıdan alınır.
        [ -n "${SUDO_USER:-}" ] || { echo "no invoking user" >&2; exit 1; }
        uid="$(/usr/bin/id -u "$SUDO_USER")" || exit 1
        /usr/sbin/diskutil resetUserPermissions / "$uid" ;;
      *)
        echo "usage: version | terminate PID [TERM|KILL] | flush-dns | purge | periodic | rebuild-spotlight | clean-simulator-caches | erase-logs | clean-system-logs | repair-permissions" >&2
        exit 64 ;;
    esac

    """

    enum Status: Equatable { case installed, outdated, notInstalled }

    static var status: Status {
        guard let installed = try? String(contentsOfFile: path, encoding: .utf8) else { return .notInstalled }
        guard FileManager.default.fileExists(atPath: sudoersPath) else { return .notInstalled }
        return installed == script ? .installed : .outdated
    }

    static var isInstalled: Bool { status == .installed }

    /// Yardımcıyı parola sormadan çalıştırır (yalnızca kuruluysa).
    @discardableResult
    static func run(_ args: [String]) -> OptimizeEngine.ShellResult {
        OptimizeEngine.shell("/usr/bin/sudo", ["-n", path] + args)
    }

    /// Yardımcının birkaç komutunu çalıştırır: kuruluysa parolasız, değilse tek parola sorusuyla.
    /// Başarısız komutların hata metinlerini döndürür.
    static func runBatch(_ commands: [String]) -> [String: String] {
        var errors: [String: String] = [:]
        if isInstalled {
            for c in commands {
                let r = run([c])
                if !r.ok { errors[c] = r.error.isEmpty ? L("Komut başarısız oldu") : r.error }
            }
            return errors
        }
        func all(_ reason: String) -> [String: String] {
            Dictionary(commands.map { ($0, reason) }, uniquingKeysWith: { a, _ in a })
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("SupurMac-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let helper = dir.appendingPathComponent("helper.sh"), batch = dir.appendingPathComponent("batch.sh")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try script.write(to: helper, atomically: true, encoding: .utf8)
            let lines = commands.map {
                "/bin/sh '\(helper.path)' \($0) >/dev/null 2>&1 || { echo 'FAILED:\($0);' >&2; rc=1; }"
            }
            try ("#!/bin/sh\nrc=0\n" + lines.joined(separator: "\n") + "\nexit $rc\n")
                .write(to: batch, atomically: true, encoding: .utf8)
        } catch {
            return all(error.localizedDescription)
        }
        guard let e = runAsAdmin(batch.path, prompt: L("%@ sistem verilerini temizlemek istiyor.", Lang.appName))
        else { return [:] }
        guard e.contains("FAILED:") else { return all(e) }
        for c in commands where e.contains("FAILED:\(c);") { errors[c] = L("Komut başarısız oldu") }
        return errors
    }

    /// Kullanıcı adı sudo kuralına yazılacağı için yalnızca güvenli karakterlere izin verilir.
    private static var safeUserName: String? {
        let name = NSUserName()
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        return !name.isEmpty && name.unicodeScalars.allSatisfy(allowed.contains) ? name : nil
    }

    /// Kurar ya da günceller; macOS yönetici parolasını sorar. Hata metni ya da nil döner.
    static func install() -> String? {
        guard let user = safeUserName else { return L("Kullanıcı adı desteklenmiyor") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("SupurMac-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let helperSrc = dir.appendingPathComponent("helper.sh")
        let rule = dir.appendingPathComponent("sudoers")
        let installer = dir.appendingPathComponent("install.sh")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try script.write(to: helperSrc, atomically: true, encoding: .utf8)
            try "\(user) ALL=(root) NOPASSWD: \(path)\n".write(to: rule, atomically: true, encoding: .utf8)
            try """
            #!/bin/sh
            set -e
            /usr/bin/grep -q '^#includedir /private/etc/sudoers.d' /etc/sudoers || { echo "sudoers.d is not included" >&2; exit 5; }
            /usr/sbin/visudo -cf '\(rule.path)' >/dev/null
            /usr/bin/install -d -o root -g wheel -m 755 /Library/PrivilegedHelperTools
            /usr/bin/install -o root -g wheel -m 755 '\(helperSrc.path)' '\(path)'
            /usr/bin/install -o root -g wheel -m 440 '\(rule.path)' '\(sudoersPath)'
            """.write(to: installer, atomically: true, encoding: .utf8)
        } catch {
            return error.localizedDescription
        }
        return runAsAdmin(installer.path, prompt: L("%@ yönetici yardımcısını kurmak istiyor.", Lang.appName))
    }

    /// Kaldırır; macOS yönetici parolasını sorar.
    static func uninstall() -> String? {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("SupurMac-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let script = dir.appendingPathComponent("uninstall.sh")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try "#!/bin/sh\n/bin/rm -f '\(sudoersPath)' '\(path)'\n".write(to: script, atomically: true, encoding: .utf8)
        } catch {
            return error.localizedDescription
        }
        return runAsAdmin(script.path, prompt: L("%@ yönetici yardımcısını kaldırmak istiyor.", Lang.appName))
    }

    /// Betiği macOS'un parola sorusuyla root olarak çalıştırır. Hata metni ya da nil döner.
    static func runAsAdmin(_ scriptPath: String, prompt: String) -> String? {
        let p = prompt.replacingOccurrences(of: "\"", with: "")
        let apple = "do shell script \"/bin/sh \" & quoted form of \"\(scriptPath)\" with prompt \"\(p)\" with administrator privileges"
        let r = OptimizeEngine.shell("/usr/bin/osascript", ["-e", apple])
        if r.ok { return nil }
        if r.error.contains("-128") { return L("Parola sorusu iptal edildi") }
        return r.error.isEmpty ? L("Çalıştırılamadı") : r.error
    }

    /// Yardımcı kurulu değilken tek seferlik: süreci parola sorarak sonlandırır.
    static func killWithPrompt(_ pids: [Int32], force: Bool, name: String) -> String? {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("SupurMac-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let script = dir.appendingPathComponent("kill.sh")
        let list = pids.map(String.init).joined(separator: " ")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try "#!/bin/sh\n/bin/kill -\(force ? "KILL" : "TERM") \(list)\n".write(to: script, atomically: true, encoding: .utf8)
        } catch {
            return error.localizedDescription
        }
        return runAsAdmin(script.path, prompt: L("%@, “%@” sürecini sonlandırmak istiyor.", Lang.appName, name))
    }
}
