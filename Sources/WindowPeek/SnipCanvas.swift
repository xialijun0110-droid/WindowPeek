import AppKit
import Carbon

final class SnipCanvas: NSView, NSTextFieldDelegate {
    private weak var owner: SnipController?
    private let bitmap: SnipBitmap
    private var geometry: SnipGeometry { bitmap.geometry }
    private let windows: [CGRect]
    private var hoverRect: CGRect?
    private(set) var selection: CGRect?
    private var marks = [SnipMark]()
    private var pending: SnipMark?
    private var magnifier: CGPoint?
    private var tool: SnipTool?
    private var editor: NSTextField?
    private lazy var toolbar = SnipToolbar { [weak self] in self?.perform($0) }
    private let palette: [NSColor] = [.systemRed, .systemOrange, .systemGreen, .systemBlue, .white, .black]
    private var colorIndex = 0
    private var color: NSColor { palette[colorIndex] }

    private enum Drag {
        case select(CGPoint, CGRect)
        case move(CGPoint, CGRect)
        case resize(CGPoint, CGRect)
        case draw
    }
    private var drag: Drag?
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(bitmap: SnipBitmap, windows: [CGRect], owner: SnipController) {
        self.bitmap = bitmap
        self.windows = windows
        self.owner = owner
        super.init(frame: bitmap.geometry.bounds)
        wantsLayer = true
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited,
                                                            .mouseMoved, .cursorUpdate], owner: self))
    }

    required init?(coder: NSCoder) { fatalError() }

    // 第一次进入某个屏幕时预选该处最靠前的窗口。选定后不让其他屏幕抢走键盘焦点。
    func hover(at point: CGPoint) {
        guard selection == nil, drag == nil, owner?.focus(self) == true else { return }
        let rect = windows.first(where: { $0.contains(point) }) ?? bounds
        if rect != hoverRect {
            hoverRect = rect
            needsDisplay = true
        }
    }

    func clearHover() {
        hoverRect = nil
        needsDisplay = true
    }

    func cancel() { owner?.cancel() }
    override func mouseEntered(with event: NSEvent) { hover(at: event.locationInWindow) }
    override func mouseMoved(with event: NSEvent) { hover(at: event.locationInWindow) }
    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }

    private func handles(_ rect: CGRect) -> [(unit: CGPoint, point: CGPoint)] {
        var result = [(CGPoint, CGPoint)]()
        for x in [CGFloat(0), 0.5, 1] {
            for y in [CGFloat(0), 0.5, 1] where x != 0.5 || y != 0.5 {
                result.append((CGPoint(x: x, y: y), CGPoint(x: rect.minX + x * rect.width, y: rect.minY + y * rect.height)))
            }
        }
        return result
    }

    override func mouseDown(with event: NSEvent) {
        guard owner?.focus(self) == true else { return }
        commitText()
        let point = geometry.clamped(event.locationInWindow)
        if let rect = selection {
            if event.clickCount == 2, rect.contains(point), tool == nil { finish(.copy); return }
            if let tool, rect.contains(point) {
                if tool == .text { beginText(at: point, in: rect); return }
                pending = SnipMark(tool, color: color, at: point)
                drag = .draw
            } else if marks.isEmpty {
                if let handle = handles(rect).first(where: { hypot(point.x - $0.point.x, point.y - $0.point.y) <= 7 }) {
                    drag = .resize(handle.unit, rect)
                } else if rect.contains(point) {
                    drag = .move(point, rect)
                }
            } else { return }
        }
        if drag == nil {
            let target = windows.first(where: { $0.contains(point) }) ?? bounds
            drag = .select(point, target)
        }
        toolbar.isHidden = true
    }

    override func mouseDragged(with event: NSEvent) {
        let point = geometry.clamped(event.locationInWindow)
        switch drag {
        case .select(let start, let target):
            magnifier = point
            selection = geometry.dragged(from: start, to: point) ?? target
        case .move(let start, let original):
            selection = geometry.moved(original, dx: point.x - start.x, dy: point.y - start.y)
        case .resize(let unit, let original):
            magnifier = point
            selection = geometry.resized(original, handle: unit, to: point)
        case .draw:
            pending?.extend(to: geometry.clamped(point, to: selection))
        case nil: return
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard drag != nil else { return }
        mouseDragged(with: event)
        if let mark = pending, mark.isVisible { marks.append(mark) }
        pending = nil
        magnifier = nil
        drag = nil
        showToolbar()
    }

    private func showToolbar() {
        needsDisplay = true
        guard let rect = selection else { return }
        if toolbar.superview == nil { addSubview(toolbar) }
        toolbar.update(tool: tool, color: color, canUndo: !marks.isEmpty)
        toolbar.frame = geometry.toolbarFrame(for: rect, natural: toolbar.naturalSize)
        toolbar.setBoundsSize(toolbar.naturalSize)
        toolbar.isHidden = false
    }

    private func beginText(at point: CGPoint, in rect: CGRect) {
        let x = min(point.x, max(rect.minX, rect.maxX - 105))
        let y = max(rect.minY, min(point.y - 15, rect.maxY - 30))
        let field = NSTextField(frame: CGRect(x: x, y: y, width: min(rect.maxX - x, 360), height: 30))
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 20, weight: .semibold)
        field.placeholderString = "输入标注"
        field.textColor = color
        field.backgroundColor = color == .black ? .white : .black.withAlphaComponent(0.72)
        field.isBezeled = false
        field.delegate = self
        editor = field
        addSubview(field)
        window?.makeFirstResponder(field)
    }

    func controlTextDidEndEditing(_ obj: Notification) { commitText() }

    private func commitText() {
        guard let field = editor else { return }
        editor = nil
        field.delegate = nil
        let point = CGPoint(x: field.frame.minX + 2, y: field.frame.minY + 3)
        var mark = SnipMark(.text, color: color, at: point)
        mark.text = field.stringValue
        field.removeFromSuperview()
        window?.makeFirstResponder(self)
        if mark.isVisible {
            marks.append(mark)
            showToolbar()
        }
    }

    private func perform(_ action: SnipToolbar.Action) {
        commitText()
        switch action {
        case .tool(let choice): tool = tool == choice ? nil : choice
        case .color: colorIndex = (colorIndex + 1) % palette.count
        case .undo: _ = marks.popLast()
        case .finish(let output): finish(output); return
        case .cancel: cancel(); return
        }
        showToolbar()
    }

    func handleKey(_ event: NSEvent) -> Bool {
        let key = Int(event.keyCode)
        if editor != nil {
            if key == kVK_Escape, (window?.firstResponder as? NSTextView)?.hasMarkedText() != true {
                editor?.stringValue = ""
                commitText()
                return true
            }
            return false
        }
        if key == kVK_Escape { cancel(); return true }
        guard drag == nil else { return true }
        if key == kVK_Return || key == kVK_ANSI_KeypadEnter { finish(.copy); return true }
        if key == kVK_ANSI_P { finish(.pin); return true }
        if let rect = selection, marks.isEmpty {
            let step = event.modifierFlags.contains(.shift) ? 10 : 1
            let dx = key == kVK_LeftArrow ? -step : (key == kVK_RightArrow ? step : 0)
            let dy = key == kVK_DownArrow ? -step : (key == kVK_UpArrow ? step : 0)
            if dx != 0 || dy != 0 {
                selection = geometry.nudged(rect, dx: dx, dy: dy)
                showToolbar()
                return true
            }
        }
        if event.modifierFlags.contains(.command) {
            switch key {
            case kVK_ANSI_Z: perform(.undo)
            case kVK_ANSI_C: finish(.copy)
            case kVK_ANSI_S: finish(.save)
            case kVK_ANSI_A where marks.isEmpty: selection = bounds; showToolbar()
            default: return false
            }
            return true
        }
        return false
    }

    private func finish(_ action: SnipController.Output) {
        guard let rect = selection ?? hoverRect, let image = bitmap.crop(rect, marks: marks) else {
            NSSound.beep()
            return
        }
        owner?.finish(image, size: rect.size, action: action)
    }

    override func draw(_ dirtyRect: NSRect) {
        let region = selection ?? hoverRect
        let mask = NSBezierPath(rect: bounds)
        if let region { mask.appendRect(region) }
        mask.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.43).setFill()
        mask.fill()
        guard let rect = region, let pixels = geometry.pixelRect(rect) else { return }

        NSGraphicsContext.saveGraphicsState()
        rect.clip()
        for mark in marks { bitmap.draw(mark) }
        if let pending { bitmap.draw(pending) }
        NSGraphicsContext.restoreGraphicsState()

        let line = NSBezierPath(rect: rect.insetBy(dx: 0.75, dy: 0.75))
        line.lineWidth = 1.5
        NSColor.systemCyan.setStroke()
        line.stroke()
        if selection != nil, tool == nil, marks.isEmpty {
            for handle in handles(rect) {
                let box = CGRect(x: handle.point.x - 3, y: handle.point.y - 3, width: 6, height: 6)
                NSColor.white.setFill()
                box.fill()
                NSColor.systemCyan.setStroke()
                box.frame()
            }
        }
        let dimensions = "\(Int(pixels.width)) × \(Int(pixels.height))"
        let message = selection != nil ? dimensions : dimensions + "   ·   单击选窗，拖动框选，Esc 取消"
        let label = NSAttributedString(string: message, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.white
        ])
        let width = label.size().width + 18
        let x = min(bounds.width - width - 6, max(6, rect.minX))
        let y = min(bounds.height - 30, rect.maxY + 6)
        NSColor.black.withAlphaComponent(0.80).setFill()
        NSBezierPath(roundedRect: NSRect(x: x, y: y, width: width, height: 24), xRadius: 6, yRadius: 6).fill()
        label.draw(at: CGPoint(x: x + 9, y: y + 5))
        if let magnifier, let context = NSGraphicsContext.current?.cgContext {
            bitmap.magnify(magnifier, in: context)
        }
    }
}
