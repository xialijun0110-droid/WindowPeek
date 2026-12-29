import AppKit
import ApplicationServices

enum WindowFocus {
    @MainActor private static var pending: Task<Void, Never>?
    @MainActor private static var closeAlert: NSAlert?
    private static let messageTimeout: Float = 0.25
    private static let unsafeToClose = "无法唯一确认窗口，请在原应用中关闭"
    private enum CloseChoice { case cancel, window, application }

    @MainActor static func cancel() {
        pending?.cancel()
        pending = nil
        if let closeAlert, NSApp.modalWindow === closeAlert.window { NSApp.abortModal() }
    }

    @MainActor static func activate(_ entry: WindowEntry, completion: @escaping (String?) -> Void) {
        start(entry, closing: false, completion: completion)
    }

    @MainActor static func close(_ entry: WindowEntry, askToQuit: Bool = true, completion: @escaping (String?) -> Void) {
        start(entry, closing: true, askToQuit: askToQuit, completion: completion)
    }

    @MainActor private static func start(_ entry: WindowEntry, closing: Bool, askToQuit: Bool = false,
                                         completion: @escaping (String?) -> Void) {
        cancel()
        pending = Task {
            let message = await perform(entry, closing: closing, askToQuit: askToQuit)
            guard !Task.isCancelled else { return }
            pending = nil
            completion(message)
        }
    }

    // 公开 AX 接口没有 CGWindowID。只在同一进程中匹配，重名时用全局坐标消歧。
    static func match(title: String, frame: CGRect, candidates: [(title: String, frame: CGRect?)]) -> Int? {
        let target = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let named = candidates.indices.filter {
            !target.isEmpty && candidates[$0].title.trimmingCharacters(in: .whitespacesAndNewlines) == target
        }
        let indices = named.isEmpty ? Array(candidates.indices) : named
        let aligned = indices.filter { sameFrame(frame, candidates[$0].frame) }
        if aligned.count == 1 { return aligned[0] }
        return named.count == 1 ? named[0] : nil
    }

    // 关闭不允许只凭标题或只凭坐标推测。未命名、缺少关键数据和重复结果都拒绝。
    static func closeMatch(title: String, frame: CGRect, candidates: [(title: String, frame: CGRect?)]) -> Int? {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let possible = candidates.indices.filter { index in
            let item = candidates[index]
            return (item.title.isEmpty || item.title == title) && (item.frame == nil || sameFrame(frame, item.frame))
        }
        guard possible.count == 1, let index = possible.first, candidates[index].title == title,
              sameFrame(frame, candidates[index].frame) else { return nil }
        return index
    }

    private static func sameFrame(_ frame: CGRect, _ other: CGRect?) -> Bool {
        guard let other, !frame.isEmpty, !other.isEmpty else { return false }
        let tolerance: CGFloat = 3
        return abs(frame.minX - other.minX) <= tolerance && abs(frame.minY - other.minY) <= tolerance
            && abs(frame.width - other.width) <= tolerance && abs(frame.height - other.height) <= tolerance
    }

    // 让同步的跨进程 AX 调用离开主线程。每次产生窗口操作前检查取消状态。
    private static func perform(_ entry: WindowEntry, closing: Bool, askToQuit: Bool) async -> String? {
        guard !Task.isCancelled else { return nil }
        guard windowInfo(entry) != nil else { return "窗口已关闭或不可用" }
        guard AXIsProcessTrusted() else {
            if closing { return "请先开启“辅助功能”权限，再关闭窗口" }
            return await activateApp(entry, notice: "仅切到应用。请开启“辅助功能”以切换具体窗口")
        }

        let app = AXUIElementCreateApplication(entry.pid)
        AXUIElementSetMessagingTimeout(app, messageTimeout)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else {
            if closing { return unsafeToClose }
            return await activateApp(entry, notice: "无法读取窗口列表，仅切到应用")
        }

        let deadline = DispatchTime.now() + .milliseconds(700)
        var candidates: [(title: String, frame: CGRect?)] = []
        for window in windows {
            guard !Task.isCancelled else { return nil }
            guard DispatchTime.now() < deadline, let attributes = attributes(of: window) else {
                if closing { return unsafeToClose }
                return await activateApp(entry, notice: "窗口信息不完整，仅切到应用")
            }
            candidates.append(attributes)
        }

        // 用户翻看预览时窗口可能已移动、改名或关闭，按原 ID 重新核对。
        guard !Task.isCancelled else { return nil }
        if closing {
            guard let index = closeMatch(title: entry.title, frame: entry.frame, candidates: candidates) else {
                return unsafeToClose
            }
            let target = windows[index]
            if askToQuit, windows.count == 1, let running = NSRunningApplication(processIdentifier: entry.pid),
               await canOfferQuit(running), isLastWindow(target, for: entry) {
                let choice = await confirmClose(running.localizedName ?? entry.appName)
                guard !Task.isCancelled, choice != .cancel else { return nil }
                // 用户考虑期间可能发生窗口增减、应用重启或进程号复用。退出前必须重新核实。
                guard !running.isTerminated, NSRunningApplication(processIdentifier: entry.pid) == running,
                      AXIsProcessTrusted() else { return unsafeToClose }
                if choice == .application {
                    guard await canOfferQuit(running), isLastWindow(target, for: entry), !running.isTerminated else {
                        return "窗口状态已变化，未退出应用"
                    }
                    guard !Task.isCancelled else { return nil }
                    // 只请求正常退出，允许应用显示保存提示或拒绝退出。
                    return running.terminate() ? nil : "应用未接受退出请求，请在原应用中退出"
                }
            }
            return pressClose(on: target, for: entry)
        }
        guard let current = windowInfo(entry) else { return "窗口已关闭或不可用" }
        let title = current[kCGWindowName as String] as? String ?? entry.title
        let frame = bounds(of: current) ?? entry.frame
        guard let index = match(title: title, frame: frame, candidates: candidates) else {
            return await activateApp(entry, notice: "无法确定目标窗口，仅切到应用")
        }

        let target = windows[index]
        var minimized: CFTypeRef?
        AXUIElementCopyAttributeValue(target, kAXMinimizedAttribute as CFString, &minimized)
        guard !Task.isCancelled else { return nil }
        if minimized as? Bool == true {
            guard AXUIElementSetAttributeValue(target, kAXMinimizedAttribute as CFString, kCFBooleanFalse) == .success else {
                return await activateApp(entry, notice: "无法还原最小化窗口，仅切到应用")
            }
        }
        guard !Task.isCancelled else { return nil }
        let main = AXUIElementSetAttributeValue(target, kAXMainAttribute as CFString, kCFBooleanTrue)
        guard main != .invalidUIElement else { return "窗口已关闭或不可用" }
        if let error = await activateApp(entry) { return error }
        guard !Task.isCancelled else { return nil }
        let raised = AXUIElementPerformAction(target, kAXRaiseAction as CFString)
        if raised == .invalidUIElement { return "窗口已关闭或不可用" }
        return raised == .success || main == .success ? nil : "仅切到应用，无法将目标窗口置前"
    }

    @MainActor private static func confirmClose(_ name: String) -> CloseChoice {
        guard !Task.isCancelled else { return .cancel }
        let alert = NSAlert()
        alert.messageText = "是否同时退出“\(name)”？"
        alert.informativeText = "这是“\(name)”的最后一个窗口。退出应用也会停止它的后台任务。"
        alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: "仅关闭窗口")
        alert.addButton(withTitle: "退出应用").hasDestructiveAction = true
        closeAlert = alert
        defer { closeAlert = nil }
        alert.window.level = .floating
        alert.window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        NSApp.activate()
        switch alert.runModal() {
        case .alertSecondButtonReturn: return .window
        case .alertThirdButtonReturn: return .application
        default: return .cancel
        }
    }

    @MainActor private static func canOfferQuit(_ running: NSRunningApplication) -> Bool {
        guard running.activationPolicy == .regular, !running.isTerminated, running.isFinishedLaunching,
              running.processIdentifier > 1, running.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              let identifier = running.bundleIdentifier, let path = running.bundleURL?.path else { return false }
        return identifier != "com.apple.finder" && !path.hasPrefix("/System/Library/")
            && !MemoryMonitor.shared.options.protected.contains(identifier)
    }

    // 不能只查看筛选结果。所有桌面和最小化窗口都要计入，弹窗和附加面板也不能当作唯一主窗口。
    private static func isLastWindow(_ target: AXUIElement, for entry: WindowEntry) -> Bool {
        let app = AXUIElementCreateApplication(entry.pid)
        AXUIElementSetMessagingTimeout(app, messageTimeout)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement], windows.count == 1, CFEqual(windows[0], target),
              AXUIElementCopyAttributeValue(target, kAXSubroleAttribute as CFString, &value) == .success,
              value as? String == kAXStandardWindowSubrole as String,
              AXUIElementCopyAttributeValue(target, kAXModalAttribute as CFString, &value) == .success,
              value as? Bool == false, let siblings = verifiedSiblings(of: target, for: entry) else { return false }
        return onlyStandardLayerWindow(entry, in: siblings)
    }

    static func onlyStandardLayerWindow(_ entry: WindowEntry, in siblings: [[String: Any]]) -> Bool {
        let windows = siblings.filter { ($0[kCGWindowLayer as String] as? Int ?? 0) == 0 }
        guard windows.count == 1, let item = windows.first else { return false }
        return item[kCGWindowLayer as String] as? Int == 0 &&
            item[kCGWindowNumber as String] as? CGWindowID == entry.id &&
            item[kCGWindowOwnerPID as String] as? pid_t == entry.pid
    }

    private static func pressClose(on target: AXUIElement, for entry: WindowEntry) -> String? {
        var button: CFTypeRef?
        guard AXUIElementCopyAttributeValue(target, kAXCloseButtonAttribute as CFString, &button) == .success,
              let button, CFGetTypeID(button) == AXUIElementGetTypeID() else {
            return "此窗口未提供关闭按钮"
        }
        let closeButton = button as! AXUIElement
        AXUIElementSetMessagingTimeout(closeButton, messageTimeout)
        guard verifiedSiblings(of: target, for: entry) != nil else { return unsafeToClose }
        guard !Task.isCancelled else { return nil }
        // 只按一次原生关闭按钮。保存确认、取消等由目标应用处理，超时也不重试。
        let result = AXUIElementPerformAction(closeButton, kAXPressAction as CFString)
        return result == .success ? nil : "未能确认关闭请求，请检查原应用"
    }

    private static func verifiedSiblings(of target: AXUIElement, for entry: WindowEntry) -> [[String: Any]]? {
        // AX 列表可能不含其他桌面的窗口。再用系统窗口列表交叉核对，避免同名同位置误关。
        guard let latest = attributes(of: target), latest.title == entry.title, sameFrame(entry.frame, latest.frame),
              let list = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        let siblings = list.filter { $0[kCGWindowOwnerPID as String] as? pid_t == entry.pid }
        let candidates = siblings.map { (title: $0[kCGWindowName as String] as? String ?? "", frame: bounds(of: $0)) }
        guard let index = closeMatch(title: entry.title, frame: entry.frame, candidates: candidates),
              siblings[index][kCGWindowNumber as String] as? CGWindowID == entry.id else { return nil }
        return siblings
    }

    @MainActor private static func activateApp(_ entry: WindowEntry, notice: String? = nil) -> String? {
        guard !Task.isCancelled else { return nil }
        guard let app = NSRunningApplication(processIdentifier: entry.pid), !app.isTerminated else {
            return "应用已退出"
        }
        if app.isHidden { app.unhide() }
        guard app.isActive || app.activate(options: []) else { return "系统未能激活应用" }
        return notice
    }

    static func windowInfo(_ entry: WindowEntry, lookup: (CGWindowListOption, CGWindowID) -> [[String: Any]]? = {
        CGWindowListCopyWindowInfo($0, $1) as? [[String: Any]]
    }) -> [String: Any]? {
        func matches(_ row: [String: Any]) -> Bool {
            row[kCGWindowNumber as String] as? CGWindowID == entry.id
                && row[kCGWindowOwnerPID as String] as? pid_t == entry.pid
        }
        if entry.onScreen, let row = lookup(.optionIncludingWindow, entry.id)?.first(where: matches) {
            return row
        }
        // 最小化、隐藏或已移到其他桌面的窗口可能被单窗查询漏掉，仍须同时核对窗口号和进程。
        return lookup(.optionAll, kCGNullWindowID)?.first(where: matches)
    }

    private static func bounds(of info: [String: Any]) -> CGRect? {
        guard let bounds = info[kCGWindowBounds as String] as? [String: Any] else { return nil }
        return CGRect(dictionaryRepresentation: bounds as CFDictionary)
    }

    private static func attributes(of window: AXUIElement) -> (title: String, frame: CGRect?)? {
        AXUIElementSetMessagingTimeout(window, messageTimeout)
        let keys = [kAXTitleAttribute, kAXPositionAttribute, kAXSizeAttribute] as CFArray
        var result: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(window, keys, [], &result) == .success,
              let values = result as? [AnyObject], values.count == 3 else { return nil }
        let title = values[0] as? String ?? ""
        var origin = CGPoint.zero
        var size = CGSize.zero
        // 不受支持的单项可能是 CFNull 或 AXError，而不是对应的几何值。
        guard CFGetTypeID(values[1]) == AXValueGetTypeID(), CFGetTypeID(values[2]) == AXValueGetTypeID(),
              AXValueGetValue(values[1] as! AXValue, .cgPoint, &origin),
              AXValueGetValue(values[2] as! AXValue, .cgSize, &size) else { return (title, nil) }
        return (title, CGRect(origin: origin, size: size))
    }
}
