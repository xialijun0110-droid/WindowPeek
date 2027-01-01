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

    static func placement(size: CGSize, selection: CGRect?, area: CGRect, stagger: Int) -> CGRect {
        let zoom = initialZoom(size: size, area: area)
        let offset = CGFloat(stagger) * 20
        let center = CGPoint(x: selection?.midX ?? (area.midX + offset), y: selection?.midY ?? (area.midY - offset))
        var rect = frame(size: size, anchor: center, ratio: CGPoint(x: 0.5, y: 0.5), zoom: zoom, area: area)
        // 原选区可能部分位于菜单栏或 Dock 下，首次贴出要让整张图都能拖动。
        rect.origin.x = min(max(area.minX, rect.minX), area.maxX - rect.width)
        rect.origin.y = min(max(area.minY, rect.minY), area.maxY - rect.height)
        return rect
    }

    static func initialZoom(size: CGSize, area: CGRect) -> CGFloat {
        min(1, min(area.width * 0.82 / size.width, area.height * 0.82 / size.height))
    }
}

@MainActor
final class PinBoard {
    private var panels: [PinPanel] = []
    var onChange: (() -> Void)?
    var onSave: ((CGImage, @escaping (URL) -> Void) -> Void)?
    var onChooseFile: ((@escaping (URL) -> Void) -> Void)?
    var onNotice: ((String) -> Void)?
    var count: Int { panels.count }
    var hasVisiblePins: Bool { panels.contains(where: \.isVisible) }

    func pin(_ image: NSImage, text: String? = nil, at rect: CGRect? = nil) {
        let point = rect.map { CGPoint(x: $0.midX, y: $0.midY) } ?? NSEvent.mouseLocation
        guard image.size.width > 0, image.size.height > 0,
              let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main
        else { onNotice?("无法显示这张贴图"); return }
        let panel = PinPanel(image: image, text: text, area: screen.visibleFrame, selection: rect, stagger: panels.count % 6)
        panel.onClose = { [weak self] item in
            self?.panels.removeAll { $0 === item }
            self?.onChange?()
        }
        panel.onSave = onSave
        panel.onNotice = onNotice
        panel.onChooseFile = onChooseFile
        panel.onPaste = { [weak self] in self?.paste() }
        panels.append(panel)
        panel.present()
        onChange?()
    }

    static func readImage(_ data: Data) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = properties[kCGImagePropertyPixelWidth] as? Int,
              let h = properties[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0, w <= PinTransform.maxPixels / h,
              let image = NSImage(data: data), image.size.width > 0, image.size.height > 0 else { return nil }
        return image
    }

    // 只在用户主动贴图时读取，不监听剪贴板，也不打开剪贴板中的文件路径。
    func paste(from board: NSPasteboard = .general) {
        let images: [NSPasteboard.PasteboardType] = [.png, .tiff, .init("public.jpeg"), .init("public.heic")]
        if board.availableType(from: images) != nil {
            for type in images {
                if let data = board.data(forType: type), let image = Self.readImage(data) {
                    pin(image)
                    return
                }
            }
            onNotice?("剪贴板图片过大或无法读取")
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
        panels.forEach { $0.present(focus: false) }
        onChange?()
    }

    func closeAll() {
        for panel in panels { panel.close() }
    }
}

final class PinPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    private var original: NSImage
    private var image: NSImage
    private var text: String?
    private var fileURL: URL?
    private var zoom: CGFloat
    private let surface: PinSurface
    private var glow: PinGlow?
    private var shadowsEnabled = true
    var onClose: ((PinPanel) -> Void)?
    var onSave: ((CGImage, @escaping (URL) -> Void) -> Void)?
    var onChooseFile: ((@escaping (URL) -> Void) -> Void)?
    var onNotice: ((String) -> Void)?
    var onPaste: (() -> Void)?

    init(image: NSImage, text: String?, area: CGRect, selection: CGRect?, stagger: Int) {
        original = image
        self.image = image
        self.text = text
        zoom = PinLayout.initialZoom(size: image.size, area: area)
        let rect = PinLayout.placement(size: image.size, selection: selection, area: area, stagger: stagger)
        surface = PinSurface(image: image, size: rect.size)
        super.init(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isFloatingPanel = true
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        animationBehavior = .none
        surface.onHover = { [weak self] inside in self?.updateShadow(hovered: inside) }
        surface.onAction = { [weak self] action, button in
            guard let self else { return }
            switch action {
            case .copy: self.copyImage()
            case .save: self.save()
            case .lock: self.toggleLock()
            case .more: self.pinMenu().popUp(positioning: nil, at: .zero, in: button)
            case .close: self.close()
            }
        }
        surface.setImageLabel(text == nil ? "\(AppBrand.name)贴图" : "\(AppBrand.name)文字贴图")
        contentView = surface
        title = "\(AppBrand.name)贴图"
        setFrame(rect, display: false)
    }

    func present(focus: Bool = true) {
        // 菜单栏应用经常处于后台，选区面板退场时也要保证贴图排在普通窗口前面。
        orderFrontRegardless()
        if focus { makeKey() }
    }

    private func updateShadow(hovered: Bool) {
        let highlight = hovered && shadowsEnabled && isVisible
        hasShadow = shadowsEnabled && !highlight
        if highlight && glow == nil {
            let child = PinGlow(for: self)
            glow = child
            addChildWindow(child, ordered: .below)
        } else if !highlight, let child = glow {
            removeChildWindow(child)
            child.orderOut(nil)
            glow = nil
        }
    }

    override func orderOut(_ sender: Any?) {
        updateShadow(hovered: false)
        super.orderOut(sender)
    }

    override func close() {
        updateShadow(hovered: false)
        super.close()
        onClose?(self)
        onClose = nil
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            if surface.isOverToolbar(event.locationInWindow) { super.sendEvent(event); return }
            if event.clickCount >= 2 { close(); return }
            makeKeyAndOrderFront(nil)
            if !surface.locked { performDrag(with: event) }
        case .rightMouseDown:
            NSMenu.popUpContextMenu(pinMenu(), with: event, for: surface)
        case .scrollWheel:
            let delta = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.005 : 0.09)
            guard delta != 0 else { return }
            if event.modifierFlags.contains(.option) {
                setOpacity(surface.imageOpacity + delta)
            } else if !surface.locked {
                scale(to: zoom * exp(delta), at: event.locationInWindow)
            }
        case .magnify:
            if !surface.locked { scale(to: zoom * (1 + event.magnification), at: event.locationInWindow) }
        case .keyDown:
            if event.keyCode == kVK_Escape { close(); return }
            if event.modifierFlags.contains(.command) {
                switch Int(event.keyCode) {
                case kVK_ANSI_C: copyImage(); return
                case kVK_ANSI_S: save(); return
                case kVK_ANSI_W: close(); return
                case kVK_ANSI_0: resetView(); return
                case kVK_ANSI_V: pasteNew(); return
                default: break
                }
            }
            super.sendEvent(event)
        default: super.sendEvent(event)
        }
    }

    func pinMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, _ action: Selector, _ key: String = "", to parent: NSMenu? = nil,
                 icon: String? = nil, checked: Bool = false, tag: Int = 0) {
            let item = (parent ?? menu).addItem(withTitle: title, action: action, keyEquivalent: key)
            item.target = self
            if let icon { item.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil) }
            item.state = checked ? .on : .off
            item.tag = tag
        }
        func submenu(_ title: String, enabled: Bool = true) -> NSMenu {
            let sub = NSMenu(title: title)
            sub.autoenablesItems = false
            let item = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
            item.submenu = sub
            item.isEnabled = enabled
            return sub
        }
        if let rep = image.representations.first, rep.pixelsWide > 0, rep.pixelsHigh > 0 {
            menu.addItem(.sectionHeader(title: "\(rep.pixelsWide) × \(rep.pixelsHigh) px"))
        }
        add("复制图片", #selector(copyImage), "c", icon: "doc.on.doc")
        if text != nil { add("复制原文", #selector(copyText)) }
        if TransferStation.shared.enabled { add("加入文件中转站", #selector(transferImage), "", icon: "tray.full") }
        add("另存为 PNG…", #selector(save), "s", icon: "square.and.arrow.down")
        menu.addItem(.separator())
        add("显示悬浮工具条", #selector(toggleTools), checked: surface.showsToolbar)
        add("窗口阴影", #selector(toggleShadow), checked: shadowsEnabled)
        add("锁定位置与缩放", #selector(toggleLock), checked: surface.locked)
        menu.addItem(.separator())
        let percent = Int((zoom * 100).rounded())
        let scale = submenu("缩放 · \(percent)%", enabled: !surface.locked)
        for n in [25, 50, 75, 100, 150, 200, 300] {
            add("\(n)%", #selector(changeZoom(_:)), to: scale, checked: percent == n, tag: n)
        }
        add("适应屏幕", #selector(fit), to: scale)
        let opacity = Int((surface.imageOpacity * 100).rounded())
        let alpha = submenu("不透明度 · \(opacity)%")
        for n in [25, 50, 75, 100] {
            add("\(n)%", #selector(changeOpacity(_:)), to: alpha, checked: opacity == n, tag: n)
        }
        let effects = submenu("图像处理")
        for (index, effect) in PinTransform.allCases.enumerated() {
            add(effect.title, #selector(transformImage(_:)), to: effects, tag: index)
        }
        if image !== original {
            effects.addItem(.separator())
            add("恢复原图", #selector(restoreImage), to: effects)
        }
        add(surface.locked ? "恢复不透明度" : "恢复原大小与不透明度", #selector(resetView), "0")
        menu.addItem(.separator())
        add("从剪贴板新建贴图", #selector(pasteNew), "v")
        add("替换为图片…", #selector(replaceFile))
        if fileURL != nil { add("在访达中显示", #selector(revealFile)) }
        menu.addItem(.separator())
        add("关闭贴图", #selector(closePin), "w", icon: "xmark")
        return menu
    }

    private var center: CGPoint { CGPoint(x: frame.width / 2, y: frame.height / 2) }

    private func scale(to factor: CGFloat, at point: NSPoint, feedback: Bool = true) {
        guard let area = screen?.visibleFrame else { return }
        let anchor = convertPoint(toScreen: point)
        let ratio = CGPoint(x: point.x / frame.width, y: point.y / frame.height)
        let limit = max(1, min(8, 16_384 / max(image.size.width, image.size.height)))
        let minimum = min(PinLayout.initialZoom(size: image.size, area: area), 24 / min(image.size.width, image.size.height))
        zoom = max(minimum, min(limit, factor))
        setFrame(PinLayout.frame(size: image.size, anchor: anchor, ratio: ratio, zoom: zoom, area: area), display: true)
        glow?.follow(self)
        if feedback { surface.flash("\(Int((zoom * 100).rounded()))%") }
    }

    private func setOpacity(_ value: CGFloat) {
        surface.imageOpacity = value
        surface.flash("不透明度 \(Int((surface.imageOpacity * 100).rounded()))%")
    }

    @objc private func toggleLock() { surface.locked.toggle() }
    @objc private func toggleShadow() {
        shadowsEnabled.toggle()
        updateShadow(hovered: surface.bounds.contains(mouseLocationOutsideOfEventStream))
    }
    @objc private func toggleTools() { surface.showsToolbar.toggle() }
    @objc private func pasteNew() { onPaste?() }
    @objc private func changeOpacity(_ sender: NSMenuItem) { setOpacity(CGFloat(sender.tag) / 100) }
    @objc private func changeZoom(_ sender: NSMenuItem) { scale(to: CGFloat(sender.tag) / 100, at: center) }

    @objc private func fit() {
        guard let area = screen?.visibleFrame else { return }
        zoom = PinLayout.initialZoom(size: image.size, area: area)
        setFrame(PinLayout.placement(size: image.size, selection: nil, area: area, stagger: 0), display: true)
        glow?.follow(self)
    }

    @objc private func resetView() {
        surface.imageOpacity = 1
        if !surface.locked { scale(to: 1, at: center) }
    }

    private func display(_ result: NSImage, fitToScreen: Bool = false) {
        image = result
        surface.image = result
        if fitToScreen { fit() }
        else { scale(to: zoom, at: center, feedback: false) }
    }

    @objc private func transformImage(_ sender: NSMenuItem) {
        guard let result = PinTransform.allCases[sender.tag].apply(to: image) else {
            onNotice?("贴图太大或无法处理"); return
        }
        display(result)
    }

    @objc private func restoreImage() { display(original) }

    @objc private func replaceFile() {
        onChooseFile? { [weak self] url in
            guard let self else { return }
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
                  let replacement = PinBoard.readImage(data) else {
                self.onNotice?("图片过大或无法读取"); return
            }
            self.original = replacement
            self.text = nil
            self.fileURL = url
            self.surface.setImageLabel("\(AppBrand.name)贴图")
            self.display(replacement, fitToScreen: true)
        }
    }

    @objc private func revealFile() {
        if let fileURL { NSWorkspace.shared.activateFileViewerSelecting([fileURL]) }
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

    @objc private func transferImage() {
        guard let bitmap = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { onNotice?("无法读取贴图"); return }
        TransferStation.shared.add(image: bitmap)
    }

    @objc private func save() {
        guard let bitmap = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            onNotice?("无法读取贴图"); return
        }
        onSave?(bitmap) { [weak self, weak image] url in
            guard let self, self.image === image else { return }
            self.fileURL = url
        }
    }
    @objc private func closePin() { close() }
}
