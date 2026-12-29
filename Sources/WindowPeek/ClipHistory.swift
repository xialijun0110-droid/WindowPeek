import AppKit
import Combine
import Carbon

enum ClipFilter: String, CaseIterable {
    case all = "全部", text = "文本", image = "图片", files = "文件", favorites = "收藏"
}

extension ClipContent {
    var category: ClipFilter {
        switch self {
        case .text: .text
        case .image: .image
        case .files: .files
        }
    }
    var title: String {
        if case let .text(_, rtf, html) = self, rtf != nil || html != nil { return "富文本" }
        return category.rawValue
    }
}

extension ClipEntry {
    func matches(_ filter: ClipFilter, query: String) -> Bool {
        guard filter == .all || content.category == filter || (filter == .favorites && favorite) else { return false }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if term.isEmpty || sourceName.localizedStandardContains(term) { return true }
        switch content {
        case let .text(string, _, _): return string.localizedStandardContains(term)
        case .image: return false
        case let .files(urls): return urls.contains { $0.lastPathComponent.localizedStandardContains(term) }
        }
    }
}

enum ClipPolicy {
    // Carbon 全局快捷键先于面板收到事件。保留原操作，卡片不显示或处理被占用的数字。
    static func reservedNumbers(_ shortcuts: [Shortcut]) -> Set<Int> {
        Set(shortcuts.compactMap { value -> Int? in
            guard value.modifiers == .command, let char = value.menuKey,
                  let n = Int(char), (1...9).contains(n) else { return nil }
            return n
        })
    }

    static let days = [1, 7, 30, 90]
    static let limit = ClipVault.maxCount
    static let budget = ClipVault.maxBytes

    // 在应用切换的空隙里也要排除前一个来源。应用提供的来源标识不能用来绕过前台排除。
    static func excluded(_ bundle: String?, by list: [String]) -> Bool {
        guard let bundle, !bundle.isEmpty else { return true }
        let id = bundle.lowercased()
        let protected = ["com.apple.passwords", "com.apple.keychainaccess", "com.agilebits.",
                         "com.1password.", "com.bitwarden.", "com.keepassxc.", "org.keepassxc."]
        return protected.contains { id.hasPrefix($0) } || list.contains { $0.caseInsensitiveCompare(bundle) == .orderedSame }
    }

    static func prune(_ entries: [ClipEntry], days: Int, now: Date) -> [ClipEntry] {
        let cutoff = now.addingTimeInterval(-Double(days) * 86400)
        return entries.filter { $0.favorite || $0.date > cutoff }
    }

    static func inserting(_ entry: ClipEntry, into entries: [ClipEntry]) -> [ClipEntry]? {
        var list = entries
        var next = entry
        if let i = list.firstIndex(where: { $0.content == entry.content }) {
            let previous = list.remove(at: i)
            next = ClipEntry(id: previous.id, date: entry.date, sourceName: entry.sourceName,
                             sourceBundle: entry.sourceBundle, content: entry.content, favorite: previous.favorite)
        }
        var cost = list.reduce(entry.content.cost) { $0 + $1.content.cost }
        while list.count >= limit || cost > budget {
            guard let i = list.lastIndex(where: { !$0.favorite }) else { return nil }
            cost -= list.remove(at: i).content.cost
        }
        return [next] + list
    }
}

@MainActor
final class ClipHistory: ObservableObject {
    @Published private(set) var entries = [ClipEntry]()
    @Published private(set) var enabled: Bool
    @Published private(set) var paused: Bool
    @Published private(set) var loaded = false
    @Published private(set) var error: String?
    @Published private(set) var accessWarning: String?
    @Published var excluded: [String] {
        didSet {
            defaults.set(excluded, forKey: "clipExcluded")
            if monitor != nil { baseline() }
        }
    }
    @Published var days: Int {
        didSet {
            defaults.set(days, forKey: "clipDays")
            prune()
        }
    }

    var onEnabled: ((Bool) -> Void)?
    private let defaults: UserDefaults
    // 只有 disk 串行队列能接触非线程安全的钥匙串缓存。
    private final class Storage: @unchecked Sendable {
        let vault: ClipVault
        init(_ vault: ClipVault) { self.vault = vault }
    }
    private let storage: Storage
    private let boardProvider: () -> NSPasteboard
    private let disk = DispatchQueue(label: "Linxi.ClipVault", qos: .utility)
    private var monitor: Timer?
    private var expiry: Timer?
    private var activation: AnyCancellable?
    private var generation = 0
    private var lastChange = 0
    private var suspended = false
    private var saveInFlight = false
    private var needsSave = false
    private var failed = false

    init(defaults: UserDefaults = .standard, vault: ClipVault = ClipVault(),
         board: @escaping () -> NSPasteboard = { .general }) {
        self.storage = Storage(vault)
        self.boardProvider = board
        self.defaults = defaults
        enabled = defaults.bool(forKey: "clipEnabled")
        paused = defaults.bool(forKey: "clipPaused")
        excluded = defaults.stringArray(forKey: "clipExcluded") ?? []
        let stored = defaults.integer(forKey: "clipDays")
        days = ClipPolicy.days.contains(stored) ? stored : 7
    }

    func start() {
        guard enabled, !loaded else { return }
        generation += 1
        let ticket = generation
        if error != nil { error = nil }
        disk.async { [weak self, storage] in
            let result = Result { try storage.vault.load() }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == ticket, self.enabled else { return }
                switch result {
                case .success(let records):
                    self.loaded = true
                    self.entries = records
                    self.prune()
                    self.configureMonitor()
                case .failure:
                    self.error = "无法解锁或读取本机历史。请检查钥匙串和存储空间，原记录已保留。"
                }
            }
        }
    }

    func setEnabled(_ value: Bool, waitForSave: Bool = true) {
        guard value != enabled else { return }
        let pending = !value && loaded && (failed || saveInFlight || needsSave)
        if pending && waitForSave && !flush() { return }
        if !value && paused {
            paused = false
            defaults.set(false, forKey: "clipPaused")
        }
        enabled = value
        defaults.set(value, forKey: "clipEnabled")
        // 点击关闭时立即停止读取。若仍有写入，沿用串行保存队列，成功后再释放记录。
        // 期间重新打开则复用尚未卸载的记录，并重新取基线，跳过关闭期间的复制。
        if value {
            if loaded { configureMonitor() } else { start() }
        } else {
            configureMonitor()
            if pending && !waitForSave {
                if !saveInFlight { persist() }
            } else {
                unload()
            }
        }
        onEnabled?(value)
    }

    private func unload() {
        generation += 1
        disk.async { [storage] in storage.vault.close() }
        if !entries.isEmpty { entries = [] }
        if loaded { loaded = false }
        if error != nil { error = nil }
    }

    func setPaused(_ value: Bool) {
        guard paused != value else { return }
        paused = value
        defaults.set(value, forKey: "clipPaused")
        configureMonitor()
    }

    func suspend(_ value: Bool) {
        suspended = value
        configureMonitor()
    }

    private func baseline() {
        lastChange = boardProvider().changeCount
    }

    private func configureMonitor() {
        monitor?.invalidate()
        monitor = nil
        expiry?.invalidate()
        expiry = nil
        activation = nil
        if accessWarning != nil { accessWarning = nil }
        guard enabled, loaded, !suspended else { return }
        prune()
        let exp = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.prune() }
        }
        exp.tolerance = 20
        expiry = exp
        guard !paused, !failed else { return }
        baseline()
        // 先处理切出应用的最后一次复制，避免把内容误归到接下来激活的应用。
        activation = NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didDeactivateApplicationNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                MainActor.assumeIsolated {
                    self?.poll(source: note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
                }
            }
        let timer = Timer(timeInterval: 0.35, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll(source: NSWorkspace.shared.frontmostApplication) }
        }
        timer.tolerance = 0.07
        monitor = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func poll(source: NSRunningApplication?) {
        guard monitor != nil else { return }
        poll(sourceName: source?.localizedName ?? "未知应用", bundle: source?.bundleIdentifier,
             secureInput: IsSecureEventInputEnabled())
    }

    func poll(sourceName: String, bundle: String?, secureInput: Bool) {
        guard monitor != nil else { return }
        let board = boardProvider()
        let change = board.changeCount
        guard change != lastChange else { return }
        lastChange = change
        guard !secureInput, !ClipPolicy.excluded(bundle, by: excluded) else { return }
        // 系统设为「询问」后，不在每次复制时反复触发权限弹窗。
        if #available(macOS 15.4, *), board.accessBehavior == .alwaysDeny || board.accessBehavior == .ask {
            if accessWarning == nil { accessWarning = "请在系统设置的「粘贴自其他 App」中允许\(AppBrand.name)访问，然后重新复制。" }
            return
        }
        if accessWarning != nil { accessWarning = nil }
        guard let content = ClipPasteboard.read(board), board.changeCount == change,
              monitor != nil, !ClipPolicy.excluded(bundle, by: excluded) else { return }
        let entry = ClipEntry(id: UUID(), date: Date(), sourceName: sourceName,
                              sourceBundle: bundle, content: content, favorite: false)
        if let list = ClipPolicy.inserting(entry, into: entries) {
            entries = list
            persist()
        } else {
            accessWarning = "收藏已占满历史空间，请删除部分收藏。"
        }
    }

    func restore(_ entry: ClipEntry) -> Bool {
        guard enabled, loaded, ClipPasteboard.write(entry.content, to: boardProvider()) else { return false }
        baseline()
        return true
    }

    func favorite(_ id: UUID) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[i].favorite.toggle()
        entries = ClipPolicy.prune(entries, days: days, now: Date())
        persist()
    }

    func remove(_ id: UUID) {
        entries.removeAll { $0.id == id }
        persist()
    }

    func clear() {
        guard loaded else { return }
        if monitor != nil { baseline() }
        entries = []
        persist()
    }

    func prune() {
        guard loaded else { return }
        let kept = ClipPolicy.prune(entries, days: days, now: Date())
        if kept.count != entries.count {
            entries = kept
            persist()
        }
    }

    func retry() {
        if loaded { persist() } else { start() }
    }

    // 写入只在串行后台队列发生。连着复制大图时只保留最后一次待写快照。
    private func persist() {
        guard loaded else { return }
        if saveInFlight { needsSave = true; return }
        saveInFlight = true
        let ticket = generation
        disk.async { [weak self, entries, storage] in
            let result = Result { try storage.vault.save(entries) }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == ticket else { return }
                self.saveInFlight = false
                if self.needsSave { self.needsSave = false; self.persist(); return }
                if case .failure = result {
                    self.saveFailed()
                    // 失败时恢复重试入口。failed 会拦住监听，不能自动恢复记录。
                    if !self.enabled { self.setEnabled(true) }
                } else if !self.enabled {
                    self.failed = false
                    self.unload()
                } else if self.failed {
                    self.failed = false
                    self.error = nil
                    self.configureMonitor()
                }
            }
        }
    }

    private func saveFailed() {
        failed = true
        error = "历史未能保存，已暂停记录。请检查磁盘空间和钥匙串后重试。"
        configureMonitor()
    }

    @discardableResult
    func flush() -> Bool {
        guard loaded, failed || saveInFlight || needsSave else { return true }
        do {
            try disk.sync { try storage.vault.save(entries) }
            saveInFlight = false
            needsSave = false
            failed = false
            return true
        } catch {
            saveFailed()
            return false
        }
    }
}
