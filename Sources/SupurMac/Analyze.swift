import AppKit
import SwiftUI

struct DiskNode: Identifiable, Hashable {
    var id: String { url.path }
    let url: URL
    let name: String
    let isDir: Bool
    var size: Int64?
    let modified: Date?

    var kind: String {
        if isDir { return url.pathExtension == "app" ? L("Uygulama") : (name.hasPrefix(".") ? L("Gizli klasör") : L("Klasör")) }
        switch url.pathExtension.lowercased() {
        case "mov", "mp4", "mkv", "avi", "m4v": return L("Video")
        case "jpg", "jpeg", "png", "heic", "gif", "tiff", "raw", "psd": return L("Görsel")
        case "mp3", "m4a", "wav", "aiff", "flac": return L("Ses")
        case "zip", "rar", "7z", "tar", "gz", "xz": return L("Arşiv")
        case "dmg", "iso", "img", "pkg": return L("Disk görüntüsü")
        case "pdf", "doc", "docx", "pages", "key", "numbers", "xlsx", "pptx", "txt": return L("Belge")
        default: return L("Diğer")
        }
    }
}

@MainActor
final class AnalyzeModel: ObservableObject {
    @Published var root: URL = FS.home
    @Published var current: URL = FS.home
    @Published var nodes: [DiskNode] = []
    @Published var selection: Set<DiskNode.ID> = []
    @Published var scanning = false
    @Published var error: String?
    @Published var message: String?

    /// Daha önce ölçülen boyutlar; geri dönüşte yeniden taramayı önler.
    private var sizeCache: [String: Int64] = [:]
    private var listCache: [String: [DiskNode]] = [:]
    private var task: Task<Void, Never>?

    /// "/" kökünden taranırken atlanan sistem alanları.
    private let skipAtRoot: Set<String> = ["/System", "/private", "/dev", "/Volumes", "/cores", "/.vol",
                                           "/.fseventsd", "/.Spotlight-V100", "/.DocumentRevisions-V100"]

    var crumbs: [URL] {
        var list: [URL] = []
        var u = current.standardizedFileURL
        let r = root.standardizedFileURL.path
        while true {
            list.insert(u, at: 0)
            if u.path == r || u.path == "/" { break }
            u = u.deletingLastPathComponent()
        }
        return list
    }

    var total: Int64 { nodes.reduce(0) { $0 + ($1.size ?? 0) } }
    var pending: Int { nodes.filter { $0.size == nil }.count }
    var maxSize: Int64 { nodes.compactMap(\.size).max() ?? 1 }

    var volume: (total: Int64, free: Int64)? {
        guard let v = try? root.resourceValues(forKeys: [.volumeTotalCapacityKey,
                                                         .volumeAvailableCapacityForImportantUsageKey]),
              let t = v.volumeTotalCapacity, let f = v.volumeAvailableCapacityForImportantUsage
        else { return nil }
        return (Int64(t), f)
    }

    func setRoot(_ url: URL) {
        root = url
        listCache = [:]
        open(url)
    }

    func open(_ url: URL, refresh: Bool = false) {
        task?.cancel()
        current = url
        selection = []
        error = nil
        if !refresh, let cached = listCache[url.path] {
            nodes = cached
            scanning = false
            return
        }
        if refresh { sizeCache = sizeCache.filter { !$0.key.hasPrefix(url.path) } }
        scanning = true
        guard let kids = FS.children(of: url) else {
            nodes = []
            scanning = false
            error = L("Bu klasör okunamadı. Sistem Ayarları'nda Tam Disk Erişimi'ni kontrol edin.")
            return
        }
        let isRoot = url.path == "/"
        nodes = kids.compactMap { u in
            if isRoot, skipAtRoot.contains(u.path) { return nil }
            let v = try? u.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey])
            if v?.isSymbolicLink == true { return nil }
            return DiskNode(url: u, name: u.lastPathComponent, isDir: v?.isDirectory == true,
                            size: sizeCache[u.path], modified: v?.contentModificationDate)
        }
        sortNodes()
        let todo = nodes.filter { $0.size == nil }.map(\.url)
        task = Task {
            await withTaskGroup(of: (String, Int64).self) { group in
                var it = todo.makeIterator()
                func next() {
                    if let u = it.next() { group.addTask { (u.path, await FS.sizeAsync(of: u)) } }
                }
                for _ in 0..<6 { next() }
                for await (path, size) in group {
                    if Task.isCancelled { group.cancelAll(); break }
                    sizeCache[path] = size
                    if let i = nodes.firstIndex(where: { $0.id == path }) { nodes[i].size = size }
                    sortNodes()
                    next()
                }
            }
            if Task.isCancelled { return }
            scanning = false
            listCache[url.path] = nodes
            // Bu klasörün toplamını üst klasör için de kaydet.
            sizeCache[url.path] = total
        }
    }

    private func sortNodes() {
        nodes.sort { ($0.size ?? -1) == ($1.size ?? -1) ? $0.name < $1.name : ($0.size ?? -1) > ($1.size ?? -1) }
    }

    func activate(_ node: DiskNode) {
        if node.isDir, node.url.pathExtension != "app" {
            open(node.url)
        } else {
            NSWorkspace.shared.open(node.url)
        }
    }

    func trash(_ ids: Set<DiskNode.ID>) {
        let targets = nodes.filter { ids.contains($0.id) }
        var moved: Int64 = 0
        var failures: [String] = []
        for n in targets {
            if FS.isProtected(n.url) {
                failures.append(n.name + ": " + L("üst düzey sistem veya ana klasör, taşınmaz"))
                continue
            }
            do {
                try FS.trash(n.url)
                moved += n.size ?? 0
                nodes.removeAll { $0.id == n.id }
                sizeCache[n.url.path] = nil
            } catch {
                failures.append("\(n.name): \(FS.reason(for: error, url: n.url))")
            }
        }
        // Bu klasörün ve üstlerinin önbelleğini geçersiz kıl.
        var u = current
        while u.path != "/" { listCache[u.path] = nil; sizeCache[u.path] = nil; u = u.deletingLastPathComponent() }
        listCache[current.path] = nodes
        message = failures.isEmpty ? L("%@ Çöp Sepeti'ne taşındı", formatBytes(moved))
                                   : failures.joined(separator: "\n")
    }

    func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.directoryURL = current
        p.prompt = L("Analiz Et")
        if p.runModal() == .OK, let u = p.url { setRoot(u) }
    }
}

struct AnalyzeView: View {
    @ObservedObject var model: AnalyzeModel
    @State private var confirm: Set<DiskNode.ID>?

    var body: some View {
        VStack(spacing: 0) {
            header
            if let v = model.volume { usage(v) }
            Divider()
            if let e = model.error {
                Spacer()
                Text(e).foregroundStyle(.secondary).multilineTextAlignment(.center).padding()
                Button(L("Tam Disk Erişimini Aç")) { FS.openFullDiskAccessSettings() }
                Spacer()
            } else if model.nodes.isEmpty && !model.scanning {
                Spacer(); Text(L("Klasör boş")).foregroundStyle(.secondary); Spacer()
            } else {
                table
            }
            Divider()
            footer
        }
        .navigationTitle(L("Analiz"))
        .onAppear { if model.nodes.isEmpty && model.error == nil { model.open(model.current) } }
        .confirmationDialog(L("Çöp Sepeti'ne taşınsın mı?"),
                            isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } })) {
            Button(L("Çöp Sepeti'ne Taşı"), role: .destructive) {
                if let c = confirm { model.trash(c) }
                confirm = nil
            }
        } message: {
            let names = model.nodes.filter { confirm?.contains($0.id) == true }.map(\.name)
            Text(names.prefix(5).joined(separator: ", ") + (names.count > 5 ? L(" ve %ld öğe daha", names.count - 5) : ""))
        }
        .alert(model.message ?? "", isPresented: Binding(get: { model.message != nil },
                                                         set: { if !$0 { model.message = nil } })) {
            Button(L("Tamam")) {}
        }
    }

    private var header: some View {
        HStack(spacing: 4) {
            Button { model.open(model.current.deletingLastPathComponent()) } label: { Image(systemName: "chevron.left") }
                .disabled(model.crumbs.count <= 1)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(Array(model.crumbs.enumerated()), id: \.offset) { i, u in
                        if i > 0 { Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary) }
                        Button(i == 0 ? (u.path == "/" ? L("Tüm Disk") : FileManager.default.displayName(atPath: u.path))
                                      : u.lastPathComponent) { model.open(u) }
                            .buttonStyle(.borderless)
                            .fontWeight(i == model.crumbs.count - 1 ? .semibold : .regular)
                    }
                }
            }
            Spacer()
            Menu {
                Button(L("Ana Klasör")) { model.setRoot(FS.home) }
                Button(L("Tüm Disk")) { model.setRoot(URL(fileURLWithPath: "/")) }
                Divider()
                Button(L("Klasör Seç…")) { model.chooseFolder() }
            } label: { Label(L("Konum"), systemImage: "folder") }
                .fixedSize()
            Button { model.open(model.current, refresh: true) } label: { Image(systemName: "arrow.clockwise") }
                .help(L("Bu klasörü yenile"))
        }
        .padding(10)
    }

    private func usage(_ v: (total: Int64, free: Int64)) -> some View {
        let used = v.total - v.free
        return VStack(alignment: .leading, spacing: 4) {
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule().fill(LinearGradient(colors: [.teal, .blue], startPoint: .leading, endPoint: .trailing))
                        .frame(width: g.size.width * CGFloat(Double(used) / Double(max(v.total, 1))))
                }
            }
            .frame(height: 8)
            HStack {
                Text(L("Kullanılan %@ / %@", formatBytes(used), formatBytes(v.total)))
                Spacer()
                Text(L("Boş %@", formatBytes(v.free)))
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12).padding(.bottom, 10)
    }

    private var table: some View {
        List(model.nodes, selection: $model.selection) { node in
            HStack(spacing: 10) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: node.url.path)).resizable().frame(width: 22, height: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text(node.name).lineLimit(1).truncationMode(.middle)
                    HStack(spacing: 6) {
                        Text(node.kind)
                        if let m = node.modified, m < Date().addingTimeInterval(-365 * 86400), !node.isDir {
                            Text(L("Bir yıldan uzun süredir kullanılmadı")).foregroundStyle(.orange)
                        }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
                .frame(minWidth: 180, alignment: .leading)
                Spacer()
                bar(node).frame(width: 160, height: 6)
                Group {
                    if let s = node.size {
                        Text(formatBytes(s))
                    } else {
                        ProgressView().controlSize(.mini)
                    }
                }
                .frame(width: 80, alignment: .trailing).monospacedDigit()
                Text(percent(node)).frame(width: 44, alignment: .trailing).foregroundStyle(.secondary).monospacedDigit()
                Image(systemName: "chevron.right").foregroundStyle(node.isDir && node.url.pathExtension != "app" ? .tertiary : .quaternary)
                    .opacity(node.isDir && node.url.pathExtension != "app" ? 1 : 0)
            }
            .padding(.vertical, 2)
        }
        .contextMenu(forSelectionType: DiskNode.ID.self) { ids in
            let picked = model.nodes.filter { ids.contains($0.id) }
            if picked.count == 1, let n = picked.first {
                Button(n.isDir ? L("Aç") : L("Dosyayı Aç")) { model.activate(n) }
            }
            Button(L("Finder'da Göster")) { NSWorkspace.shared.activateFileViewerSelecting(picked.map(\.url)) }
            Button(L("Yolu Kopyala")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(picked.map(\.url.path).joined(separator: "\n"), forType: .string)
            }
            Divider()
            Button(L("Çöp Sepeti'ne Taşı")) { confirm = ids }
        } primaryAction: { ids in
            if ids.count == 1, let id = ids.first, let n = model.nodes.first(where: { $0.id == id }) { model.activate(n) }
        }
        .onDeleteCommand { if !model.selection.isEmpty { confirm = model.selection } }
    }

    private func bar(_ n: DiskNode) -> some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(Color.accentColor)
                    .frame(width: g.size.width * CGFloat(Double(n.size ?? 0) / Double(max(model.maxSize, 1))))
            }
        }
    }

    private func percent(_ n: DiskNode) -> String {
        guard let s = n.size, model.total > 0 else { return "" }
        let p = Double(s) / Double(model.total) * 100
        return p < 1 ? "<1%" : "\(Int(p.rounded()))%"
    }

    private var footer: some View {
        HStack {
            if model.scanning {
                ProgressView().controlSize(.small)
                Text(L("Boyutlar ölçülüyor · %ld kaldı", model.pending)).foregroundStyle(.secondary)
            } else {
                Text(L("%ld öğe · toplam %@", model.nodes.count, formatBytes(model.total))).foregroundStyle(.secondary)
            }
            Spacer()
            Text(L("Çift tıkla: aç · Sağ tık: Çöp Sepeti'ne taşı")).font(.caption).foregroundStyle(.tertiary)
        }
        .font(.callout)
        .padding(8)
    }
}
