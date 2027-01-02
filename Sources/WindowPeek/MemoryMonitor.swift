import AppKit
import SwiftUI

@MainActor
final class MemoryOptions: ObservableObject {
    private let defaults: UserDefaults
    var changed: (() -> Void)?
    @Published var status: Bool { didSet { save(status, "memoryStatus") } }
    @Published var menuStyle: MonitorMenuStyle { didSet { save(menuStyle.rawValue, "monitorMenuStyle") } }
    @Published var memoryStyle: MonitorMemoryStyle { didSet { save(memoryStyle.rawValue, "monitorMemoryStyle") } }
    @Published var overview: Bool { didSet { save(overview, "memoryOverview") } }
    @Published var alerts: Bool { didSet { save(alerts, "memoryAlerts") } }
    @Published var gigabytes: Int { didSet { save(gigabytes, "memoryGB") } }
    @Published var minutes: Int { didSet { save(minutes, "memoryMinutes") } }
    @Published var protected: Set<String> {
        didSet { defaults.set(protected.sorted(), forKey: "memoryProtected") }
    }
    var threshold: UInt64 { UInt64(max(1, gigabytes)) * MemoryFormat.gib }
    var active: Bool { (status && menuStyle != .rates) || overview || alerts }
    var showsNetwork: Bool { status && menuStyle != .memory }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        status = defaults.object(forKey: "memoryStatus") as? Bool ?? true
        menuStyle = defaults.string(forKey: "monitorMenuStyle").flatMap(MonitorMenuStyle.init(rawValue:)) ?? .combined
        memoryStyle = defaults.string(forKey: "monitorMemoryStyle").flatMap(MonitorMemoryStyle.init(rawValue:)) ?? .balance
        overview = defaults.object(forKey: "memoryOverview") as? Bool ?? true
        alerts = defaults.bool(forKey: "memoryAlerts")
        let limit = defaults.integer(forKey: "memoryGB")
        gigabytes = (1...128).contains(limit) ? limit : 5
        let duration = defaults.integer(forKey: "memoryMinutes")
        minutes = [1, 3, 5, 10, 15].contains(duration) ? duration : 5
        protected = Set(defaults.stringArray(forKey: "memoryProtected") ?? [])
    }

    private func save(_ value: Any, _ key: String) {
        defaults.set(value, forKey: key)
        changed?()
    }

    func toggleProtection(_ id: String) {
        if protected.contains(id) { protected.remove(id) }
        else { protected.insert(id) }
    }
}

@MainActor
final class MemoryMonitor: NSObject, ObservableObject, NSPopoverDelegate {
    static let shared = MemoryMonitor()
    let options: MemoryOptions
    let network = MemoryNetworkFeed()
    private var lastMenuLabel: MonitorMenuLabel?
    var onSettings: (() -> Void)?
    var onNotice: ((String) -> Void)?
    var canPresent: (() -> Bool)?
    @Published private(set) var snapshot: MemorySnapshot?
    @Published private(set) var failed = false
    @Published private(set) var prompt: MemoryQuitPrompt?
    @Published private(set) var quitStatus = MemoryQuitStatus()
    private var decision: CheckedContinuation<Bool, Never>?
    private var handlingQuit = false
    private(set) var activity = MemoryActivity()
    private var owners = [Int32: String]()
    private var totals = [String: UInt64]()
    // 仅缓存本次采样中用于显示按钮的检查。真正退出前仍由 MemoryActions 独立核验两次。
    private var quitAvailability = [String: Bool]()
    func canOfferQuit(_ group: MemoryGroup) -> Bool {
        guard let id = group.bundleID, !options.protected.contains(id) else { return false }
        if let value = quitAvailability[group.id] { return value }
        let value = MemoryActions.canQuit(group, protected: options.protected)
        quitAvailability[group.id] = value
        return value
    }

    private var item: NSStatusItem?
    private var pendingMenuUpdate: DispatchWorkItem?
    private weak var anchor: NSStatusBarButton?
    private var menuButton: NSStatusBarButton? { options.status ? item?.button : nil }
    private let popover = NSPopover()
    private var timer: Timer?
    private var pending = false
    private var suspended = false
    private var session = 0
    private var generation = 0
    private var running = false
    private var presenting = false
    private var lastTarget: (date: Date, used: UInt64, targets: Set<String>)?
    private let queue = DispatchQueue(label: "Linxi.Memory", qos: .utility)
    private final class Worker: @unchecked Sendable {
        // 系统查询和 CPU 差值的上一次读数仅由串行采样队列访问。
        var reader: MemoryReader?
        func sample() -> MemorySnapshot? {
            if reader == nil { reader = MemoryReader() }
            return reader?.sample()
        }
    }
    private let worker = Worker()
    var showInOverview: Bool { options.overview }
    func bytes(for pid: Int32) -> UInt64? { owners[pid].flatMap { totals[$0] } }

    init(defaults: UserDefaults = .standard) {
        options = MemoryOptions(defaults: defaults)
        super.init()
        popover.behavior = .transient
        popover.delegate = self
        network.onChange = { [weak self] in
            guard let self, self.options.showsNetwork else { return }
            self.updateStatus()
        }
        options.changed = { [weak self] in self?.optionsChanged() }
    }

    func start(anchor: NSStatusBarButton?) {
        guard !running else { return }
        running = true
        self.anchor = anchor
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(didActivate(_:)),
            name: NSWorkspace.didActivateApplicationNotification, object: nil)
        updateMenu()
        schedule()
    }

    @objc private func didActivate(_ notification: Notification) {
        guard !suspended,
              let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              let id = owners[app.processIdentifier] else { return }
        activity.activated(id, at: Date())
    }

    private func optionsChanged() {
        guard running else { return }
        // 让原生开关先完成点击处理。连续更改只按最新选项更新一次菜单栏，
        // 采样开关和提醒计时仍即时生效，不等待菜单栏绘制。
        if pendingMenuUpdate == nil {
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.pendingMenuUpdate = nil
                self.updateMenu()
            }
            pendingMenuUpdate = work
            DispatchQueue.main.async(execute: work)
        }
        activity.resetReminders()
        schedule()
    }

    private func updateMenu() {
        guard running else { return }
        if options.status && item == nil {
            let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            item = status
            if let button = status.button {
                button.imagePosition = .imageOnly
                lastMenuLabel = nil
                button.target = self
                button.action = #selector(toggle)
            }
        }
        // 切换时复用系统创建的按钮，退出时再移除。隐藏后快捷键仍从主图标打开面板。
        if let item, item.isVisible != options.status {
            if !options.status { close() }
            item.isVisible = options.status
        }
        updateStatus()
    }

    private func updateStatus() {
        guard pendingMenuUpdate == nil, let button = menuButton else { return }
        let label = MonitorMenuLabel(style: options.menuStyle, display: options.memoryStyle,
                                     data: snapshot, network: network.history, memoryFailed: failed)
        guard lastMenuLabel != label else { return }
        lastMenuLabel = label
        button.image = label.image()
        button.toolTip = label.description
        button.setAccessibilityLabel("系统监控，" + label.description)
    }

    func stop() {
        running = false
        pendingMenuUpdate?.cancel()
        pendingMenuUpdate = nil
        session += 1
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        close()
        if let item { NSStatusBar.system.removeStatusItem(item) }
        item = nil
        schedule()
    }

    func suspend(_ value: Bool) {
        suspended = value
        if value { session += 1; close() }
        schedule()
    }

    private func schedule() {
        timer?.invalidate()
        timer = nil
        network.setActive(running && !suspended && (presenting || options.showsNetwork))
        guard running, !suspended, options.active || presenting else {
            generation += 1
            activity = MemoryActivity()
            if snapshot != nil { snapshot = nil }
            updateStatus()
            owners.removeAll()
            totals.removeAll()
            lastTarget = nil
            queue.async { [worker] in worker.reader = nil }
            return
        }
        refresh()
        let timer = Timer(timeInterval: presenting ? 3 : 10, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        timer.tolerance = presenting ? 0.3 : 1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func refresh() {
        guard !pending, running, !suspended, options.active || presenting else { return }
        pending = true
        let ticket = generation
        queue.async { [worker, weak self] in
            let result = worker.sample()
            DispatchQueue.main.async {
                guard let self else { return }
                self.pending = false
                guard self.generation == ticket else { self.refresh(); return }
                self.receive(result)
            }
        }
    }

    func receive(_ result: MemorySnapshot?) {
        quitAvailability.removeAll(keepingCapacity: true)
        owners.removeAll(keepingCapacity: true)
        totals.removeAll(keepingCapacity: true)
        if failed != (result == nil) { failed = result == nil }
        guard let result else {
            snapshot = nil
            activity = MemoryActivity()
            updateStatus()
            return
        }
        for group in result.groups {
            let id = group.id
            for process in group.processes { owners[process.pid] = id }
            totals[id] = group.bytes
        }
        if let notice = activity.record(result, frontmost: NSWorkspace.shared.frontmostApplication?.processIdentifier,
           threshold: options.threshold, remindAfter: options.alerts ? Double(options.minutes * 60) : nil) {
            onNotice?(notice)
        }
        snapshot = result
        updateStatus()
        if let lastTarget, result.date > lastTarget.date {
            self.lastTarget = nil
            // 系统总量还受缓存及其他进程影响，不能把选中应用的账面占用当成释放量。
            guard result.date.timeIntervalSince(lastTarget.date) < 25,
                  !lastTarget.targets.isSubset(of: Set(totals.keys)) else { return }
            let decrease = lastTarget.used > result.used ? lastTarget.used - result.used : 0
            if decrease >= 1 << 20 {
                quitStatus.decrease = decrease
            }
        }
    }

    @objc func toggle() {
        if popover.isShown { close() } else { show() }
    }

    func show(pid: Int32? = nil, services: Bool = false) {
        guard running, !suspended, !popover.isShown, canPresent?() ?? true,
              let button = menuButton ?? anchor else { return }
        presenting = true
        schedule()
        let area = button.window?.screen?.visibleFrame.size ?? NSSize(width: 768, height: 640)
        let size = NSSize(width: min(438, area.width - 24), height: min(688, area.height - 38))
        let view = MemoryDashboard(monitor: self, target: pid, services: services)
            .frame(width: size.width, height: size.height)
        popover.contentViewController = NSHostingController(rootView: view)
        popover.contentSize = size
        popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    func close() {
        respondToQuit(false)
        popover.close()
    }

    func popoverShouldClose(_ popover: NSPopover) -> Bool {
        if prompt != nil {
            respondToQuit(false)
            return false
        }
        return !handlingQuit
    }

    func popoverDidClose(_ notification: Notification) {
        guard !popover.isShown else { return }
        presenting = false
        respondToQuit(false)
        session += 1
        quitStatus = MemoryQuitStatus()
        lastTarget = nil
        popover.contentViewController = nil
        schedule()
    }

    func openSettings() {
        close()
        onSettings?()
    }

    /// 确认层复用当前面板，保留搜索、选中行和滚动视图。离开面板时只取消未决请求。
    func askToQuit(_ groups: [MemoryGroup], force: Bool) async -> Bool {
        guard !groups.isEmpty, !force || groups.count == 1, decision == nil, !suspended,
              !Task.isCancelled else { return false }
        return await withCheckedContinuation { reply in
            decision = reply
            prompt = MemoryQuitPrompt(groups: groups, force: force)
        }
    }

    func respondToQuit(_ approve: Bool) {
        guard let decision, let prompt else { return }
        self.decision = nil
        self.prompt = nil
        if approve {
            lastTarget = nil
            quitStatus = MemoryQuitStatus(pending: Set(prompt.groups.map(\.id)))
        }
        decision.resume(returning: approve)
    }

    func dismissResult() {
        guard quitStatus.pending.isEmpty else { return }
        quitStatus = MemoryQuitStatus()
        lastTarget = nil
    }

    func requestQuit(_ groups: [MemoryGroup], force: Bool) {
        guard !groups.isEmpty, running, presenting, !suspended, !handlingQuit else { return }
        let ticket = session
        handlingQuit = true
        Task { @MainActor in
            defer { handlingQuit = false }
            guard session == ticket, presenting, !suspended else { return }
            var before: UInt64?
            let outcome = await MemoryActions.request(groups, force: force, protection: {
                if self.suspended || !self.running || self.session != ticket {
                    return Set(groups.compactMap(\.bundleID))
                }
                return self.options.protected
            }, confirm: { groups, force in
                guard self.session == ticket, self.presenting,
                      await self.askToQuit(groups, force: force) else { return false }
                before = self.snapshot?.used
                return self.session == ticket && !self.suspended
            })
            guard ticket == session, !suspended, let outcome else { return }
            quitStatus = MemoryQuitStatus(result: outcome)
            // 只对实际退出的实例跟踪系统总量变化，不把请求失败和未保存的文档算成释放量。
            if let before, groups.count > 1, !outcome.exitedIDs.isEmpty {
                lastTarget = (Date().addingTimeInterval(3), before, outcome.exitedIDs)
            }
            refresh()
        }
    }
}
