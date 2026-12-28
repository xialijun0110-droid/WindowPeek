import AppKit
import Combine
import OSLog

// 缓存只提供首帧。排序、搜索和切换目标始终来自本次实时读取的窗口列表。
struct PreviewCache {
    private struct Shot {
        let entry: WindowEntry
        let image: NSImage
        let bytes: Int
        let time: TimeInterval
    }
    private var shots: [CGWindowID: Shot] = [:]
    private let byteLimit: Int
    private(set) var bytes = 0
    static let limit = 64
    static let lifetime: TimeInterval = 90

    init(byteLimit: Int = 48 * 1024 * 1024) {
        self.byteLimit = byteLimit
    }

    mutating func clear() {
        shots.removeAll()
        bytes = 0
    }

    mutating func reconcile(_ entries: [WindowEntry], allowed: Bool, now: TimeInterval) {
        guard allowed else { clear(); return }
        // 防止窗口号复用、文档切换、窗口关闭或被排除后短暂闪出旧画面。
        var kept = Set<CGWindowID>()
        for entry in entries.prefix(Self.limit) {
            guard let shot = shots[entry.id], entry.pid == shot.entry.pid,
                  entry.appName == shot.entry.appName, entry.title == shot.entry.title,
                  now - shot.time < Self.lifetime else { continue }
            kept.insert(entry.id)
        }
        for id in shots.keys where !kept.contains(id) {
            bytes -= shots.removeValue(forKey: id)?.bytes ?? 0
        }
    }

    var images: [CGWindowID: NSImage] { shots.mapValues(\.image) }

    func needsRefresh(_ id: CGWindowID, now: TimeInterval, after age: TimeInterval) -> Bool {
        guard let shot = shots[id] else { return true }
        return now - shot.time >= age
    }

    mutating func store(_ image: NSImage, for entry: WindowEntry, bytes cost: Int, now: TimeInterval) {
        guard cost > 0, cost <= byteLimit else { return }
        let previous = shots[entry.id]?.bytes ?? 0
        guard (previous > 0 || shots.count < Self.limit), bytes - previous <= byteLimit - cost else { return }
        bytes += cost - previous
        shots[entry.id] = Shot(entry: entry, image: image, bytes: cost, time: now)
    }
}

@MainActor
final class PreviewLoader {
    static let log = Logger(subsystem: "io.github.xialijun0110-droid.WindowPeek", category: "Previews")
    private let preferences: Preferences
    private var cache = PreviewCache()
    private var lastAttempt: [CGWindowID: TimeInterval] = [:]
    private var worker: Task<Void, Never>?
    private var observers = Set<AnyCancellable>()
    private var suspended = Set<String>()
    private var presenting = false
    var onSuspend: (() -> Void)?
    var onResume: (() -> Void)?

    init(preferences: Preferences) {
        self.preferences = preferences
    }

    func start() {
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification,
                     NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            workspace.publisher(for: name).receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.schedule() }.store(in: &observers)
        }
        func observe(_ center: NotificationCenter, _ pause: Notification.Name, _ resume: Notification.Name) {
            center.publisher(for: pause).merge(with: center.publisher(for: resume)).receive(on: DispatchQueue.main)
                .sink { [weak self] note in
                    guard let self else { return }
                    if note.name == pause {
                        self.suspended.insert(pause.rawValue)
                        self.reset()
                        self.onSuspend?()
                    } else {
                        self.suspended.remove(pause.rawValue)
                        if self.suspended.isEmpty { self.onResume?() }
                        self.schedule()
                    }
                }.store(in: &observers)
        }
        observe(workspace, NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification)
        observe(workspace, NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification)
        observe(DistributedNotificationCenter.default(), .init("com.apple.screenIsLocked"), .init("com.apple.screenIsUnlocked"))
        preferences.$preloadPreviews.combineLatest(preferences.$excluded, preferences.$includeOffscreen)
            .receive(on: DispatchQueue.main).sink { [weak self] _ in
                self?.reset()
                self?.schedule()
            }.store(in: &observers)
        // 兼顾同一应用内新建窗口的情况。没有新窗口时不重复抓取整屏。
        Timer.publish(every: 15, tolerance: 3, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in self?.schedule() }.store(in: &observers)
    }

    private var enabled: Bool { preferences.preloadPreviews && suspended.isEmpty }

    private func reset() {
        worker?.cancel()
        worker = nil
        lastAttempt.removeAll()
        cache.clear()
    }

    func begin() {
        presenting = true
        worker?.cancel()
        worker = nil
    }

    func end() {
        presenting = false
        schedule()
    }

    func initialImages(_ entries: [WindowEntry], allowed: Bool) -> [CGWindowID: NSImage] {
        cache.reconcile(entries, allowed: enabled && allowed, now: CACurrentMediaTime())
        return cache.images
    }

    func refreshOrder(_ ordered: [WindowEntry], now: TimeInterval = CACurrentMediaTime()) -> [WindowEntry] {
        let hits = cache.images
        let missing = ordered.filter { hits[$0.id] == nil }
        return missing + ordered.filter { hits[$0.id] != nil && cache.needsRefresh($0.id, now: now, after: 2) }
    }

    func remember(_ image: NSImage, bitmap: CGImage, for entry: WindowEntry) {
        guard enabled else { return }
        lastAttempt[entry.id] = nil
        cache.store(image, for: entry, bytes: bitmap.bytesPerRow * bitmap.height, now: CACurrentMediaTime())
    }

    private func schedule() {
        guard enabled, !presenting, worker == nil else { return }
        worker = Task(priority: .utility) { [weak self] in
            defer { if !Task.isCancelled { self?.worker = nil } }
            do {
                try await Task.sleep(nanoseconds: 350_000_000)
                guard let self, self.enabled, !self.presenting else { return }
                guard CGPreflightScreenCaptureAccess() else { self.reset(); return }
                let entries = try await WindowList.read(offscreen: self.preferences.includeOffscreen,
                                                        excluded: Set(self.preferences.excluded))
                try Task.checkCancellation()
                let now = CACurrentMediaTime()
                self.cache.reconcile(entries, allowed: true, now: now)
                // 受保护的窗口可能始终没有画面，切应用时不要反复请求。
                self.lastAttempt = self.lastAttempt.filter { now - $0.value < 30 }
                let pending = entries.prefix(PreviewCache.limit).filter {
                    self.lastAttempt[$0.id] == nil && self.cache.needsRefresh($0.id, now: now, after: PreviewCache.lifetime)
                }
                guard !pending.isEmpty else { return }
                let scale = NSScreen.main?.backingScaleFactor ?? 2
                let width = min(480, Int(ceil(self.preferences.thumbnailWidth * scale)))
                try await WindowList.thumbnails(pending, width: width, concurrency: 2) { [weak self] entry, bitmap in
                    guard let self, !Task.isCancelled, !self.presenting else { return }
                    self.remember(NSImage(cgImage: bitmap, size: .zero), bitmap: bitmap, for: entry)
                }
                try Task.checkCancellation()
                let images = self.cache.images
                for item in pending where images[item.id] == nil { self.lastAttempt[item.id] = now }
                Self.log.info("Preloaded \(images.count, privacy: .public) of \(entries.count, privacy: .public) previews")
            } catch is CancellationError {
                return
            } catch {
                // 后台预取失败不弹窗，打开总览时仍会按需请求。
                if !Task.isCancelled {
                    Self.log.debug("Preview load failed: \((error as NSError).code, privacy: .public)")
                    if !CGPreflightScreenCaptureAccess() { self?.reset() }
                }
            }
        }
    }
}
