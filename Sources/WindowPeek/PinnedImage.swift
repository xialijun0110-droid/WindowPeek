import AppKit
import Carbon
import ImageIO

// 滚轮以鼠标所在的图像位置为中心缩放，允许在副显示器的负坐标内操作。
enum PinLayout {
    static func frame(size: CGSize, anchor: CGPoint, ratio: CGPoint, zoom: CGFloat, area: CGRect) -> CGRect {
        let width = max(1, size.width * zoom), height = max(1, size.height * zoom)
        func origin(_ value: CGFloat, _ fraction: CGFloat, _ length: CGFloat, _ minEdge: CGFloat, _ maxEdge: CGFloat) -> CGFloat {
            let inset = min(length, 32)
            return min(maxEdge - inset, max(minEdge + inset - length, value - fraction * length))
        }
        return CGRect(x: origin(anchor.x, ratio.x, width, area.minX, area.maxX),
                      y: origin(anchor.y, ratio.y, height, area.minY, area.maxY),
                      width: width, height: height)
    }

    static func initialZoom(size: CGSize, area: CGRect) -> CGFloat {
        min(1, min(area.width * 0.82 / size.width, area.height * 0.82 / size.height))
    }
}

@MainActor
final class PinBoard {
    private var panels: [PinPanel] = []
    var onChange: (() -> Void)?
    var onSave: ((CGImage) -> Void)?
    var onNotice: ((String) -> Void)?
    var count: Int { panels.count }
    var hasVisiblePins: Bool { panels.contains(where: \.isVisible) }

    func pin(_ image: NSImage, text: String? = nil) {
        guard image.size.width > 0, image.size.height > 0,
              let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        else { onNotice?("无法显示这张贴图"); return }
        let panel = PinPanel(image: image, text: text, screen: screen, stagger: panels.count % 6)
        panel.onClose = { [weak self] item in
            self?.panels.removeAll { $0 === item }
            self?.onChange?()
        }
        panel.onSave = onSave
        panel.onNotice = onNotice
        panels.append(panel)
        panel.makeKeyAndOrderFront(nil)
        onChange?()
    }

    // 只在用户点菜单或按贴图快捷键时读取一次，不监听剪贴板，也不读取文件路径的内容。
    func paste(from board: NSPasteboard = .general) {
        let images: [NSPasteboard.PasteboardType] = [.png, .tiff, .init("public.jpeg"), .init("public.heic")]
        if let type = board.availableType(from: images), let data = board.data(forType: type) {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let w = properties[kCGImagePropertyPixelWidth] as? CGFloat,
                  let h = properties[kCGImagePropertyPixelHeight] as? CGFloat,
                  w > 0, h > 0, w * h <= 64_000_000, let image = NSImage(data: data) else {
                onNotice?("剪贴板图片过大或无法读取"); return
            }
            pin(image)
        } else if let text = board.string(forType: .string), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let image = Self.note(text) else { onNotice?("文字太长，请选取一小段再贴图"); return }
            pin(image, text: text)
        } else {
            onNotice?("请先复制图片或文字，再使用贴图")
        }
    }

    static func note(_ text: String) -> NSImage? {
        guard !text.isEmpty, text.utf16.count <= 4096 else { return nil }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byCharWrapping
        style.lineSpacing = 3
        let message = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 16), .foregroundColor: NSColor(white: 0.1, alpha: 1),
            .paragraphStyle: style
        ])
        let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        let rect = message.boundingRect(with: CGSize(width: 460, height: CGFloat.greatestFiniteMagnitude), options: options)
        guard rect.height <= 2400 else { return nil }
        let size = CGSize(width: max(100, ceil(rect.width) + 36), height: ceil(rect.height) + 32)
        return NSImage(size: size, flipped: false) { area in
            NSColor(srgbRed: 1, green: 0.97, blue: 0.83, alpha: 1).setFill()
            area.fill()
            message.draw(with: area.insetBy(dx: 16, dy: 14), options: options)
            return true
        }
    }

    func hide() {
        panels.forEach { $0.orderOut(nil) }
        onChange?()
    }

    func toggleVisible() {
        if hasVisiblePins { hide(); return }
        panels.forEach { $0.orderFrontRegardless() }
        onChange?()
    }

    func closeAll() {
        for panel in panels { panel.close() }
    }
}

private final class PinPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    private let image: NSImage
    private let text: String?
    private var zoom: CGFloat
    var onClose: ((PinPanel) -> Void)?
    var onSave: ((CGImage) -> Void)?
    var onNotice: ((String) -> Void)?

    init(image: NSImage, text: String?, screen: NSScreen, stagger: Int) {
        self.image = image
        self.text = text
        let area = screen.visibleFrame
        let offset = CGFloat(stagger) * 20
        zoom = PinLayout.initialZoom(size: image.size, area: area)
        let rect = PinLayout.frame(size: image.size, anchor: CGPoint(x: area.midX + offset, y: area.midY - offset),
                                   ratio: CGPoint(x: 0.5, y: 0.5), zoom: zoom, area: area)
        super.init(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isFloatingPanel = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        animationBehavior = .none
        let view = NSImageView(frame: NSRect(origin: .zero, size: rect.size))
        view.image = image
        view.imageScaling = .scaleAxesIndependently
        view.wantsLayer = true
        view.layer?.borderColor = NSColor(white: 0.5, alpha: 0.4).cgColor
        view.layer?.borderWidth = 0.5
        view.setAccessibilityLabel(text == nil ? "林夕贴图" : "林夕文字贴图")
        contentView = view
        title = "林夕贴图"
        setFrame(rect, display: false)
    }

    override func close() {
        super.close()
        onClose?(self)
        onClose = nil
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            if event.clickCount >= 2 { close(); return }
            makeKeyAndOrderFront(nil)
            performDrag(with: event)
        case .rightMouseDown:
            guard let view = contentView else { return }
            let menu = NSMenu()
            func add(_ title: String, _ action: Selector, _ key: String = "") {
                menu.addItem(withTitle: title, action: action, keyEquivalent: key).target = self
            }
            add("复制图片", #selector(copyImage), "c")
            if text != nil { add("复制原文", #selector(copyText)) }
            add("另存为 PNG…", #selector(save), "s")
            menu.addItem(.separator())
            add("恢复原大小与不透明度", #selector(resetView), "0")
            let status = NSMenuItem(title: "缩放 \(Int((zoom * 100).rounded()))%   ·   不透明度 \(Int((alphaValue * 100).rounded()))%",
                                    action: nil, keyEquivalent: "")
            menu.addItem(status)
            menu.addItem(.separator())
            add("关闭贴图", #selector(closePin), "w")
            NSMenu.popUpContextMenu(menu, with: event, for: view)
        case .scrollWheel:
            let delta = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.005 : 0.09)
            if event.modifierFlags.contains(.option) {
                alphaValue = min(1, max(0.15, alphaValue + delta))
            } else {
                scale(to: zoom * exp(delta), at: event.locationInWindow)
            }
        case .magnify:
            scale(to: zoom * (1 + event.magnification), at: event.locationInWindow)
        case .keyDown:
            if event.keyCode == kVK_Escape { close(); return }
            if event.modifierFlags.contains(.command) {
                switch Int(event.keyCode) {
                case kVK_ANSI_C: copyImage(); return
                case kVK_ANSI_S: save(); return
                case kVK_ANSI_W: close(); return
                case kVK_ANSI_0: resetView(); return
                default: break
                }
            }
            super.sendEvent(event)
        default: super.sendEvent(event)
        }
    }

    private func scale(to factor: CGFloat, at point: NSPoint) {
        guard let area = screen?.visibleFrame else { return }
        let anchor = convertPoint(toScreen: point)
        let ratio = CGPoint(x: point.x / frame.width, y: point.y / frame.height)
        let limit = max(1, min(8, 16_384 / max(image.size.width, image.size.height)))
        zoom = max(min(1, 24 / min(image.size.width, image.size.height)), min(limit, factor))
        setFrame(PinLayout.frame(size: image.size, anchor: anchor, ratio: ratio, zoom: zoom, area: area), display: true)
    }

    @objc private func resetView() {
        alphaValue = 1
        scale(to: 1, at: NSPoint(x: frame.width / 2, y: frame.height / 2))
    }

    @objc private func copyImage() {
        let board = NSPasteboard.general
        board.clearContents()
        if !board.writeObjects([image]) { onNotice?("无法复制贴图") }
    }

    @objc private func copyText() {
        guard let text else { return }
        let board = NSPasteboard.general
        board.clearContents()
        if !board.setString(text, forType: .string) { onNotice?("无法复制文字") }
    }

    @objc private func save() {
        guard let bitmap = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            onNotice?("无法读取贴图"); return
        }
        onSave?(bitmap)
    }
    @objc private func closePin() { close() }
}
