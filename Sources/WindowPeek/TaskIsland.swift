import AppKit
import SwiftUI

struct IslandGeometry: Equatable {
    let center: CGFloat
    let top: CGFloat
    let gap: CGFloat
    let height: CGFloat

    init(frame: CGRect, safeTop: CGFloat, left: CGRect?, right: CGRect?) {
        if safeTop > 0, let left, let right, right.minX > left.maxX {
            center = (left.maxX + right.minX) / 2
            gap = right.minX - left.maxX + 10
            top = frame.maxY
            height = max(30, safeTop + 3)
        } else {
            center = frame.midX
            gap = 0
            top = frame.maxY - 4
            height = 29
        }
    }

    func contains(_ point: CGPoint, size: CGSize) -> Bool {
        abs(point.x - center) <= size.width / 2 && point.y <= top && point.y >= top - size.height
    }

    func rect(expanded: Bool, available: CGSize, count: Int = 4, recording: Bool = false) -> CGRect {
        let width = min(available.width - 16,expanded ? max(386,gap + 96) : (recording && gap > 0 ? gap + 130 : (gap > 0 ? gap + 86 : 150)))
        let bodyHeight: CGFloat = recording ? (count > 0 ? 300 + CGFloat(min(count,3)-1)*57 : 224) : (count == 0 ? 202 : 96 + CGFloat(min(4, count)) * 57)
        let h = expanded ? min(available.height - 12, height + bodyHeight) : height
        return CGRect(x:floor(center - width/2),y:top-h,width:width,height:h)
    }
}

private final class IslandPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { TaskIsland.shared.collapse() }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { cancelOperation(nil) } else { super.keyDown(with:event) }
    }
}

@MainActor final class TaskIsland: ObservableObject {
    static let shared = TaskIsland()
    private let defaults = UserDefaults.standard
    @Published var enabled = false {
        didSet { defaults.set(enabled,forKey:"island.enabled"); restart() }
    }
    @Published var codex = true {
        didSet { defaults.set(codex,forKey:"island.codex"); restart() }
    }
    @Published var claude = true {
        didSet { defaults.set(claude,forKey:"island.claude"); restart() }
    }
    @Published var hover = true {
        didSet {
            defaults.set(hover, forKey: "island.hover")
            transition?.cancel()
            if !hover && expanded && !pinned { collapse() }
        }
    }
    @Published private(set) var snapshot = AgentSessions.Snapshot()
    private(set) var expanded = false
    @Published private(set) var paused = false
    @Published private(set) var reading = false
    @Published var notice = ""
    @Published var geometry = IslandGeometry(frame:.zero,safeTop:0,left:nil,right:nil)
    var settings: (() -> Void)?
    var captureActive: (() -> Bool)?
    private var panel: IslandPanel?
    private var suspended = false
    private var monitor: Task<Void,Never>?
    private var transition: Task<Void,Never>?
    @Published private(set) var pinned = false
    @Published private(set) var recent: AgentSession?
    private var expiry: Task<Void,Never>?
    private var messageTimer: Task<Void,Never>?
    private var monitoringSince = Date()
    private var inside = false
    private var suppressHover = false
    private var announced = Set<String>()
    private var ready = false
    @Published private(set) var recording = false
    func recordingChanged(_ active:Bool) {
        recording = active
        if !active { collapse() } else { present() }
    }
    private var available: Bool { !suspended && (recording || (enabled && !paused && !sources.isEmpty)) }

    var headline: AgentSession? { active.first(where: { $0.phase == .waiting }) ?? recent ?? active.first ?? snapshot.rows.first }
    var active: [AgentSession] { snapshot.rows.filter { $0.phase.active } }
    var sources: Set<AgentSource> {
        Set(AgentSource.allCases.filter { $0 == .codex ? codex : claude })
    }

    private init() {
        enabled = defaults.bool(forKey:"island.enabled")
        codex = defaults.object(forKey:"island.codex") as? Bool ?? true
        claude = defaults.object(forKey:"island.claude") as? Bool ?? true
        hover = defaults.object(forKey:"island.hover") as? Bool ?? true
    }

    func start() {
        NotificationCenter.default.addObserver(self,selector:#selector(screenChanged),
            name:NSApplication.didChangeScreenParametersNotification,object:nil)
        ready = true
        restart()
    }

    func hideForCapture() {
        transition?.cancel()
        pinned = false
        expanded = false
        hideImmediately()
        if recording {
            transition = Task {
                while captureActive?() == true {
                    do { try await Task.sleep(for:.milliseconds(250)) } catch { return }
                }
                if !Task.isCancelled { present() }
            }
        }
    }

    private func hideImmediately() {
        inside = false
        suppressHover = false
        (panel?.contentView as? IslandFrame)?.stop()
        panel?.orderOut(nil)
    }

    func suspend(_ value: Bool) {
        suspended = value
        restart()
    }

    func pause() {
        paused.toggle()
        restart()
    }

    func restart() {
        guard ready else { return }
        monitor?.cancel()
        transition?.cancel()
        if !enabled { paused = false }
        snapshot = .init()
        announced.removeAll()
        notice = ""
        reading = false
        pinned = false
        expanded = false
        expiry?.cancel()
        messageTimer?.cancel()
        recent = nil
        hideImmediately()
        if recording { present() }
        guard enabled && !suspended && !paused && !sources.isEmpty else { return }
        let sources = sources
        reading = true
        monitoringSince = Date()
        monitor = Task { [weak self] in
            let reader = AgentSessions()
            let watcher = SessionWatch(sources: sources)
            defer { withExtendedLifetime(watcher) {} }
            for await changes in watcher.updates {
                guard !Task.isCancelled else { return }
                let result = await reader.read(sources, changes: changes)
                guard !Task.isCancelled, let self else { return }
                self.receive(result)
            }
        }
    }

    static func shouldAnnounce(_ row: AgentSession, previous: AgentSession?, since: Date, now: Date) -> Bool {
        guard [.completed, .failed, .stopped].contains(row.phase) else { return false }
        if let previous { return previous.phase.active || row.finishedTurns > previous.finishedTurns }
        return row.updated >= min(since, now.addingTimeInterval(-8))
    }

    private func receive(_ next: AgentSessions.Snapshot) {
        if reading { reading = false }
        if next != snapshot {
            let previous = Dictionary(snapshot.rows.map { ($0.id,$0) },uniquingKeysWith:{ a,_ in a })
            snapshot = next
            if let recent, next.rows.contains(where: { $0.id == recent.id && $0.phase.active }) {
                self.recent = nil
            }
            if let row = next.rows.first(where: {
                Self.shouldAnnounce($0, previous: previous[$0.id], since: monitoringSince, now: Date())
            }) {
                recent = row
                expiry?.cancel()
                expiry = Task {
                    do { try await Task.sleep(for: .seconds(8)) } catch { return }
                    recent = nil
                    present()
                }
            }
            let waiting = Set(active.filter { $0.phase == .waiting }.map(\.id))
            if !waiting.subtracting(announced).isEmpty {
                NSAccessibility.post(element:NSApp as Any,notification:.announcementRequested,
                                     userInfo:[.announcement:"AI 任务需要确认",.priority:NSAccessibilityPriorityLevel.medium.rawValue])
            }
            announced = waiting
        } else if panel?.isVisible == true {
            return
        }
        // 截图等操作会临时隐藏面板，恢复时即使会话没有改变也要重新显示。
        present()
    }

    @objc private func screenChanged() { present() }

    func reveal() {
        guard available else { settings?(); return }
        transition?.cancel()
        expanded = true
        pinned = true
        present()
        if panel?.isVisible == true { panel?.makeKey() }
    }

    func togglePin() {
        if !pinned { reveal(); return }
        pinned = false
        if !inside || !hover { collapse() }
    }

    func collapse() {
        suppressHover = inside
        transition?.cancel()
        pinned = false
        expanded = false
        present()
    }

    func pointer(_ inside: Bool, animating: Bool = false) {
        guard self.inside != inside else { return }
        self.inside = inside
        if !inside { suppressHover = false }
        transition?.cancel()
        guard !suppressHover else { return }
        guard hover, !pinned, inside != expanded else { return }
        // 掠过时不弹出，离开后留出容错时间，收起中重新进入则直接反转。
        let delay = inside ? (animating ? 0 : 70) : 145
        transition = Task {
            if delay > 0 {
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
            }
            guard !Task.isCancelled, self.inside == inside, hover, !pinned else { return }
            if inside && panel?.isVisible != true { return }
            expanded = inside
            present()
        }
    }

    private func present() {
        guard available, captureActive?() != true,
              let screen = NSScreen.screens.first(where:{ $0.safeAreaInsets.top > 0 }) ?? NSScreen.main else {
            hideImmediately()
            return
        }
        let hide = !recording && !expanded && active.isEmpty && recent == nil
        guard !hide || panel?.isVisible == true else { return }
        let layout = IslandGeometry(frame:screen.frame,safeTop:screen.safeAreaInsets.top,
                                    left:screen.auxiliaryTopLeftArea,right:screen.auxiliaryTopRightArea)
        if geometry != layout { geometry = layout }
        let rect = layout.rect(expanded:false,available:screen.frame.size,recording:recording)
        let window: IslandPanel
        if let panel { window = panel }
        else {
            window = IslandPanel(contentRect:rect,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
            window.isOpaque = false
            window.backgroundColor = .clear
            window.isReleasedWhenClosed = false
            window.hidesOnDeactivate = false
            window.hasShadow = false
            window.sharingType = .none
            window.level = NSWindow.Level(rawValue:NSWindow.Level.statusBar.rawValue + 1)
            window.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle]
            window.contentView = IslandFrame(island: self, compact: rect)
            panel = window
        }
        (window.contentView as? IslandFrame)?.move(on: screen, expanded: expanded, count: recording ? active.count : snapshot.rows.count, hide: hide)
        if !hide && !window.isVisible { window.orderFrontRegardless() }
    }

    private func feedback(_ text: String) {
        messageTimer?.cancel()
        notice = text
        messageTimer = Task {
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            notice = ""
        }
    }

    func open(_ session: AgentSession) {
        guard let link = session.link,
              let client = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.codex") else {
            feedback("请用右侧按钮复制继续命令。")
            return
        }
        NSWorkspace.shared.open([link], withApplicationAt: client, configuration: .init()) { _, error in
            Task { @MainActor in
                if error == nil { self.collapse() }
                else { self.feedback("无法打开 Codex，可右键复制继续命令。") }
            }
        }
    }

    // 只有明确按下复制按钮或菜单项时才写入剪贴板。
    func copyCommand(_ session: AgentSession) {
        let board = NSPasteboard.general
        board.clearContents()
        feedback(board.setString(session.resume, forType: .string) ? "已复制继续命令，可粘贴到终端。" : "未能复制命令。")
    }
}
