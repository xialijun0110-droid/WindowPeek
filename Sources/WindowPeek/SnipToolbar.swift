import AppKit

final class SnipToolbar: NSView {
    enum Action {
        case tool(SnipTool), color, undo, cancel, finish(SnipController.Output)
    }

    private let action: (Action) -> Void
    private var items = [(Action, NSButton)]()
    private(set) var naturalSize = CGSize.zero

    init(action: @escaping (Action) -> Void) {
        self.action = action
        super.init(frame: .zero)
        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true
        let content = NSView(frame: .zero)
        content.wantsLayer = true
        var x: CGFloat = 7
        func add(_ kind: Action, _ symbol: String, _ title: String) {
            let button = NSButton(frame: NSRect(x: x, y: 6, width: 34, height: 34))
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
            button.title = button.image == nil ? String(title.prefix(2)) : ""
            button.imagePosition = button.image == nil ? .noImage : .imageOnly
            button.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
            button.focusRingType = .none
            button.isBordered = false
            button.toolTip = title
            button.setAccessibilityLabel(title)
            button.wantsLayer = true
            button.layer?.cornerRadius = 17
            button.target = self
            button.action = #selector(clickButton(_:))
            button.tag = items.count
            items.append((kind, button))
            content.addSubview(button)
            x += 36
        }
        func separator() {
            let rule = NSBox(frame: NSRect(x: x + 5, y: 12, width: 1, height: 22))
            rule.boxType = .separator
            content.addSubview(rule)
            x += 13
        }
        for tool in SnipTool.allCases { add(.tool(tool), tool.label.0, tool.label.1) }
        add(.color, "circle.fill", "切换标注颜色")
        add(.undo, "arrow.uturn.backward", "撤销 ⌘Z")
        separator()
        add(.finish(.pin), "pin.fill", "贴图 P")
        add(.finish(.save), "square.and.arrow.down", "保存为 PNG ⌘S")
        add(.cancel, "xmark", "取消 Esc")
        add(.finish(.copy), "checkmark", "复制到剪贴板 ↩")
        naturalSize = CGSize(width: x + 5, height: 46)
        setFrameSize(naturalSize)
        content.frame = bounds
        content.autoresizingMask = [.width, .height]
        let radius = bounds.height / 2
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: bounds)
            glass.cornerRadius = radius
            glass.style = .regular
            glass.contentView = content
            addSubview(glass)
            return
        }
        #endif
        let material = NSVisualEffectView(frame: bounds)
        material.material = .hudWindow
        material.blendingMode = .withinWindow
        material.state = .active
        material.wantsLayer = true
        material.layer?.cornerRadius = radius
        material.layer?.masksToBounds = true
        material.layer?.borderWidth = 1
        material.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
        material.addSubview(content)
        addSubview(material)
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func clickButton(_ sender: NSButton) { action(items[sender.tag].0) }

    func update(tool: SnipTool?, color: NSColor, canUndo: Bool) {
        for (item, button) in items {
            button.contentTintColor = .white
            switch item {
            case .tool(let key):
                button.layer?.backgroundColor = key == tool ? NSColor.systemBlue.cgColor : nil
            case .color:
                button.contentTintColor = color
                button.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.14).cgColor
                button.layer?.borderColor = NSColor.white.withAlphaComponent(0.3).cgColor
                button.layer?.borderWidth = 0.5
            case .undo: button.isEnabled = canUndo
            case .finish(.copy): button.layer?.backgroundColor = NSColor.systemBlue.cgColor
            default: break
            }
        }
    }
}
