import AppKit

// 按钮只属于贴图的显示层，不会被合成进复制或保存的图像。
final class PinSurface: NSView {
    enum Action: Int, CaseIterable {
        case copy, save, lock, more, close

        func label(locked: Bool) -> (String, String) {
            switch self {
            case .copy: ("doc.on.doc", "复制图片 ⌘C")
            case .save: ("square.and.arrow.down", "另存为 PNG ⌘S")
            case .lock: locked ? ("lock.fill", "解锁位置") : ("lock.open", "锁定位置")
            case .more: ("ellipsis", "更多操作")
            case .close: ("xmark", "关闭贴图 ⌘W")
            }
        }
    }

    private let picture = NSImageView()
    var image: NSImage? {
        get { picture.image }
        set { picture.image = newValue }
    }
    // 不透明度只作用于图片，低透明度时也能看清工具和当前数值。
    var imageOpacity: CGFloat {
        get { picture.alphaValue }
        set { picture.alphaValue = min(1, max(0.15, newValue)) }
    }
    private let tools = NSView()
    private let feedback = NSTextField(labelWithString: "")
    private var clearFeedback: Timer?
    private var buttons = [NSButton]()
    var onAction: ((Action, NSButton) -> Void)?
    var onHover: ((Bool) -> Void)?
    var showsToolbar = false { didSet { updateAppearance() } }
    var locked = false {
        didSet {
            configure(buttons[Action.lock.rawValue], action: .lock)
            window?.invalidateCursorRects(for: self)
            flash(locked ? "已锁定" : "已解锁")
        }
    }

    init(image: NSImage, size: CGSize) {
        super.init(frame: NSRect(origin: .zero, size: size))
        self.image = image
        picture.imageScaling = .scaleAxesIndependently
        picture.frame = bounds
        picture.autoresizingMask = [.width, .height]
        addSubview(picture)
        wantsLayer = true
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
                                      owner: self))
        tools.frame = NSRect(x: 0, y: 0, width: 146, height: 34)
        tools.addSubview(SnipToolbar.backdrop(frame: tools.bounds, radius: 12))
        addSubview(tools)
        for action in Action.allCases {
            let button = NSButton(frame: NSRect(x: 0, y: 3, width: 28, height: 28))
            button.tag = action.rawValue
            button.imagePosition = .imageOnly
            button.symbolConfiguration = .init(pointSize: 13, weight: .medium)
            button.bezelStyle = .accessoryBarAction
            button.showsBorderOnlyWhileMouseInside = true
            button.target = self
            button.action = #selector(pressed(_:))
            configure(button, action: action)
            tools.addSubview(button)
            buttons.append(button)
        }
        feedback.isHidden = true
        feedback.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        feedback.alignment = .center
        feedback.textColor = .white
        feedback.wantsLayer = true
        feedback.layer?.backgroundColor = NSColor.black.withAlphaComponent(
            NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency ? 1 : 0.82
        ).cgColor
        feedback.layer?.cornerRadius = 7
        feedback.layer?.masksToBounds = true
        addSubview(feedback)
        updateAppearance()
    }

    required init?(coder: NSCoder) { fatalError() }

    func setImageLabel(_ label: String) { picture.setAccessibilityLabel(label) }

    private func configure(_ button: NSButton, action: Action) {
        let (icon, label) = action.label(locked: locked)
        button.image = NSImage(systemSymbolName: icon, accessibilityDescription: label)
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.contentTintColor = action == .lock && locked ? .controlAccentColor : .labelColor
    }

    @objc private func pressed(_ button: NSButton) {
        guard let action = Action(rawValue: button.tag) else { return }
        onAction?(action, button)
    }

    override func layout() {
        super.layout()
        // 窄贴图优先保留更多和关闭，极小选区仍可右键。
        let count = min(buttons.count, max(0, Int((bounds.width - 18) / 28)))
        let width = CGFloat(count * 28 + 6)
        tools.frame = NSRect(x: bounds.width - width - 6, y: bounds.height - 40, width: width, height: 34)
        for (index, button) in buttons.reversed().enumerated() {
            button.isHidden = index >= count
            button.setFrameOrigin(NSPoint(x: width - 31 - CGFloat(index * 28), y: 3))
        }
        updateAppearance()
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if !locked { addCursorRect(bounds, cursor: .openHand) }
        if !tools.isHidden { addCursorRect(tools.frame, cursor: .arrow) }
    }

    // 连续滚动时复用同一条反馈，避免叠加多个提示或盖住小贴图的按钮。
    func flash(_ message: String) {
        clearFeedback?.invalidate()
        feedback.stringValue = message
        let width = ceil(feedback.intrinsicContentSize.width) + 16
        feedback.isHidden = width + 12 > bounds.width || bounds.height < 76
        guard !feedback.isHidden else { return }
        feedback.frame = NSRect(x: (bounds.midX - width / 2).rounded(), y: 7, width: width, height: 21)
        clearFeedback = Timer.scheduledTimer(withTimeInterval: 0.85, repeats: false) { [weak feedback] _ in
            MainActor.assumeIsolated { feedback?.isHidden = true }
        }
    }

    private func updateAppearance() {
        let hide = !showsToolbar || bounds.width < 74 || bounds.height < 52
        if tools.isHidden != hide {
            tools.isHidden = hide
            window?.invalidateCursorRects(for: self)
        }
    }

    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }

    func isOverToolbar(_ location: CGPoint) -> Bool {
        !tools.isHidden && tools.frame.contains(convert(location, from: nil))
    }
}

// 单独的透明子窗口只绘制图片外侧的柔光，留白不会拦截底下应用的鼠标事件。
final class PinGlow: NSPanel {
    private static let margin: CGFloat = 20

    private final class Halo: NSView {
        override func draw(_ dirtyRect: NSRect) {
            guard let context = NSGraphicsContext.current?.cgContext else { return }
            let inner = bounds.insetBy(dx: PinGlow.margin, dy: PinGlow.margin)
            context.saveGState()
            context.setShadow(offset: .zero, blur: 14, color: NSColor.systemBlue.withAlphaComponent(0.60).cgColor)
            context.setFillColor(NSColor.black.cgColor)
            context.fill(inner)
            context.restoreGState()
            // 贴图本身可能有透明区域，内部不能残留任何颜色。
            context.clear(inner)
        }
    }

    init(for pin: NSWindow) {
        super.init(contentRect: pin.frame.insetBy(dx: -Self.margin, dy: -Self.margin),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        ignoresMouseEvents = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        level = pin.level
        collectionBehavior = pin.collectionBehavior
        animationBehavior = .none
        setAccessibilityElement(false)
        contentView = Halo(frame: NSRect(origin: .zero, size: frame.size))
    }

    func follow(_ pin: NSWindow) {
        setFrame(pin.frame.insetBy(dx: -Self.margin, dy: -Self.margin), display: false)
        contentView?.needsDisplay = true
    }
}
