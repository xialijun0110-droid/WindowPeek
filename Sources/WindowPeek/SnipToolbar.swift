import AppKit

// 选区面板不激活应用，第一次点按就应触发操作。
private final class SnipButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    var selected = false { didSet { refresh() } }
    private var hovered = false { didSet { refresh() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        isBordered = false
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited], owner: self))
    }

    required init?(coder: NSCoder) { fatalError() }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func viewDidHide() { hovered = false }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); refresh() }

    private func refresh() {
        let tint = selected ? NSColor.controlAccentColor : NSColor.labelColor
        let alpha: CGFloat = selected ? 0.18 : 0
        layer?.backgroundColor = tint.withAlphaComponent(alpha + (hovered && isEnabled ? 0.09 : 0)).cgColor
    }
}

// 新入口独立于标注栏，窄屏或靠边选区也不改变原有按钮的顺序和热区。
final class SnipSelectionActions: NSView {
    enum Action { case recognize, scroll, redact, table }
    static let naturalSize = CGSize(width: 429, height: 44)
    private let action: (Action) -> Void
    private let redact = SnipButton(frame: .zero)
    private let more = SnipButton(frame: .zero)
    private let scroll = SnipButton(frame: .zero)

    init(action: @escaping (Action) -> Void) {
        self.action = action
        super.init(frame: CGRect(origin: .zero, size: Self.naturalSize))
        wantsLayer = true
        addSubview(SnipToolbar.backdrop(frame: bounds, radius: 14))
        let rule = NSBox(frame: CGRect(x: 110, y: 12, width: 1, height: 18))
        rule.boxType = .separator
        addSubview(rule)
        func add(_ button: NSButton, x: CGFloat, title: String, symbol: String, color: NSColor) {
            button.frame = CGRect(x: x, y: 5, width: 101, height: 32)
            button.font = .systemFont(ofSize: 13, weight: .medium)
            button.title = " " + title
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            button.imagePosition = .imageLeading
            button.imageHugsTitle = true
            button.contentTintColor = color
            button.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 15, weight: .medium)
                .applying(.init(hierarchicalColor: color))
            button.setAccessibilityLabel(title)
            button.target = self
            button.action = #selector(choose(_:))
            addSubview(button)
        }
        add(SnipButton(frame: .zero), x: 5, title: "识别文字", symbol: "text.viewfinder", color: .systemBlue)
        add(scroll, x: 114, title: "滚动截图", symbol: "arrow.up.and.down.square", color: .systemTeal)
        add(redact, x: 220, title: "智能打码", symbol: "shield.lefthalf.filled", color: .systemBlue)
        add(more, x: 322, title: "更多", symbol: "chevron.down", color: .labelColor)
    }

    required init?(coder: NSCoder) { fatalError() }
    override func mouseDown(with event: NSEvent) {}
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    func reviewing(_ active: Bool) {
        redact.selected = active
        for case let button as NSButton in subviews { button.isEnabled = !active || button === redact }
        redact.toolTip = active ? "返回选区" : "智能打码"
    }

    func update(pixels: CGSize, annotated: Bool) {
        let small = pixels.width < 48 || pixels.height < 64
        scroll.isEnabled = !annotated && !small
        scroll.toolTip = annotated ? "请先撤销标注，再滚动截图" : (small ? "请扩大选区后再滚动截图" : "向下滚动并拼接长图")
    }

    @objc private func choose(_ sender: NSButton) {
        if sender === more {
            let menu = NSMenu()
            let table = menu.addItem(withTitle: "识别表格", action: #selector(readTable), keyEquivalent: "")
            table.target = self
            table.image = NSImage(systemSymbolName: "tablecells", accessibilityDescription: nil)
            menu.popUp(positioning: nil, at: CGPoint(x: 0, y: 0), in: more)
        } else { action(sender === scroll ? .scroll : (sender === redact ? .redact : .recognize)) }
    }

    @objc private func readTable() {
        action(.table)
    }
}

extension SnipGeometry {
    func actionsFrame(for rect: CGRect, toolbar: CGRect, natural: CGSize) -> CGRect {
        let margin: CGFloat = 10
        let scale = min(1, (size.width - 2 * margin) / natural.width, (size.height - 2 * margin) / natural.height)
        let w = natural.width * scale, h = natural.height * scale
        let x = min(size.width - w - margin, max(margin, rect.maxX - w))
        let top = size.height - h - margin
        // 原标注栏若已避让到上方，新的操作栏再向上错开一行。
        let positions = [rect.maxY + margin, toolbar.minY >= rect.maxY ? toolbar.maxY + margin : -1, rect.maxY - h - margin,
                         toolbar.minY - h - margin, top, margin]
        for y in positions where (margin...max(margin, top)).contains(y) {
            let frame = CGRect(x: x, y: y, width: w, height: h)
            if !frame.intersects(toolbar) { return frame }
        }
        return CGRect(x: x, y: top, width: w, height: h)
    }
}

final class SnipToolbar: NSView {
    enum Picker { case color, width }
    enum Action {
        case tool(SnipTool), options(Picker), color(NSColor), width(CGFloat), undo, redo, cancel, finish(SnipController.Output)
    }

    private let action: (Action) -> Void
    private static let palette: [(NSColor, String)] = [
        (.systemRed, "红色"), (.systemOrange, "橙色"), (.systemYellow, "黄色"), (.systemGreen, "绿色"),
        (.systemBlue, "蓝色"), (.white, "白色"), (.black, "黑色")
    ]
    private var items = [(Action, SnipButton)]()
    private var picker: Picker?
    private var choices = [(Action, SnipButton)]()
    private(set) var naturalSize = CGSize.zero

    init(availableWidth: CGFloat, action: @escaping (Action) -> Void) {
        self.action = action
        super.init(frame: .zero)
        wantsLayer = true
        let compact = availableWidth < 710
        let content = NSView(frame: .zero)
        let size: CGFloat = compact ? 28 : 32, inset: CGFloat = compact ? 6 : 8, gap: CGFloat = 2
        var x = inset, y = compact ? inset + size + 4 : inset
        func add(_ kind: Action, _ symbol: String, _ title: String) {
            let button = SnipButton(frame: NSRect(x: x, y: y, width: size, height: size))
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
            button.title = button.image == nil ? String(title.prefix(2)) : ""
            button.imagePosition = button.image == nil ? .noImage : .imageOnly
            button.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
            button.toolTip = title
            button.setAccessibilityLabel(title)
            button.target = self
            button.action = #selector(clickButton(_:))
            button.tag = items.count
            items.append((kind, button))
            content.addSubview(button)
            x += size + gap
        }
        func separator() {
            let rule = NSBox(frame: NSRect(x: x + 4, y: y + 6, width: 1, height: size - 12))
            rule.boxType = .separator
            content.addSubview(rule)
            x += 10
        }
        for tool in SnipTool.allCases { add(.tool(tool), tool.label.0, tool.label.1) }
        if compact {
            x = inset
            y = inset
        } else {
            separator()
        }
        add(.options(.color), "circle.fill", "选择标注颜色")
        add(.options(.width), "minus", "选择粗细")
        separator()
        add(.undo, "arrow.uturn.backward", "撤销 ⌘Z")
        add(.redo, "arrow.uturn.forward", "重做 ⌘⇧Z")
        separator()
        add(.cancel, "xmark", "取消 Esc")
        add(.finish(.pin), "pin.fill", "贴图 P")
        if TransferStation.shared.enabled { add(.finish(.transfer), "tray.full", "加入文件中转站") }
        add(.finish(.save), "square.and.arrow.down", "保存为 PNG ⌘S")
        add(.finish(.copy), "doc.on.doc", "复制到剪贴板 ↩")
        naturalSize = CGSize(width: x + inset - gap, height: size + inset * 2 + (compact ? size + 4 : 0))
        setFrameSize(naturalSize)
        // 玻璃只负责背景，按钮始终在最前面，缩放时随工具栏的 bounds 一起变换。
        addSubview(Self.backdrop(frame: bounds, radius: 14))
        content.frame = bounds
        addSubview(content)
    }

    static func backdrop(frame: CGRect, radius: CGFloat) -> NSView {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: frame)
            glass.autoresizingMask = [.width, .height]
            glass.cornerRadius = radius
            glass.style = .regular
            return glass
        }
        #endif
        let material = NSVisualEffectView(frame: frame)
        material.autoresizingMask = [.width, .height]
        material.material = .hudWindow
        material.blendingMode = .withinWindow
        material.state = .active
        material.wantsLayer = true
        material.layer?.cornerRadius = radius
        material.layer?.masksToBounds = true
        material.layer?.borderWidth = 0.5
        material.layer?.borderColor = NSColor.separatorColor.cgColor
        return material
    }

    required init?(coder: NSCoder) { fatalError() }

    // 在按钮间隙点按不应穿透到画布，误触重新框选或双击复制。
    override func mouseDown(with event: NSEvent) { dismissPicker() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    @objc private func clickButton(_ sender: NSButton) {
        let item = items[sender.tag].0
        let previous = picker
        dismissPicker()
        if case .options(let type) = item, type == previous { return }
        action(item)
    }

    @objc private func choose(_ sender: NSButton) {
        let choice = choices[sender.tag].0
        dismissPicker()
        action(choice)
    }

    @discardableResult func dismissPicker() -> Bool {
        guard picker != nil else { return false }
        picker = nil
        for (_, button) in choices { button.removeFromSuperview() }
        choices.removeAll()
        for (item, button) in items {
            if case .tool = item { button.isHidden = false }
            if case .options = item { button.selected = false }
        }
        return true
    }

    // 选项临时占用原标注工具的位置，紧凑双行布局也不额外占用截图区域。
    func showPicker(_ type: Picker, tool: SnipTool?, color: NSColor, width: CGFloat) {
        guard let first = items.first?.1, let content = first.superview else { return }
        dismissPicker()
        picker = type
        for (item, button) in items {
            if case .tool = item { button.isHidden = true }
            if case .options(let option) = item { button.selected = type == option }
        }
        func add(_ choice: Action, label: String, selected: Bool) -> SnipButton {
            let step: CGFloat = type == .color ? 41 : 96
            let frame = first.frame.offsetBy(dx: CGFloat(choices.count) * step, dy: 0)
            let button = SnipButton(frame: CGRect(origin: frame.origin, size: CGSize(width: step - 2, height: frame.height)))
            button.title = ""
            button.toolTip = label
            button.setAccessibilityLabel(label)
            button.setAccessibilitySelected(selected)
            button.selected = selected
            button.tag = choices.count
            button.target = self
            button.action = #selector(choose(_:))
            choices.append((choice, button))
            content.addSubview(button)
            return button
        }
        switch type {
        case .color:
            for (value, label) in Self.palette {
                let active = value == color
                let button = add(.color(value), label: label, selected: active)
                button.image = Self.swatch(value, selected: active)
                button.imagePosition = .imageOnly
            }
        case .width:
            for value: CGFloat in [2, 3, 5] {
                let title = Self.sizeLabel(value, tool: tool)
                let button = add(.width(value), label: title, selected: width == value)
                button.title = title
                button.image = tool == .text ? NSImage(systemSymbolName: "textformat.size", accessibilityDescription: nil) : Self.strokeIcon(value)
                button.imagePosition = .imageLeading
                button.contentTintColor = width == value ? .controlAccentColor : .labelColor
            }
        }
    }

    // 中灰外圈让黑白色点在相近背景上也清晰；按色点本身的亮度决定勾选符号颜色。
    private static func swatch(_ color: NSColor, selected: Bool) -> NSImage {
        NSImage(size: CGSize(width: 22, height: 22), flipped: false) { rect in
            let circle = NSBezierPath(ovalIn: rect.insetBy(dx: 1.5, dy: 1.5))
            color.setFill()
            circle.fill()
            NSColor(white: 0.48, alpha: 1).setStroke()
            circle.stroke()
            if selected, let rgb = color.usingColorSpace(.sRGB) {
                func linear(_ v: CGFloat) -> CGFloat { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
                let lightness = 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent)
                (lightness > 0.179 ? NSColor.black : .white).setStroke()
                let check = NSBezierPath()
                check.lineWidth = 2
                check.lineCapStyle = .round
                check.lineJoinStyle = .round
                check.move(to: CGPoint(x: 6, y: 11))
                check.line(to: CGPoint(x: 10, y: 7))
                check.line(to: CGPoint(x: 16, y: 15))
                check.stroke()
            }
            return true
        }
    }

    private static func sizeLabel(_ width: CGFloat, tool: SnipTool?) -> String {
        let points = tool == .text ? SnipMark.font(for: width).pointSize : (tool == .highlighter ? width * 5 : width)
        return "\(Int(points)) pt"
    }

    private static func strokeIcon(_ width: CGFloat) -> NSImage {
        let icon = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            NSColor.black.setFill()
            let line = rect.insetBy(dx: 1, dy: (rect.height - width) / 2)
            NSBezierPath(roundedRect: line, xRadius: width / 2, yRadius: width / 2).fill()
            return true
        }
        icon.isTemplate = true
        return icon
    }

    func reviewing(_ active: Bool) {
        for (_,button) in items { button.isEnabled = !active }
        toolTip = active ? "请先应用打码或取消，再继续标注和导出" : nil
    }

    func update(tool: SnipTool?, color: NSColor, width: CGFloat, canUndo: Bool, canRedo: Bool) {
        for (item, button) in items {
            switch item {
            case .tool(let key):
                button.selected = key == tool
                button.setAccessibilitySelected(key == tool)
                button.contentTintColor = key == tool ? .controlAccentColor : .labelColor
            case .options(.color):
                button.isEnabled = tool != .eraser && tool != .mosaic
                button.image = Self.swatch(color, selected: false)
                if let name = Self.palette.first(where: { $0.0 == color })?.1 {
                    button.setAccessibilityLabel("选择标注颜色，当前 " + name)
                }
            case .options(.width):
                button.isEnabled = tool != .eraser && tool != .mosaic
                let label = (tool == .text ? "选择字号，当前 " : "选择粗细，当前 ") + Self.sizeLabel(width, tool: tool)
                button.toolTip = label
                button.setAccessibilityLabel(label)
                button.image = tool == .text ? NSImage(systemSymbolName: "textformat.size", accessibilityDescription: label) : Self.strokeIcon(width)
            case .undo: button.isEnabled = canUndo
            case .redo: button.isEnabled = canRedo
            case .finish(.pin): button.contentTintColor = .controlAccentColor
            default: break
            }
        }
    }
}
