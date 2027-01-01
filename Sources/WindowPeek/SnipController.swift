import AppKit
import Combine
import ScreenCaptureKit
import UniformTypeIdentifiers

@MainActor
final class SnipController {
    private let onPin: (NSImage, CGRect) -> Void
    private let onNotice: (String) -> Void
    private var capture: Task<Void, Never>?
    private var panels = [SnipPanel]()
    private var observers = Set<AnyCancellable>()
    private var savePanel: NSSavePanel?
    private var longCapture: SnipLongCapture?
    private weak var focused: SnipCanvas?

    var isActive: Bool { capture != nil || !panels.isEmpty || savePanel != nil || longCapture != nil }

    init(onPin: @escaping (NSImage, CGRect) -> Void, onNotice: @escaping (String) -> Void) {
        self.onPin = onPin
        self.onNotice = onNotice
    }

    func start() {
        guard !isActive else { return }
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            onNotice("请在系统设置中允许\(AppBrand.name)录屏，再重新打开应用")
            return
        }
        let workspace = NSWorkspace.shared.notificationCenter
        func stop(_ center: NotificationCenter, _ name: Notification.Name) {
            center.publisher(for: name).receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.cancel() }.store(in: &observers)
        }
        stop(NotificationCenter.default, NSApplication.didChangeScreenParametersNotification)
        stop(workspace, NSWorkspace.screensDidSleepNotification)
        stop(workspace, NSWorkspace.sessionDidResignActiveNotification)
        stop(workspace, NSWorkspace.activeSpaceDidChangeNotification)
        stop(DistributedNotificationCenter.default(), .init("com.apple.screenIsLocked"))

        capture = Task(priority: .userInitiated) { [weak self] in
            do {
                // 先收回菜单，再并行冻结所有显示器。全部完成之前不让任何选区或工具栏上屏。
                try await Task.sleep(nanoseconds: 70_000_000)
                let screens = NSScreen.screens.compactMap { screen -> (NSScreen, CGDirectDisplayID)? in
                    guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return nil }
                    return (screen, id)
                }
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                try Task.checkCancellation()
                let windows = SnipController.windowFrames()
                let images = try await withThrowingTaskGroup(of: (CGDirectDisplayID, CGImage).self) { group in
                    for (screen, id) in screens {
                        guard let display = content.displays.first(where: { $0.displayID == id }) else { continue }
                        let size = screen.convertRectToBacking(screen.frame).size
                        group.addTask {
                            let config = SCStreamConfiguration()
                            config.width = Int(size.width.rounded())
                            config.height = Int(size.height.rounded())
                            config.showsCursor = false
                            config.capturesAudio = false
                            let filter = SCContentFilter(display: display, excludingWindows: [])
                            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                            return (id, image)
                        }
                    }
                    var result = [CGDirectDisplayID: CGImage]()
                    for try await (id, image) in group { result[id] = image }
                    return result
                }
                try Task.checkCancellation()
                guard let self else { return }
                guard !screens.isEmpty, screens.count == images.count, CGPreflightScreenCaptureAccess() else {
                    self.cancel()
                    self.onNotice("显示器或录屏权限发生变化，请重试")
                    return
                }
                self.capture = nil
                for (screen, id) in screens {
                    guard let image = images[id] else { continue }
                    let bitmap = SnipBitmap(image, size: screen.frame.size)
                    let display = CGDisplayBounds(id)
                    let windows = windows.compactMap { bitmap.geometry.localWindow($0, display: display) }
                    let panel = SnipPanel(screen: screen, bitmap: bitmap, windows: windows, owner: self)
                    self.panels.append(panel)
                    panel.orderFrontRegardless()
                }
                let mouse = NSEvent.mouseLocation
                let current = self.panels.first { $0.frame.contains(mouse) } ?? self.panels.first
                current?.canvas.hover(at: current?.mouseLocationOutsideOfEventStream ?? .zero)
            } catch {
                guard !Task.isCancelled else { return }
                self?.cancel()
                self?.onNotice("截图失败，请检查录屏权限并重试（\((error as NSError).code)）")
            }
        }
    }

    // 仅需窗口边界，按系统前后顺序命中，不读取窗口标题、不恢复遮挡或隐藏窗口。
    private static func windowFrames() -> [CGRect] {
        let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        return (rows as? [[String: Any]] ?? []).compactMap { row in
            guard row[kCGWindowLayer as String] as? Int == 0,
                  (row[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let info = row[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: info as CFDictionary),
                  frame.width >= 12, frame.height >= 12 else { return nil }
            return frame
        }
    }

    func focus(_ canvas: SnipCanvas) -> Bool {
        guard !panels.isEmpty else { return false }
        if focused !== canvas {
            guard focused?.selection == nil else { return false }
            focused?.clearHover()
            focused = canvas
            canvas.window?.makeKey()
            canvas.window?.makeFirstResponder(canvas)
        }
        return true
    }

    private func hideOverlays() {
        focused?.stopRecognition()
        focused = nil
        for panel in panels { panel.orderOut(nil) }
        panels.removeAll()
    }

    func cancel() {
        capture?.cancel()
        capture = nil
        longCapture?.close()
        longCapture = nil
        hideOverlays()
        observers.removeAll()
        let save = savePanel
        savePanel = nil
        save?.cancel(nil)
    }

    enum Output { case copy, pin, save, transfer }

    func startLong(selection: CGRect, from canvas: SnipCanvas) {
        guard focused === canvas, let window = canvas.window, let screen = window.screen,
              longCapture == nil else { return }
        let rect = window.convertToScreen(selection)
        let session = SnipLongCapture(screen: screen, rect: rect, openFrames: {
            try await SnipScreenFrames.open(screen: screen, rect: rect)
        }, onSave: { [weak self] image, done in
            self?.save(image, longResult: done)
        }, onEnd: { [weak self] message in
            self?.cancel()
            if let message { self?.onNotice(message) }
        })
        longCapture = session
        // 仍由原截图会话负责锁屏、切换空间及显示器变更时的取消。
        hideOverlays()
        session.start()
    }

    func pinSelection() {
        focused?.pinSelection()
    }

    func finish(_ bitmap: CGImage, rect: CGRect, action: Output) {
        guard !panels.isEmpty else { return }
        if action == .save {
            hideOverlays()
            save(bitmap)
            return
        }
        cancel()
        let image = NSImage(cgImage: bitmap, size: rect.size)
        if action == .transfer {
            TransferStation.shared.add(image: bitmap)
        } else if action == .pin {
            onPin(image, rect)
        } else {
            let board = NSPasteboard.general
            board.clearContents()
            if !board.writeObjects([image]) { onNotice("截图未能复制到剪贴板") }
        }
    }

    func choosePinImage(completion: @escaping (URL) -> Void) {
        guard !isActive else { return }
        let dialog = NSOpenPanel()
        savePanel = dialog
        dialog.allowedContentTypes = [.png, .jpeg, .tiff, .heic, .webP]
        dialog.prompt = "替换贴图"
        dialog.level = .modalPanel
        NSApp.activate()
        dialog.begin { [weak self, weak dialog] result in
            guard let self, let dialog, self.savePanel === dialog else { return }
            self.savePanel = nil
            if result == .OK, let url = dialog.url { completion(url) }
        }
    }

    func savePinnedImage(_ bitmap: CGImage, completion: @escaping (URL) -> Void) {
        guard !isActive else { return }
        save(bitmap, completion: completion)
    }

    nonisolated static func pngData(_ bitmap: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, bitmap, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    private func save(_ bitmap: CGImage, completion: ((URL) -> Void)? = nil, longResult: ((Bool) -> Void)? = nil) {
        let dialog = NSSavePanel()
        savePanel = dialog
        dialog.level = .modalPanel
        dialog.allowedContentTypes = [.png]
        dialog.canCreateDirectories = true
        let format = DateFormatter()
        format.dateFormat = "yyyy-MM-dd HH.mm.ss"
        dialog.nameFieldStringValue = "\(AppBrand.name)截图 " + format.string(from: Date()) + ".png"
        NSApp.activate(ignoringOtherApps: true)
        dialog.begin { [weak self, weak dialog] result in
            guard let self, let dialog, self.savePanel === dialog else { return }
            self.savePanel = nil
            if longResult == nil { self.observers.removeAll() }
            guard result == .OK, let url = dialog.url else { longResult?(false); return }
            Task {
                let success = await Task.detached(priority: .userInitiated) {
                    guard let data = SnipController.pngData(bitmap) else { return false }
                    do { try data.write(to: url, options: .atomic); return true }
                    catch { return false }
                }.value
                if success { completion?(url) }
                else { self.onNotice("无法保存截图，请检查保存位置与写入权限") }
                longResult?(success)
            }
        }
    }
}

private final class SnipPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    let canvas: SnipCanvas

    init(screen: NSScreen, bitmap: SnipBitmap, windows: [CGRect], owner: SnipController) {
        canvas = SnipCanvas(bitmap: bitmap, windows: windows, owner: owner)
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        animationBehavior = .none
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isMovable = false
        isOpaque = true
        hasShadow = false
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        acceptsMouseMovedEvents = true
        let root = NSImageView(frame: canvas.bounds)
        root.wantsLayer = true
        root.imageScaling = .scaleAxesIndependently
        root.image = NSImage(cgImage: bitmap.image, size: canvas.bounds.size)
        root.addSubview(canvas)
        contentView = root
        setFrame(screen.frame, display: false)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .rightMouseDown, !canvas.isRecognizing { canvas.cancel(); return }
        if event.type == .keyDown, canvas.handleKey(event) { return }
        super.sendEvent(event)
    }
}
