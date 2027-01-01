import AppKit
import Darwin

// 选中的是文件系统上的这一份应用，而不是同名应用或某个标识的所有版本。
struct RemovalApp: Identifiable, Equatable, Sendable {
    let url: URL
    let bundleID: String
    let name: String
    let version: String
    let build: String
    let stamp: RemovalStamp
    var id: URL { url }
    var protected: Bool {
        let key = bundleID.lowercased()
        return key.hasPrefix("com.apple.") || key == "io.github.xialijun0110-droid.windowpeek" ||
            key == Bundle.main.bundleIdentifier?.lowercased() || url == Bundle.main.bundleURL ||
            url.path.hasPrefix("/System/") || url.path.hasPrefix("/Volumes/") ||
            url.path.hasPrefix("/Library/") || url.path.contains("/.Trash/") ||
            url.path.contains(".app/") || url.path.contains("/Contents/") ||
            !RemovalPlan.validID(bundleID)
    }

    static func read(_ url: URL) -> Self? {
        let plist = url.appendingPathComponent("Contents/Info.plist")
        guard url.pathExtension.lowercased() == "app", let stamp = RemovalStamp(url), stamp.directory,
              url.resolvingSymlinksInPath().path == url.standardizedFileURL.path,
              plist.resolvingSymlinksInPath().path == plist.path, RemovalStamp(plist)?.directory == false,
              let data = try? Data(contentsOf: plist),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String:Any],
              let key = info["CFBundleIdentifier"] as? String,
              info["CFBundlePackageType"] as? String == "APPL" else { return nil }
        return Self(url: url, bundleID: key, name: url.deletingPathExtension().lastPathComponent,
                    version: info["CFBundleShortVersionString"] as? String ?? "—",
                    build: info["CFBundleVersion"] as? String ?? "", stamp: stamp)
    }

    static func installed() -> [Self] {
        let fm = FileManager.default
        let roots = [URL(fileURLWithPath:"/Applications"), fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications")]
        var found = [Self]()
        func visit(_ folder: URL, _ depth: Int) {
            guard let urls = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey,.isSymbolicLinkKey,.isPackageKey], options:.skipsHiddenFiles) else { return }
            for url in urls {
                if Task.isCancelled { return }
                guard let props = try? url.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey,.isPackageKey]),
                      props.isDirectory == true, props.isSymbolicLink == false else { continue }
                if url.pathExtension.lowercased() == "app" {
                    if let app = read(url) { found.append(app) }
                } else if depth < 2, props.isPackage != true { visit(url, depth + 1) }
            }
        }
        for root in roots { visit(root, 0) }
        return found.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

struct RemovalStamp: Equatable, Sendable {
    let device: dev_t
    let inode: ino_t
    let directory: Bool
    let modified: timespec
    init?(_ url: URL) {
        var st = stat()
        guard lstat(url.path, &st) == 0, [S_IFDIR, S_IFREG].contains(st.st_mode & S_IFMT) else { return nil }
        device = st.st_dev
        inode = st.st_ino
        directory = st.st_mode & S_IFMT == S_IFDIR
        modified = st.st_mtimespec
    }
    static func == (a: Self, b: Self) -> Bool {
        a.device == b.device && a.inode == b.inode && a.directory == b.directory &&
        a.modified.tv_sec == b.modified.tv_sec && a.modified.tv_nsec == b.modified.tv_nsec
    }
}

struct RemovalItem: Identifiable, Sendable {
    enum Kind: String, Sendable {
        case app = "应用本体", cache = "缓存", log = "日志", state = "窗口状态", preferences = "偏好设置", support = "应用数据", web = "网站数据"
        var personal: Bool { self == .preferences || self == .support || self == .web }
        var symbol: String {
            switch self {
            case .app: "app.dashed"
            case .cache: "externaldrive"
            case .log: "doc.text"
            case .state: "macwindow"
            case .preferences: "slider.horizontal.3"
            case .support: "folder"
            case .web: "globe"
            }
        }
    }
    let url: URL
    let kind: Kind
    let stamp: RemovalStamp
    let bytes: Int64
    let partial: Bool
    var id: URL { url }
    var displayPath: String { (url.path as NSString).abbreviatingWithTildeInPath }
    var group: RemovalGroup { kind == .app ? .application : (kind.personal ? .personal : .temporary) }
    var size: String { (partial ? "≥ " : "") + ByteCountFormatter.string(fromByteCount:bytes, countStyle:.file) }
}

enum RemovalGroup: String, CaseIterable {
    case application = "应用本体", temporary = "临时文件", personal = "配置与数据"
}

struct RemovalPlan: Sendable {
    typealias Kind = RemovalItem.Kind
    let app: RemovalApp
    let items: [RemovalItem]
    let shared: Bool
    let skipped: Int
    static let library = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library")
    static func validID(_ id: String) -> Bool {
        id.utf8.count <= 255 && id.range(of: #"^[a-zA-Z0-9_-]+(?:\.[a-zA-Z0-9_-]+)+$"#,options:.regularExpression) != nil &&
        !id.contains(where: \.isNewline)
    }

    // 不从应用自报的名称拼接路径。精确匹配当前用户的独立目录，永不遍历共享容器和钥匙串。
    static func candidates(_ id: String, library: URL = library) -> [(Kind,URL)] {
        guard validID(id) else { return [] }
        let paths: [(Kind,String)] = [
            (.cache,"Caches/\(id)"), (.log,"Logs/\(id)"), (.log,"Logs/\(id).log"),
            (.state,"Saved Application State/\(id).savedState"), (.preferences,"Preferences/\(id).plist"),
            (.support,"Application Support/\(id)"), (.web,"HTTPStorages/\(id)"),
            (.web,"HTTPStorages/\(id).binarycookies"), (.web,"WebKit/\(id)")
        ]
        return paths.map { ($0.0, library.appendingPathComponent($0.1)) }
    }

    static func hasOtherCopy(_ app: RemovalApp) -> Bool {
        let key = app.bundleID.lowercased()
        if RemovalApp.installed().contains(where: { $0.bundleID.lowercased() == key && $0.url.path != app.url.path }) { return true }
        return NSWorkspace.shared.urlsForApplications(withBundleIdentifier:app.bundleID).contains { other in
            other.resolvingSymlinksInPath().path != app.url.path && !other.path.contains("/.Trash/") &&
            FileManager.default.fileExists(atPath:other.path)
        }
    }

    static func scan(_ app: RemovalApp, shared: Bool, library: URL = library,
                     progress: @Sendable (Kind) -> Void = { _ in }) throws -> Self {
        guard !app.protected, RemovalApp.read(app.url) == app else { throw Failure.changed }
        var items = [RemovalItem](), skipped = 0
        let fm = FileManager.default
        for (kind,url) in [(Kind.app,app.url)] + candidates(app.bundleID,library:library) {
            try Task.checkCancellation()
            var st = stat()
            guard lstat(url.path, &st) == 0 else {
                if errno != ENOENT { skipped += 1 }
                continue
            }
            progress(kind)
            guard let stamp = RemovalStamp(url), url.resolvingSymlinksInPath().path == url.path,
                  kind == .app || (st.st_uid == getuid() && !url.path.hasPrefix(app.url.path + "/") &&
                      !app.url.path.hasPrefix(url.path + "/")) else { skipped += 1; continue }
            var bytes: Int64 = 0, partial = false
            let keys: Set<URLResourceKey> = [.isRegularFileKey,.fileSizeKey,.isSymbolicLinkKey,.isMountTriggerKey]
            if stamp.directory {
                guard let entries = fm.enumerator(at:url, includingPropertiesForKeys:Array(keys), errorHandler:{ _,_ in
                    partial = true
                    return true
                }) else { skipped += 1; continue }
                for case let child as URL in entries {
                    try Task.checkCancellation()
                    if let result = try? child.resourceValues(forKeys:keys) {
                        if result.isSymbolicLink == true || result.isMountTrigger == true { entries.skipDescendants() }
                        else if result.isRegularFile == true { bytes += Int64(result.fileSize ?? 0) }
                    } else { partial = true }
                }
            } else { bytes = st.st_size }
            items.append(RemovalItem(url:url,kind:kind,stamp:stamp,bytes:bytes,partial:partial))
        }
        guard items.first?.kind == .app else { throw Failure.changed }
        return Self(app:app,items:items,shared:shared,skipped:skipped)
    }

    enum Failure: LocalizedError {
        case changed, running, shared, outside, occupied
        var errorDescription: String? {
            switch self {
            case .changed: "文件发生变化或已受保护，请重新扫描。"
            case .running: "应用正在运行，请先自行退出再试。"
            case .shared: "检测到共用标识的其他版本，已保护关联文件。"
            case .outside: "废纸篓中的项目已变化或无法验证，请在访达中查看。"
            case .occupied: "原位置已有文件，未覆盖。请在废纸篓中手动恢复。"
            }
        }
    }

    func validate(_ selection: Set<URL>, running: Bool, duplicate: Bool) throws -> [RemovalItem] {
        guard !running else { throw Failure.running }
        let selected = items.filter { selection.contains($0.url) }
        guard !selected.isEmpty, selected.count == selection.count, !app.protected, RemovalApp.read(app.url) == app else { throw Failure.changed }
        let allowed = Self.candidates(app.bundleID)
        for item in selected {
            if item.kind != .app {
                guard !shared && !duplicate else { throw Failure.shared }
                guard allowed.contains(where:{ $0.0 == item.kind && $0.1 == item.url }) else { throw Failure.changed }
            } else if item.url != app.url { throw Failure.changed }
            guard !item.partial, item.matches else { throw Failure.changed }
        }
        return selected
    }
}

extension RemovalItem {
    var matches: Bool {
        url.resolvingSymlinksInPath().path == url.path && RemovalStamp(url) == stamp
    }
}
