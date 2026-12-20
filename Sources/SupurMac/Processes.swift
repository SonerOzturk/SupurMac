import AppKit
import Darwin
import SwiftUI

// MARK: - Süreç tablosu

struct ProcessTable: View {
    @ObservedObject var model: StatusModel
    @Binding var explain: ProcGroup?
    @Binding var confirm: TerminateRequest?

    var body: some View {
        let rows = model.rows
        VStack(spacing: 0) {
            HStack {
                Label(L("Süreçler"), systemImage: "list.bullet.rectangle").font(.headline)
                Text(L("%ld süreç çalışıyor", model.snap.processCount)).font(.caption).foregroundStyle(.secondary)
                Spacer()
                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(L("Ad ya da PID ara"), text: $model.search).textFieldStyle(.plain).frame(width: 150)
                    if !model.search.isEmpty {
                        Button { model.search = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 7))
            }
            .padding(.horizontal, 14).padding(.top, 12)
            HStack(spacing: 8) {
                sortButton(L("Ad (%ld)", rows.count), .name).frame(maxWidth: .infinity, alignment: .leading)
                sortButton(L("Bellek"), .memory).frame(width: 84, alignment: .trailing)
                sortButton(L("% CPU"), .cpu).frame(width: 128, alignment: .trailing)
                sortButton(L("Güç"), .power).frame(width: 64, alignment: .trailing)
                    .help(L("Enerji etkisi: işlemci kullanımı ve uyandırmalardan hesaplanır; yalnızca sizin süreçleriniz için ölçülebilir"))
                sortButton(L("PID"), .pid).frame(width: 64, alignment: .trailing)
                Color.clear.frame(width: 30, height: 1)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)

            if let msg = model.message {
                Text(msg).font(.callout).padding(.horizontal, 10).padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.accentColor.opacity(0.12))
                    .transition(.opacity)
            }
            Divider()
            LazyVStack(spacing: 0) {
                ForEach(rows) { g in
                    ProcessRowView(group: g, pinned: model.pinned.contains(g.id), coreCount: max(1, model.snap.cores.count),
                                   open: { explain = g }) {
                        ProcessMenu(group: g, model: model, explain: $explain, confirm: $confirm)
                    }
                }
            }
            if rows.isEmpty {
                Text(model.ready ? L("Eşleşen süreç yok") : L("Ölçülüyor…")).foregroundStyle(.secondary).padding(20)
            }
        }
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.separator.opacity(0.5)))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .animation(.default, value: model.message)
    }

    private func sortButton(_ title: String, _ s: ProcSort) -> some View {
        Button { model.setSort(s) } label: {
            HStack(spacing: 3) {
                Text(title.uppercased(with: Lang.locale)).font(.caption.weight(.bold)).kerning(0.6)
                if model.sort == s {
                    Image(systemName: model.ascending ? "chevron.up" : "chevron.down").font(.caption2.weight(.bold))
                }
            }
            .foregroundStyle(model.sort == s ? .primary : .secondary)
        }
        .buttonStyle(.plain)
    }
}

struct ProcessRowView<MenuContent: View>: View {
    let group: ProcGroup
    let pinned: Bool
    let coreCount: Int
    let open: () -> Void
    @ViewBuilder let menu: () -> MenuContent
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Capsule().fill(pinned ? Color.accentColor : .clear).frame(width: 3, height: 18)
                Group {
                    if let app = group.appPath { Image(nsImage: IconCache.icon(app)).resizable() }
                    else { Image(systemName: "gearshape.2").foregroundStyle(.secondary) }
                }
                .frame(width: 20, height: 20)
                Text(group.name).fontWeight(.medium).lineLimit(1)
                if let d = group.detail { Text(d).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                if pinned { Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(formatBytes(group.memory)).monospacedDigit().frame(width: 84, alignment: .trailing)
            HStack(spacing: 6) {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.quaternary)
                        Capsule().fill(group.cpu > 80 ? Color.orange : Color.secondary)
                            .frame(width: geo.size.width * min(1, group.cpu / 100))
                    }
                }
                .frame(width: 60, height: 5)
                Text(decimal(group.cpu)).monospacedDigit().frame(width: 52, alignment: .trailing)
            }
            .frame(width: 128, alignment: .trailing)
            Text(group.power.map(decimal) ?? "–").monospacedDigit().foregroundStyle(.secondary)
                .frame(width: 64, alignment: .trailing)
            Text(String(group.pid)).monospacedDigit().foregroundStyle(.secondary).frame(width: 64, alignment: .trailing)
            Menu { menu() } label: {
                Image(systemName: "ellipsis").frame(width: 22, height: 18).contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 30)
        }
        .font(.callout)
        .padding(.horizontal, 14).padding(.vertical, 6)
        .background(hovering ? Color.primary.opacity(0.06) : .clear)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2, perform: open)
        .help(L("Ayrıntılar için çift tıklayın"))
        .contextMenu { menu() }
    }

    private func decimal(_ v: Double) -> String {
        v.formatted(.number.precision(.fractionLength(1)).locale(Lang.locale))
    }
}

struct ProcessMenu: View {
    let group: ProcGroup
    @ObservedObject var model: StatusModel
    @Binding var explain: ProcGroup?
    @Binding var confirm: TerminateRequest?

    var body: some View {
        let path = group.appPath ?? group.executablePath
        Button { model.togglePin(group) } label: {
            Label(model.pinned.contains(group.id) ? L("Sabitlemeyi Kaldır") : L("Satırı Sabitle"), systemImage: "pin")
        }
        Divider()
        Button { explain = group } label: { Label(L("Bu neden çalışıyor?"), systemImage: "lightbulb") }
        Button { FS.reveal(URL(fileURLWithPath: path)) } label: { Label(L("Finder'da Göster"), systemImage: "folder") }
            .disabled(!path.hasPrefix("/"))
        Divider()
        Button { copyToPasteboard(group.name) } label: { Label(L("Süreç Adını Kopyala"), systemImage: "doc.on.doc") }
        Button { copyToPasteboard(String(group.pid)) } label: { Label(L("PID'yi Kopyala"), systemImage: "number") }
        Divider()
        Button { confirm = TerminateRequest(group: group, force: false) } label: {
            Label(L("Sonlandır"), systemImage: "rectangle.portrait.and.arrow.right")
        }
        .disabled(model.isProtected(group))
        Button { confirm = TerminateRequest(group: group, force: true) } label: {
            Label(L("Zorla Çık"), systemImage: "xmark.circle")
        }
        .disabled(model.isProtected(group))
    }
}

// MARK: - "Bu neden çalışıyor?"

struct ProcessExplanation {
    var summary = ""
    var chain: [(pid: Int32, name: String)] = []
    var user = ""
    var started: Date?
    var command: String?
    var executable = ""
    var threads: Int?
    var openFiles: Int?
    var ports: [String] = []
    var launchdLabel: String?
    var plist: String?
    var keepAlive: Bool?
    var warnings: [String] = []

    var text: String {
        var lines = [summary]
        if !chain.isEmpty { lines.append(L("Zincir") + ": " + chain.map { "\($0.name) (\($0.pid))" }.joined(separator: " → ")) }
        lines.append(L("Kullanıcı") + ": " + user)
        lines.append(L("Çalıştırılabilir dosya") + ": " + executable)
        if let command { lines.append(L("Komut") + ": " + command) }
        if let launchdLabel { lines.append("launchd: " + launchdLabel) }
        if let plist { lines.append("Plist: " + plist) }
        if !ports.isEmpty { lines.append(L("Dinlenen bağlantı noktaları") + ": " + ports.joined(separator: ", ")) }
        lines += warnings.map { "⚠︎ " + $0 }
        return lines.joined(separator: "\n")
    }
}

enum ProcessExplainer {
    /// launchd plist'lerinin çalıştırdığı program yolu → (etiket, plist, KeepAlive). Bir kez oluşturulur.
    nonisolated(unsafe) private static var launchdIndex: [String: (String, String, Bool)]?

    static func explain(_ g: ProcGroup, procs: [Int32: ProcInfo]) -> ProcessExplanation {
        var e = ProcessExplanation()
        let me = procs[g.pid] ?? g.members.first
        e.executable = g.executablePath

        // Ebeveyn zinciri
        var pid = g.pid
        var seen = Set<Int32>()
        while let p = procs[pid], !seen.contains(pid), e.chain.count < 12 {
            seen.insert(pid)
            e.chain.append((pid, p.name))
            if p.ppid <= 0 { break }
            pid = p.ppid
        }
        e.chain.reverse()

        let uid = me?.uid ?? 0
        if let pw = getpwuid(uid) { e.user = String(cString: pw.pointee.pw_name) } else { e.user = String(uid) }

        let ps = OptimizeEngine.shell("/bin/ps", ["-o", "lstart=", "-p", String(g.pid)])
        let started = ps.output.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "EEE MMM d HH:mm:ss yyyy"
        e.started = df.date(from: started)
        let cmd = OptimizeEngine.shell("/bin/ps", ["-ww", "-o", "command=", "-p", String(g.pid)]).output
            .trimmingCharacters(in: .whitespacesAndNewlines)
        e.command = cmd.isEmpty ? nil : cmd

        // Kendi süreçlerimiz için ayrıntılar
        if uid == getuid() {
            var ti = proc_taskinfo()
            if proc_pidinfo(g.pid, PROC_PIDTASKINFO, 0, &ti, Int32(MemoryLayout<proc_taskinfo>.size)) > 0 {
                e.threads = Int(ti.pti_threadnum)
            }
            let size = proc_pidinfo(g.pid, PROC_PIDLISTFDS, 0, nil, 0)
            if size > 0 { e.openFiles = Int(size) / MemoryLayout<proc_fdinfo>.size }
            let pids = g.members.map { String($0.pid) }.joined(separator: ",")
            let lsof = OptimizeEngine.shell("/usr/sbin/lsof", ["-nP", "-a", "-p", pids, "-iTCP", "-sTCP:LISTEN", "-Fn"])
            e.ports = Array(Set(lsof.output.split(separator: "\n").filter { $0.hasPrefix("n") }.map { String($0.dropFirst()) }))
                .sorted()
        }

        // launchd hizmeti mi?
        if let entry = launchd()[e.executable] {
            (e.launchdLabel, e.plist, e.keepAlive) = (entry.0, entry.1, entry.2)
        }

        // Özet
        let parent = e.chain.dropLast().last
        let shells: Set<String> = ["zsh", "bash", "sh", "fish", "login", "tmux", "screen", "-zsh", "-bash"]
        if let label = e.launchdLabel {
            e.summary = e.keepAlive == true ? L("launchd bu süreci %@ aracılığıyla çalışır durumda tutuyor.", label)
                                            : L("macOS bu süreci %@ hizmeti olarak başlattı.", label)
        } else if let parent, parent.name == "sshd" || parent.name.hasPrefix("sshd") {
            e.summary = L("Uzak bir SSH oturumuyla başlatıldı.")
        } else if let parent, shells.contains(parent.name) {
            e.summary = L("Bir terminal oturumundan %@ ile başlatıldı.", parent.name)
        } else if let parent, parent.pid > 1 {
            e.summary = L("%@ tarafından başlatıldı.", parent.name)
        } else if g.appPath != nil {
            e.summary = L("Bir uygulama: Dock, Finder, Spotlight ya da bir giriş öğesiyle açıldı.")
        } else {
            e.summary = L("macOS'un bir arka plan hizmeti tarafından yönetiliyor.")
        }

        // Uyarılar
        if uid == 0 { e.warnings.append(L("Süreç root olarak çalışıyor.")) }
        if e.executable.hasPrefix("/"), !FileManager.default.fileExists(atPath: e.executable) {
            e.warnings.append(L("Program dosyası çalışırken değiştirildi; genellikle bir güncellemeden sonra olur."))
        }
        if let s = e.started, Date().timeIntervalSince(s) > 90 * 86_400 {
            e.warnings.append(L("Süreç 90 günden uzun süredir çalışıyor."))
        }
        if e.ports.contains(where: { $0.hasPrefix("*:") || $0.hasPrefix("[::]:") }) {
            e.warnings.append(L("Tüm ağ arayüzlerinde bağlantı bekliyor."))
        }
        return e
    }

    private static func launchd() -> [String: (String, String, Bool)] {
        if let i = launchdIndex { return i }
        var index: [String: (String, String, Bool)] = [:]
        let dirs = [FS.library.appendingPathComponent("LaunchAgents").path, "/Library/LaunchAgents", "/Library/LaunchDaemons",
                    "/System/Library/LaunchAgents", "/System/Library/LaunchDaemons"]
        for dir in dirs {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] where name.hasSuffix(".plist") {
                let path = dir + "/" + name
                guard let d = NSDictionary(contentsOfFile: path), let label = d["Label"] as? String else { continue }
                guard let program = (d["Program"] as? String) ?? (d["ProgramArguments"] as? [String])?.first else { continue }
                let keep = (d["KeepAlive"] as? Bool) ?? (d["KeepAlive"] is NSDictionary)
                index[program] = index[program] ?? (label, path, keep)
            }
        }
        launchdIndex = index
        return index
    }
}

struct ProcessExplainView: View {
    let group: ProcGroup
    @ObservedObject var model: StatusModel
    @Binding var confirm: TerminateRequest?
    let close: () -> Void
    @State private var info: ProcessExplanation?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Group {
                    if let app = group.appPath { Image(nsImage: IconCache.icon(app)).resizable() }
                    else { Image(systemName: "gearshape.2").resizable().scaledToFit().foregroundStyle(.secondary) }
                }
                .frame(width: 40, height: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(group.name).font(.title3.weight(.semibold))
                    Text("PID \(group.pid)" + (group.members.count > 1 ? " · " + L("%ld süreç", group.members.count) : ""))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(18)
            Divider()
            ScrollView {
                if let info {
                    VStack(alignment: .leading, spacing: 14) {
                        Label(info.summary, systemImage: "lightbulb").font(.body.weight(.medium))
                            .fixedSize(horizontal: false, vertical: true)
                        ForEach(info.warnings, id: \.self) { w in
                            Label(w, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout)
                        }
                        if !info.chain.isEmpty {
                            section(L("Zincir")) {
                                Text(info.chain.map { "\($0.name) (\($0.pid))" }.joined(separator: "  →  "))
                                    .font(.callout).textSelection(.enabled)
                            }
                        }
                        section(L("Ayrıntılar")) {
                            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                                row(L("Kullanıcı"), info.user)
                                if let s = info.started {
                                    row(L("Başlangıç"), s.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened)
                                        .locale(Lang.locale)) + " · " + statusDuration(Date().timeIntervalSince(s)))
                                }
                                row(L("Çalıştırılabilir dosya"), info.executable)
                                if let c = info.command, c != info.executable { row(L("Komut"), c) }
                                if let l = info.launchdLabel { row(L("launchd hizmeti"), l) }
                                if let p = info.plist { row("Plist", p) }
                                if let k = info.keepAlive, info.launchdLabel != nil { row("KeepAlive", k ? L("Evet") : L("Hayır")) }
                                if let t = info.threads { row(L("İş parçacığı"), String(t)) }
                                if let f = info.openFiles { row(L("Açık dosya"), String(f)) }
                                if !info.ports.isEmpty { row(L("Dinlenen bağlantı noktaları"), info.ports.joined(separator: ", ")) }
                            }
                        }
                        if group.members.count > 1 {
                            section(L("Süreçler")) {
                                ForEach(group.members.sorted { $0.memory > $1.memory }, id: \.pid) { m in
                                    HStack {
                                        Text(m.name).lineLimit(1)
                                        Spacer()
                                        Text(formatBytes(m.memory)).foregroundStyle(.secondary)
                                        Text(String(format: "%.1f", m.cpu)).frame(width: 44, alignment: .trailing)
                                        Text(String(m.pid)).foregroundStyle(.secondary).frame(width: 56, alignment: .trailing)
                                    }
                                    .font(.callout.monospacedDigit())
                                }
                            }
                        }
                    }
                    .padding(18)
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(40)
                }
            }
            Divider()
            HStack {
                Button(L("Finder'da Göster")) { FS.reveal(URL(fileURLWithPath: group.appPath ?? group.executablePath)) }
                    .disabled(!(group.appPath ?? group.executablePath).hasPrefix("/"))
                Button(L("Özeti Kopyala")) { if let info { copyToPasteboard(info.text) } }.disabled(info == nil)
                Spacer()
                Button(L("Sonlandır")) { ask(force: false) }.disabled(model.isProtected(group))
                Button(L("Zorla Çık")) { ask(force: true) }.disabled(model.isProtected(group))
                Button(L("Kapat"), action: close).keyboardShortcut(.cancelAction)
            }
            .padding(14)
            if model.isProtected(group) {
                Text(L("Sistem süreci, sonlandırılamaz")).font(.caption).foregroundStyle(.secondary)
                    .padding(.horizontal, 14).padding(.bottom, 10)
            }
        }
        .frame(width: 600, height: 560)
        .task {
            let g = group, procs = model.snap.procs
            info = await Task.detached(priority: .userInitiated) { ProcessExplainer.explain(g, procs: procs) }.value
        }
    }

    private func ask(force: Bool) {
        close()
        let g = group
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { confirm = TerminateRequest(group: g, force: force) }
    }

    private func section<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased(with: Lang.locale)).font(.caption.weight(.bold)).foregroundStyle(.secondary)
            content()
        }
    }

    private func row(_ k: String, _ v: String) -> some View {
        GridRow {
            Text(k).foregroundStyle(.secondary).gridColumnAlignment(.leading)
            Text(v).textSelection(.enabled).lineLimit(3).truncationMode(.middle)
        }
        .font(.callout)
    }
}
