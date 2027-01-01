import AppKit
import SwiftUI
import QuickLookThumbnailing
import Quartz

struct TransferFiles {
    static func adding(_ urls: [URL], to list: [URL]) -> [URL] {
        var seen = Set(list)
        return list + urls.filter(\.isFileURL).map(\.standardizedFileURL).filter { seen.insert($0).inserted }
    }

    static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "WindowPeek").appendingPathComponent("Transfers")
    }

    static func write(_ image: CGImage) throws -> URL {
        guard let data = SnipController.pngData(image) else { throw CocoaError(.fileWriteUnknown) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = folder.appendingPathComponent(UUID().uuidString + ".png")
        try data.write(to: url, options: .atomic)
        return url
    }

    // 清理不使用用户拖入的路径，只遍历本应用生成的临时图片。
    static func clean(before: Date, folder: URL = Self.folder) throws -> (Int64, Set<URL>) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: folder.path) else { return (0, []) }
        guard try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
            throw CocoaError(.fileWriteNoPermission)
        }
        let keys: Set<URLResourceKey> = [.isRegularFileKey,.isSymbolicLinkKey,.creationDateKey,.fileSizeKey]
        var bytes: Int64 = 0, deleted = Set<URL>()
        for url in try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys)) {
            guard url.pathExtension == "png", UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil else { continue }
            let info = try url.resourceValues(forKeys: keys)
            guard info.isRegularFile == true, info.isSymbolicLink == false else { continue }
            if (info.creationDate ?? .distantFuture) < before {
                try fm.removeItem(at: url)
                deleted.insert(url.standardizedFileURL)
            } else { bytes += Int64(info.fileSize ?? 0) }
        }
        return (bytes, deleted)
    }
}

@MainActor final class TransferStation: NSObject, ObservableObject, @preconcurrency QLPreviewPanelDataSource {
    static let shared = TransferStation()
    @Published var files = [URL]() { didSet { persist() } }
    @Published var selection = Set<URL>()
    @Published var pinned = false
    @Published var grid = true
    @Published var span = 0
    @Published var status = ""
    @Published var bytes: Int64 = 0
    @Published var enabled = true { didSet { save(); if !enabled { hide() }; changed?() } }
    @Published var edge = true { didSet { save() } }
    @Published var position = "右侧" { didSet { save() } }
    @Published var shake = false { didSet { save() } }
    @Published var collapse = true { didSet { save() } }
    @Published var resume = false { didSet { save(); persist() } }
    @Published var hours = 24 { didSet { save(); cleanup() } }
    var settings: (() -> Void)?
    var changed: (() -> Void)?
    var suspended = false { didSet { if suspended { hide() } } }
    @Published var draggingOut = false
    private var automaticHide = false
    private var fading = false
    private var transition = 0
    private var hintTask: Task<Void,Never>?
    func hint() {
        guard !files.isEmpty else { return }
        hintTask?.cancel()
        let message = "按住「拖出」并移动到目标应用，或使用复制"
        status = message
        hintTask = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(3)) } catch { return }
            if self?.status == message { self?.status = "" }
        }
    }
    private var timer: Timer?
    private var lastX: CGFloat?, direction = 0, reversals = 0
    private var lastMotion = Date.distantPast, outside = Date(), lastSweep = Date.distantPast
    private var picker = false
    private var preview = [URL]()
    private var panel: TransferPanel?
    private var activeDrag = -1
    private var cleaning = false
    var chosen: [URL] { selection.isEmpty ? files : files.filter { selection.contains($0) } }

    func start() {
        let defaults = UserDefaults.standard
        let paths = defaults.stringArray(forKey: "transferPaths") ?? []
        if let prefs = defaults.dictionary(forKey: "transferPreferences") {
            enabled = prefs["enabled"] as? Bool ?? true
            edge = prefs["edge"] as? Bool ?? true
            shake = prefs["shake"] as? Bool ?? false
            collapse = prefs["collapse"] as? Bool ?? true
            position = prefs["position"] as? String ?? "右侧"
            resume = prefs["resume"] as? Bool ?? false
            hours = prefs["hours"] as? Int ?? 24
        }
        if resume { files = paths.map { URL(fileURLWithPath: $0) } }
        cleanup()
        timer = Timer(timeInterval: 0.10, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollDrag() }
        }
        if let timer { timer.tolerance = 0.03; RunLoop.main.add(timer, forMode: .common) }
    }

    private func save() {
        UserDefaults.standard.set(["enabled":enabled,"edge":edge,"position":position,"shake":shake,
                                   "collapse":collapse,"resume":resume,"hours":hours] as [String:Any], forKey: "transferPreferences")
    }

    private func persist() {
        UserDefaults.standard.set(resume ? files.map(\.path) : nil, forKey: "transferPaths")
    }

    func cleanup(all: Bool = false) {
        guard !cleaning else { return }
        cleaning = true
        lastSweep = Date()
        let cutoff = all ? Date() : Date().addingTimeInterval(-Double(hours) * 3600)
        Task {
            defer { cleaning = false }
            do {
                let (size, removed) = try await Task.detached(priority: .utility) { try TransferFiles.clean(before: cutoff) }.value
                bytes = size
                remove(removed)
            } catch { status = error.localizedDescription }
        }
    }

    private func pollDrag() {
        guard enabled, !suspended, !draggingOut, !picker else { return }
        if Date().timeIntervalSince(lastSweep) > 3600 { cleanup() }
        let down = NSEvent.pressedMouseButtons & 1 != 0
        if !down && span != 0 { span = 0 }
        if let panel, panel.isVisible {
            if fading {
                if automaticHide && (down || panel.frame.contains(NSEvent.mouseLocation)) { show() }
                return
            }
            if down || panel.frame.contains(NSEvent.mouseLocation) || pinned || !collapse || QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible {
                outside = Date()
            } else if Date().timeIntervalSince(outside) > 4 { hide(automatic:true) }
            return
        }
        guard down, edge || shake else { lastX = nil; reversals = 0; return }
        let p = NSEvent.mouseLocation
        guard let frame = NSScreen.screens.first(where: { $0.frame.contains(p) })?.frame else { return }
        let distance = position == "右侧" ? frame.maxX - p.x : position == "左侧" ? p.x - frame.minX : p.y - frame.minY
        if shake {
            if Date().timeIntervalSince(lastMotion) > 0.45 { reversals = 0 }
            let delta = p.x - (lastX ?? p.x)
            if lastX == nil || abs(delta) > 22 {
                if direction != 0 && direction != (delta > 0 ? 1 : -1) { reversals += 1 }
                direction = delta > 0 ? 1 : -1
                lastX = p.x; lastMotion = Date()
            }
        }
        guard edge && distance < 14 || shake && reversals >= 3 else { return }
        let board = NSPasteboard(name: .drag)
        guard activeDrag != board.changeCount, board.types?.contains(.fileURL) == true else { return }
        activeDrag = board.changeCount
        show()
    }

    func show() {
        guard !suspended else { return }
        guard enabled else { settings?(); return }
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else { return }
        let bounds = screen.visibleFrame
        let size = CGSize(width: min(476,bounds.width), height: min(466,bounds.height))
        let window = panel ?? TransferPanel(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless,.nonactivatingPanel], backing: .buffered, defer: false)
        if panel == nil {
            panel = window
            window.backgroundColor = .clear; window.isOpaque = false; window.hasShadow = true
            window.isMovableByWindowBackground = true
            window.level = .floating; window.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary]
            let host = DropHost(rootView: TransferView(model: self))
            host.sizingOptions = []
            window.contentView = host
            window.contentView?.registerForDraggedTypes([.fileURL])
        }
        let x = position == "左侧" ? bounds.minX : position == "右侧" ? bounds.maxX - size.width : bounds.midX - size.width/2
        let y = position == "底部" ? bounds.minY : min(bounds.maxY-size.height,max(bounds.minY,mouse.y-size.height/2))
        if !window.isVisible { window.setFrame(CGRect(origin: CGPoint(x:x,y:y), size:size), display: true) }
        outside = Date()
        let animate = !window.isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        transition += 1
        fading = false
        window.alphaValue = animate ? 0.2 : 1
        window.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = animate ? 0.13 : 0
            window.animator().alphaValue = 1
        }
        if NSEvent.pressedMouseButtons == 0 { window.makeKey() }
    }

    func hide(automatic:Bool = false) {
        span = 0
        guard let panel, panel.isVisible else { return }
        if suspended || !enabled || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            transition += 1; fading = false; panel.orderOut(nil); return
        }
        guard !fading else { return }
        automaticHide = automatic
        fading = true
        transition += 1
        let token = transition
        // 收起时重新唤起不能被上一轮动画的结束回调关掉。
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self,weak panel] in
            Task { @MainActor in
                guard let self, self.transition == token else { return }
                self.fading = false; panel?.orderOut(nil)
            }
        }
    }
    func add(_ urls: [URL]) {
        files = TransferFiles.adding(urls, to: files)
        selection = []; status = ""; show()
    }
    func add(image: CGImage) {
        guard enabled else { settings?(); return }
        Task {
            do {
                let url = try await Task.detached { try TransferFiles.write(image) }.value
                add([url]); cleanup()
            } catch { status = error.localizedDescription; show() }
        }
    }
    func pick() {
        let open = NSOpenPanel()
        picker = true; open.canChooseDirectories = true; open.allowsMultipleSelection = true
        open.begin { [weak self] result in
            self?.picker = false
            if result == .OK { self?.add(open.urls) }
        }
    }
    func remove(_ urls: Set<URL>) {
        guard !urls.isEmpty else { return }
        files.removeAll { urls.contains($0) }; selection.subtract(urls)
    }
    func copyFiles() {
        guard !chosen.isEmpty else { return }
        let board = NSPasteboard.general
        board.clearContents()
        status = board.writeObjects(chosen as [NSURL]) ? "已复制 \(chosen.count) 项" : "无法复制文件"
    }
    func inspect(_ urls: [URL]) {
        guard !urls.isEmpty, let viewer = QLPreviewPanel.shared() else { return }
        preview = urls; viewer.dataSource = self; viewer.reloadData(); viewer.makeKeyAndOrderFront(nil)
    }
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { preview.count }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        preview.indices.contains(index) ? preview[index] as NSURL : nil
    }
}

private final class TransferPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func sendEvent(_ event: NSEvent) {
        let model = TransferStation.shared
        if event.type == .keyDown {
            switch event.keyCode {
            case 53: model.hide(); return
            case 49: model.inspect(model.chosen); return
            case 51: model.remove(model.selection); return
            case 0 where event.modifierFlags.contains(.command): model.selection = Set(model.files); return
            case 8 where event.modifierFlags.contains(.command): model.copyFiles(); return
            default: break
            }
        }
        super.sendEvent(event)
    }
}

private final class DropHost: NSHostingView<TransferView> {
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let model = TransferStation.shared
        guard !model.draggingOut, sender.draggingPasteboard.types?.contains(.fileURL) == true else { return [] }
        model.span = max(1,sender.draggingPasteboard.pasteboardItems?.count ?? 1)
        return .copy
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { TransferStation.shared.span > 0 ? .copy : [] }
    override func draggingExited(_ sender: NSDraggingInfo?) { TransferStation.shared.span = 0 }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        TransferStation.shared.span = 0
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],options: [.urlReadingFileURLsOnly:true]) as? [URL], !urls.isEmpty else { return false }
        TransferStation.shared.add(urls)
        return true
    }
}
