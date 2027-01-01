import AppKit
import Carbon

struct SpaceWindow: Identifiable, Codable, Equatable {
    var id = UUID()
    let bundle: String
    let name: String
    let title: String
    let window: CGWindowID
    let pid: pid_t
    var rect: CGRect

    static func relative(_ frame: CGRect, in screen: CGRect) -> CGRect {
        let r = frame.intersection(screen)
        guard !r.isNull, screen.width > 0, screen.height > 0 else { return .zero }
        return CGRect(x:(r.minX-screen.minX)/screen.width,y:(r.minY-screen.minY)/screen.height,
                      width:r.width/screen.width,height:r.height/screen.height)
    }

    func frame(in screen: CGRect) -> CGRect {
        let left = (screen.minX + rect.minX*screen.width).rounded()
        let top = (screen.minY + rect.minY*screen.height).rounded()
        return CGRect(x:left,y:top,width:(screen.minX+rect.maxX*screen.width).rounded()-left,
                      height:(screen.minY+rect.maxY*screen.height).rounded()-top).intersection(screen)
    }
}

struct SavedSpace: Identifiable, Codable {
    var id = UUID()
    var name: String
    var display: UInt32
    var windows: [SpaceWindow]
    var focus: UUID?
    var unminimize = true
    var openMissing = false
    var shortcut: Shortcut?
    var split: CGFloat = 0.6
    var verticalSplit: CGFloat = 0.5

    // 只计算预览中的遮挡关系，不修改捕获到的窗口次序和坐标。忽略浮点舍入造成的共边。
    var coveredWindows: Set<UUID> {
        var result = Set<UUID>()
        for (i, item) in windows.enumerated() {
            if windows.prefix(i).contains(where: { front in
                let overlap = front.rect.intersection(item.rect)
                return !overlap.isEmpty && overlap.width > 0.0001 && overlap.height > 0.0001
            }) { result.insert(item.id) }
        }
        return result
    }

    mutating func arrange(_ ratio: CGFloat) {
        split = min(0.8,max(0.2,ratio))
        let count = windows.count
        guard count > 0 else { return }
        let columns = max(1,Int(ceil(sqrt(Double(count)))))
        let rows = Int(ceil(Double(count)/Double(columns)))
        for i in windows.indices {
            if count == 1 { windows[i].rect = CGRect(x:0,y:0,width:1,height:1) }
            else if count == 3 && i > 0 {
                let y: CGFloat = i == 1 ? 0 : verticalSplit
                windows[i].rect = CGRect(x:split,y:y,width:1-split,height:i == 1 ? verticalSplit : 1-verticalSplit)
            }
            else if count <= 4 {
                let h = 1/CGFloat(count-1)
                windows[i].rect = i == 0 ? CGRect(x:0,y:0,width:split,height:1)
                    : CGRect(x:split,y:CGFloat(i-1)*h,width:1-split,height:h)
            } else {
                windows[i].rect = CGRect(x:CGFloat(i%columns)/CGFloat(columns),y:CGFloat(i/columns)/CGFloat(rows),
                                          width:1/CGFloat(columns),height:1/CGFloat(rows))
            }
        }
    }
}

struct SpaceDisplay: Identifiable {
    let id: UInt32
    let name: String
    let frame: CGRect

    @MainActor static var current: [Self] {
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        return NSScreen.screens.compactMap { screen in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32 else { return nil }
            let frame = screen.visibleFrame
            return Self(id:id,name:id == CGMainDisplayID() ? "主显示器" : screen.localizedName,
                        frame:CGRect(x:frame.minX,y:top-frame.maxY,width:frame.width,height:frame.height))
        }
    }
}

enum WorkspaceAX {
    struct Previous {
        let element: AXUIElement
        let frame: CGRect
        let minimized: Bool
    }
    struct Result {
        var previous = [Previous]()
        var applied = 0
        var focus: pid_t?
    }
    static func flag(_ element: AXUIElement,_ key: String) -> Bool {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element,key as CFString,&value) == .success && value as? Bool == true
    }

    private static func place(_ window: AXUIElement,_ frame: CGRect) -> Bool {
        var point = frame.origin, size = frame.size
        guard let pos = AXValueCreate(.cgPoint,&point), let dims = AXValueCreate(.cgSize,&size) else { return false }
        // 跨屏时原屏幕可能会限制尺寸，先移动再调整，最后校正位置。
        AXUIElementSetAttributeValue(window,kAXPositionAttribute as CFString,pos)
        AXUIElementSetAttributeValue(window,kAXSizeAttribute as CFString,dims)
        AXUIElementSetAttributeValue(window,kAXPositionAttribute as CFString,pos)
        guard let actual = WindowFocus.attributes(of:window)?.frame else { return false }
        return abs(actual.minX-frame.minX) <= 3 && abs(actual.minY-frame.minY) <= 3 &&
            abs(actual.width-frame.width) <= 3 && abs(actual.height-frame.height) <= 3
    }

    static func restore(_ items: [Previous]) -> Int {
        var done = 0
        for item in items where !flag(item.element,"AXFullScreen") {
            let ok = place(item.element,item.frame)
            if item.minimized && AXUIElementSetAttributeValue(item.element,kAXMinimizedAttribute as CFString,kCFBooleanTrue) != .success { continue }
            if ok { done += 1 }
        }
        return done
    }

    static func apply(_ space: SavedSpace, screen: CGRect, entries: [WindowEntry], excluded: Set<String>) -> Result {
        var result = Result()
        var focus: AXUIElement?
        let grouped = Dictionary(grouping:space.windows,by:\.bundle)
        for (bundle,items) in grouped where !excluded.contains(bundle) {
            let running = NSRunningApplication.runningApplications(withBundleIdentifier:bundle)
            for app in running where app.processIdentifier != getpid() && app.activationPolicy == .regular {
                let pid = app.processIdentifier
                let element = AXUIElementCreateApplication(pid)
                AXUIElementSetMessagingTimeout(element,0.4)
                var raw: CFTypeRef?
                guard AXUIElementCopyAttributeValue(element,kAXWindowsAttribute as CFString,&raw) == .success,
                      let list = raw as? [AXUIElement] else { continue }
                let windows = list.filter { w in
                    var role: CFTypeRef?
                    return AXUIElementCopyAttributeValue(w,kAXSubroleAttribute as CFString,&role) == .success &&
                        role as? String == kAXStandardWindowSubrole && !flag(w,"AXFullScreen") && !flag(w,kAXModalAttribute)
                }
                let metadata = windows.map { WindowFocus.attributes(of:$0) ?? ("",nil) }
                var used = Set<Int>()
                for item in items where running.count == 1 || item.pid == pid {
                    let entry = entries.first { $0.pid == pid && item.pid == pid && $0.id == item.window }
                    let title = entry.flatMap { $0.title.isEmpty ? nil : $0.title } ?? item.title
                    let match = WindowFocus.match(title:title,frame:entry?.frame ?? .null,candidates:metadata)
                    // 找不到原窗口时，只允许同应用单个普通窗口回退。重复标题无法消歧时跳过。
                    guard let i = match ?? (items.count == 1 && windows.count == 1 ? 0 : nil),
                          used.insert(i).inserted, let before = metadata[i].frame else { continue }
                    let target = item.frame(in:screen), w = windows[i]
                    guard target.width >= 80, target.height >= 48 else { continue }
                    let minimized = flag(w,kAXMinimizedAttribute)
                    if minimized {
                        guard space.unminimize, AXUIElementSetAttributeValue(w,kAXMinimizedAttribute as CFString,kCFBooleanFalse) == .success else { continue }
                    }
                    result.previous.append(Previous(element:w,frame:before,minimized:minimized))
                    if place(w,target) { result.applied += 1 }
                    AXUIElementPerformAction(w,kAXRaiseAction as CFString)
                    if item.id == space.focus { focus = w; result.focus = pid }
                }
            }
        }
        if let focus { AXUIElementPerformAction(focus,kAXRaiseAction as CFString) }
        return result
    }
}

@MainActor final class WorkspaceStore: ObservableObject {
    static let shared = WorkspaceStore()
    @Published private(set) var list: [SavedSpace] = []
    @Published var draft: SavedSpace?
    @Published var available: [SpaceWindow] = []
    @Published var message = ""
    @Published var busy = false
    @Published var recording = false
    @Published var previous = [WorkspaceAX.Previous]()
    var settings: (() -> Void)?
    var windows: (() -> Void)?
    var notice: ((String) -> Void)?
    var exclusions: () -> Set<String> = { [] }
    var canSwitch: () -> Bool = { true }
    var reserved: (Shortcut) -> Bool = { _ in false }
    private var keys = [UUID:GlobalHotKey]()
    private var recorder: Any?
    private var panel: WorkspacePanel?
    private let key = "savedWorkspaces.v1"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey:key) {
            do { list = try JSONDecoder().decode([SavedSpace].self,from:data) }
            catch { message = "工作区数据无法读取，请检查本地设置。" }
        }
    }

    func show() {
        guard canSwitch(), !busy, !recording else { return }
        dismiss()
        panel = WorkspacePanel(store:self)
        panel?.makeKeyAndOrderFront(nil)
    }
    func dismiss() { panel?.orderOut(nil); panel = nil }

    func record() {
        stopRecording()
        recording = true
        recorder = NSEvent.addLocalMonitorForEvents(matching:.keyDown) { [weak self] event in
            guard let self else { return event }
            if event.keyCode == kVK_Escape { self.stopRecording() }
            else if let shortcut = Shortcut(keyCode:event.keyCode,modifiers:event.modifierFlags) {
                self.draft?.shortcut = shortcut; self.stopRecording()
            } else { self.message = "请按包含 ⌃、⌥ 或 ⌘ 的组合键。" }
            return nil
        }
    }
    func stopRecording() {
        if let recorder { NSEvent.removeMonitor(recorder) }
        recorder = nil; if recording { recording = false }
    }

    func registerShortcuts() {
        for space in list where !bind(space) { message = "「\(space.name)」的快捷键已被占用，请重新录入。" }
    }
    private func bind(_ space: SavedSpace) -> Bool {
        let id = space.id
        guard let shortcut = space.shortcut else { keys[id] = nil; return true }
        guard !reserved(shortcut), !list.contains(where: { $0.id != id && $0.shortcut == shortcut }) else { return false }
        let binding = keys[id] ?? GlobalHotKey()
        guard binding.register(shortcut,for:.spaces) == noErr else { return false }
        binding.onPress = { [weak self] _,_ in
            guard let self, !self.recording, self.canSwitch(), let item = self.list.first(where: { $0.id == id }) else { return }
            self.apply(item)
        }
        keys[id] = binding
        return true
    }

    func edit(_ space: SavedSpace? = nil) {
        guard !busy else { return }
        dismiss(); stopRecording(); busy = true; message = ""; settings?()
        let screens = SpaceDisplay.current
        guard let display = screens.first(where: { $0.id == space?.display }) ?? screens.first(where: { $0.id == CGMainDisplayID() }) ?? screens.first else {
            message = "没有可用显示器"; busy = false; return
        }
        let excluded = exclusions()
        Task {
            defer { busy = false }
            do {
                let entries = try await WindowList.read(offscreen:false,excluded:excluded)
                available = entries.compactMap { entry in
                    guard let app = NSRunningApplication(processIdentifier:entry.pid), let bundle = app.bundleIdentifier,
                          app.activationPolicy == .regular else { return nil }
                    let source = screens.max { a,b in
                        let r = a.frame.intersection(entry.frame), s = b.frame.intersection(entry.frame)
                        return r.width*r.height < s.width*s.height
                    } ?? display
                    let rect = SpaceWindow.relative(entry.frame,in:source.frame)
                    guard rect.width > 0, rect.height > 0 else { return nil }
                    return SpaceWindow(bundle:bundle,name:entry.appName,title:entry.title,window:entry.id,pid:entry.pid,rect:rect)
                }
                let initial = available.filter { item in
                    entries.contains { $0.id == item.window && display.frame.contains(CGPoint(x:$0.frame.midX,y:$0.frame.midY)) }
                }
                draft = space ?? SavedSpace(name:"工作区 \(list.count+1)",display:display.id,windows:initial,focus:initial.first?.id)
                draft?.display = display.id
            } catch { message = "无法读取窗口，请检查屏幕录制权限。" }
        }
    }
    func save(_ space: SavedSpace) {
        stopRecording()
        var value = space
        value.name = space.name.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !value.name.isEmpty, !space.windows.isEmpty else { message = "请输入名称并至少选择一个窗口"; return }
        if !space.windows.contains(where: { $0.id == space.focus }) { value.focus = space.windows.first?.id }
        var next = list.filter { $0.id != space.id }
        next.insert(value,at:min(next.count,list.firstIndex(where: { $0.id == space.id }) ?? list.count))
        do {
            let data = try JSONEncoder().encode(next)
            guard bind(value) else { message = "此快捷键已被占用，请换一个组合键"; return }
            defaults.set(data,forKey:key); list = next; draft = nil; message = ""
        } catch { message = error.localizedDescription }
    }
    func remove(_ id: UUID) {
        let next = list.filter { $0.id != id }
        do {
            defaults.set(try JSONEncoder().encode(next),forKey:key)
            list = next; keys[id] = nil
        } catch { message = error.localizedDescription }
    }

    func apply(_ space: SavedSpace) {
        guard !busy, !recording, canSwitch() else { return }
        dismiss()
        guard AXIsProcessTrusted() else {
            message = "切换工作区需要「辅助功能」权限，请在通用设置中开启。"
            settings?(); return
        }
        let screens = SpaceDisplay.current
        guard let display = screens.first(where:{ $0.id == space.display }) ?? screens.first else { return }
        busy = true; message = ""
        let excluded = exclusions()
        Task {
            defer { busy = false }
            if space.openMissing {
                var launched = false
                for bundle in Set(space.windows.map(\.bundle)).subtracting(excluded) where NSRunningApplication.runningApplications(withBundleIdentifier:bundle).isEmpty {
                    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier:bundle) else { continue }
                    let config = NSWorkspace.OpenConfiguration(); config.activates = false
                    do { _ = try await NSWorkspace.shared.openApplication(at:url,configuration:config); launched = true }
                    catch { message = "部分应用无法打开" }
                }
                if launched { try? await Task.sleep(for:.milliseconds(850)) }
            }
            do {
                let entries = try await WindowList.read(offscreen:true,excluded:excluded)
                guard canSwitch() else { return }
                let result = await Task.detached(priority:.userInitiated) {
                    WorkspaceAX.apply(space,screen:display.frame,entries:entries,excluded:excluded)
                }.value
                previous = result.previous
                if let pid = result.focus { NSRunningApplication(processIdentifier:pid)?.activate() }
                let fallback = display.id == space.display ? "" : " · 已改用主屏"
                message = "「\(space.name)」已匹配布局 \(result.applied)/\(space.windows.count) 个窗口" + fallback
                if result.applied < space.windows.count { message += "，部分窗口未找到或受尺寸限制" }
                notice?(message)
            } catch { message = error.localizedDescription; notice?(message) }
        }
    }
    func undo() {
        guard !busy, !previous.isEmpty else { return }
        let items = previous
        busy = true
        Task {
            let count = await Task.detached { WorkspaceAX.restore(items) }.value
            previous = []; busy = false
            message = "已还原 \(count)/\(items.count) 个窗口"
        }
    }
}
