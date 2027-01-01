import AppKit
import Carbon
import SwiftUI

final class SnipCanvas: NSView, NSTextFieldDelegate {
    private weak var owner: SnipController?
    private let bitmap: SnipBitmap
    private var geometry: SnipGeometry { bitmap.geometry }
    private let windows: [CGRect]
    private var hoverRect: CGRect?
    private(set) var selection: CGRect? {
        // 标注坐标属于当前选区，框选范围变化后不能恢复上一次的标注。
        didSet { if selection != oldValue { history = SnipHistory() } }
    }
    private var history = SnipHistory()
    private var marks: [SnipMark] { history.marks }
    private var pending: SnipMark?
    private var magnifier: CGPoint?
    private var tool: SnipTool?
    private var editor: NSTextField?
    private lazy var toolbar = SnipToolbar(availableWidth: bounds.width) { [weak self] in self?.perform($0) }
    private lazy var actions = SnipSelectionActions { [weak self] in self?.enter($0) }
    private var ocr: SnipOCRView?
    private var review: NSHostingView<SnipReviewView>?
    var isRecognizing: Bool { ocr != nil || review != nil }
    private var ink = NSColor.systemRed
    private var highlighterColor = NSColor.systemYellow
    private var color: NSColor { tool == .highlighter ? highlighterColor : ink }
    private var lineWidth: CGFloat = 3

    private enum Drag {
        case select(CGPoint, CGRect)
        case move(CGPoint, CGRect)
        case resize(CGPoint, CGRect)
        case draw
        case erase(CGPoint)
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

    func cancel() {
        if selection != nil, toolbar.dismissPicker() { return }
        owner?.cancel()
    }
    override func mouseEntered(with event: NSEvent) { hover(at: event.locationInWindow) }
    override func mouseMoved(with event: NSEvent) { hover(at: event.locationInWindow) }
    override func cursorUpdate(with event: NSEvent) {
        if review != nil { NSCursor.arrow.set(); return }
        if let ocr { ocr.cursorUpdate(with: event); return }
        if selection != nil, !toolbar.isHidden,
           toolbar.frame.contains(event.locationInWindow) || actions.frame.contains(event.locationInWindow) { NSCursor.arrow.set() }
        else { NSCursor.crosshair.set() }
    }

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
        guard !isRecognizing, owner?.focus(self) == true else { return }
        if selection != nil, toolbar.dismissPicker() { return }
        commitText()
        let point = geometry.clamped(event.locationInWindow)
        if let rect = selection {
            if event.clickCount == 2, rect.contains(point), tool == nil { finish(.copy); return }
            if let tool, rect.contains(point) {
                if tool == .text { beginText(at: point, in: rect); return }
                if tool == .eraser {
                    history.erase(at: point)
                    drag = .erase(point)
                    needsDisplay = true
                } else {
                    pending = SnipMark(tool, color: color, at: point, width: lineWidth)
                    if tool == .number {
                        let highest = marks.filter { $0.tool == .number }.compactMap { Int($0.text) }.max() ?? 0
                        pending?.text = String(highest + 1)
                    }
                    drag = .draw
                }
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
        actions.isHidden = true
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
        case .erase(let last):
            let dx = point.x - last.x, dy = point.y - last.y
            let steps = Int(ceil(hypot(dx, dy) / 5))
            for i in 0..<steps {
                let t = CGFloat(i + 1) / CGFloat(steps)
                let sample = CGPoint(x: last.x + dx * t, y: last.y + dy * t)
                if selection?.contains(sample) == true { history.erase(at: sample) }
            }
            drag = .erase(point)
        case nil: return
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard drag != nil else { return }
        mouseDragged(with: event)
        if let mark = pending { history.append(mark) }
        if case .erase = drag { history.finishErasing() }
        pending = nil
        magnifier = nil
        drag = nil
        showToolbar()
    }

    private func showToolbar() {
        needsDisplay = true
        guard let rect = selection, ocr == nil else { return }
        if toolbar.superview == nil {
            addSubview(toolbar)
            ReviewEngine.prepare()
        }
        if actions.superview == nil { addSubview(actions) }
        toolbar.update(tool: tool, color: color, width: lineWidth, canUndo: history.canUndo, canRedo: history.canRedo)
        toolbar.frame = geometry.toolbarFrame(for: rect, natural: toolbar.naturalSize)
        toolbar.setBoundsSize(toolbar.naturalSize)
        toolbar.isHidden = false
        actions.frame = geometry.actionsFrame(for: rect, toolbar: toolbar.frame, natural: SnipSelectionActions.naturalSize)
        actions.setBoundsSize(SnipSelectionActions.naturalSize)
        actions.update(pixels: geometry.pixelRect(rect)?.size ?? .zero, annotated: !marks.isEmpty)
        actions.isHidden = false
    }

    private func enter(_ action: SnipSelectionActions.Action) {
        if review != nil { if action == .redact { endReview() }; return }
        guard let selection, drag == nil, ocr == nil else { return }
        toolbar.dismissPicker()
        commitText()
        switch action {
        case .redact, .table:
            guard let source = try? SnipOCR.source(bitmap: bitmap, selection: selection, marks: marks) else {
                NSSound.beep(); return
            }
            let anchor = CGRect(x:selection.minX,y:bounds.height-selection.maxY,width:selection.width,height:selection.height)
            let layout = ReviewLayout(size:bounds.size,anchor:anchor,redacting:action == .redact)
            toolbar.isHidden = action != .redact
            actions.isHidden = action != .redact
            let model = ReviewModel(source, mode: action == .redact ? .redact : .table)
            var overlay = SnipReviewView(model: model, back: { [weak self] in self?.endReview() },
                                         apply: { [weak self] masks, white in
                guard let self else { return }
                let batch = masks.map { mask -> SnipMark in
                    let rect = ReviewEngine.flipped(mask.rect)
                        .applying(.init(scaleX: selection.width, y: selection.height))
                        .offsetBy(dx: selection.minX, dy: selection.minY)
                    var mark = SnipMark(.mosaic, color: white ? .white : mask.ink,
                                        at: rect.origin)
                    mark.end = CGPoint(x: rect.maxX, y: rect.maxY)
                    mark.redacted = true
                    mark.texture = mask.pixels
                    return mark
                }
                self.history.applyMasks(batch)
                self.endReview()
            })
            overlay.anchor = anchor
            if marks.isEmpty { overlay.reselect = { [weak self] in self?.resetSelection() } }
            overlay.recognize = { [weak self] in self?.endReview(); self?.enter(.recognize) }
            let view = NSHostingView(rootView: overlay)
            view.sizingOptions = []
            view.frame = bounds
            review = view
            addSubview(view,positioned:.below,relativeTo:toolbar)
            if action == .redact {
                // 保留原位工具栏；遮挡尚未写入位图时禁用导出，避免复制到未打码的原图。
                toolbar.update(tool:.mosaic,color:color,width:lineWidth,canUndo:false,canRedo:false)
                toolbar.reviewing(true)
                actions.reviewing(true)
                func place(_ bar:NSView, _ natural:CGSize, above:Bool) {
                    let width = min(natural.width,layout.panel.minX-30)
                    let height = natural.height * width/natural.width
                    let x = min(layout.panel.minX-width-12,max(10,layout.preview.maxX-width))
                    let y = above ? bounds.height-layout.preview.minY+10 : bounds.height-layout.preview.maxY-height-10
                    bar.frame = CGRect(x:x,y:y,width:width,height:height)
                    bar.setBoundsSize(natural)
                }
                place(toolbar,toolbar.naturalSize,above:false)
                place(actions,SnipSelectionActions.naturalSize,above:true)
            }
            needsDisplay = true
        case .recognize:
            toolbar.isHidden = true
            actions.isHidden = true
            let view = SnipOCRView(bitmap: bitmap, selection: selection, marks: marks, onBack: { [weak self] in
                self?.stopRecognition()
                self?.window?.makeFirstResponder(self)
                self?.showToolbar()
            }, onCopied: { [weak self] in self?.owner?.cancel() })
            ocr = view
            view.frame = bounds
            addSubview(view)
            needsDisplay = true
        case .scroll:
            // 滚动时重新读取屏幕，不能绕过马赛克或丢弃已有标注。
            guard marks.isEmpty else { NSSound.beep(); return }
            owner?.startLong(selection: selection, from: self)
        }
    }

    private func resetSelection() {
        guard marks.isEmpty else { return }
        stopRecognition()
        selection = nil; tool = nil; hoverRect = nil
        actions.isHidden = true; toolbar.isHidden = true
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    private func endReview() {
        stopRecognition()
        window?.makeFirstResponder(self)
        showToolbar()
        needsDisplay = true
    }

    func stopRecognition() {
        if review != nil {
            toolbar.reviewing(false); actions.reviewing(false)
        }
        review?.removeFromSuperview()
        review = nil
        ocr?.cancel()
        ocr?.removeFromSuperview()
        ocr = nil
    }

    private func beginText(at point: CGPoint, in rect: CGRect) {
        let font = SnipMark.font(for: lineWidth)
        let height = font.pointSize + 10
        let x = min(point.x, max(rect.minX, rect.maxX - 105))
        let y = max(rect.minY, min(point.y - height / 2, rect.maxY - height))
        let field = NSTextField(frame: CGRect(x: x, y: y, width: min(rect.maxX - x, 360), height: height))
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.focusRingType = .none
        field.font = font
        field.placeholderString = "输入标注"
        field.textColor = color
        field.backgroundColor = color == .black ? .white : .black.withAlphaComponent(0.72)
        field.isBezeled = false
        field.delegate = self
        editor = field
        addSubview(field, positioned: .below, relativeTo: toolbar)
        window?.makeFirstResponder(field)
    }

    func controlTextDidEndEditing(_ obj: Notification) { commitText() }

    private func commitText(discard: Bool = false) {
        guard let field = editor else { return }
        editor = nil
        field.delegate = nil
        let point = CGPoint(x: field.frame.minX + 2, y: field.frame.minY + 3)
        var mark = SnipMark(.text, color: color, at: point, width: lineWidth)
        // 快捷键可能早于控件结束编辑，优先读取正在输入的内容。
        mark.text = discard ? "" : (field.currentEditor()?.string ?? field.stringValue)
        field.removeFromSuperview()
        window?.makeFirstResponder(self)
        if mark.isVisible {
            history.append(mark)
            showToolbar()
        }
    }

    private func perform(_ action: SnipToolbar.Action) {
        commitText()
        switch action {
        case .tool(let choice): tool = tool == choice ? nil : choice
        case .options(let type):
            toolbar.showPicker(type, tool: tool, color: color, width: lineWidth)
            return
        case .color(let value):
            if tool == .highlighter { highlighterColor = value }
            else { ink = value }
        case .width(let value): lineWidth = value
        case .undo: history.undo()
        case .redo: history.redo()
        case .finish(let output): finish(output); return
        case .cancel: cancel(); return
        }
        showToolbar()
    }

    func handleKey(_ event: NSEvent) -> Bool {
        if review != nil {
            if let field = window?.firstResponder as? NSTextView {
                if field.hasMarkedText() { return false }
                if event.modifierFlags.contains(.command) {
                    switch Int(event.keyCode) {
                    case kVK_ANSI_C: field.copy(nil)
                    case kVK_ANSI_X: field.cut(nil)
                    case kVK_ANSI_V: field.paste(nil)
                    case kVK_ANSI_A: field.selectAll(nil)
                    default: return false
                    }
                    return true
                }
            }
            if event.keyCode == kVK_Escape { endReview(); return true }
            return false
        }
        if let ocr { return ocr.handleKey(event) }
        let key = Int(event.keyCode)
        if editor != nil {
            if key == kVK_ANSI_P, event.modifierFlags.contains(.command) {
                pinSelection()
                return true
            }
            if key == kVK_Escape, (window?.firstResponder as? NSTextView)?.hasMarkedText() != true {
                commitText(discard: true)
                return true
            }
            return false
        }
        if key == kVK_Escape { cancel(); return true }
        guard drag == nil else { return true }
        if selection != nil { toolbar.dismissPicker() }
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
            case kVK_ANSI_Z: perform(event.modifierFlags.contains(.shift) ? .redo : .undo)
            case kVK_ANSI_C: finish(.copy)
            case kVK_ANSI_S: finish(.save)
            case kVK_ANSI_A where marks.isEmpty: selection = bounds; showToolbar()
            default: return false
            }
            return true
        }
        return false
    }

    func pinSelection() {
        guard drag == nil, selection != nil, !isRecognizing else { return }
        commitText()
        finish(.pin)
    }

    private func finish(_ action: SnipController.Output) {
        guard let rect = selection ?? hoverRect, let image = bitmap.crop(rect, marks: marks) else {
            NSSound.beep()
            return
        }
        owner?.finish(image, rect: window?.convertToScreen(rect) ?? rect, action: action)
    }

    override func draw(_ dirtyRect: NSRect) {
        if review != nil {
            NSColor.black.withAlphaComponent(0.43).setFill()
            bounds.fill()
            return
        }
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
        NSColor.systemBlue.setStroke()
        line.stroke()
        if selection != nil, tool == nil, marks.isEmpty, ocr == nil {
            for handle in handles(rect) {
                let box = CGRect(x: handle.point.x - 3, y: handle.point.y - 3, width: 6, height: 6)
                let dot = NSBezierPath(ovalIn: box)
                NSColor.systemBlue.setFill()
                dot.fill()
                NSColor.white.setStroke()
                dot.stroke()
            }
        }
        let dimensions = "\(Int(pixels.width)) × \(Int(pixels.height)) px"
        let message = ocr != nil ? "识别文字" :
            (selection != nil ? dimensions : dimensions + "   ·   单击选窗，拖动框选，Esc 取消")
        let label = NSAttributedString(string: message, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.white
        ])
        let width = label.size().width + 18
        var x = min(bounds.width - width - 6, max(6, rect.minX))
        var y = min(bounds.height - 30, rect.maxY + 6)
        if selection != nil, drag == nil, ocr == nil {
            for item in [toolbar, actions] where item.frame.intersects(CGRect(x: x, y: y, width: width, height: 24)) {
                if item.frame.minX > width + 14 { x = item.frame.minX - width - 8 }
                else { y = item.frame.maxY + 30 <= bounds.height ? item.frame.maxY + 6 : item.frame.minY - 30 }
            }
        }
        let labelRect = CGRect(x: x, y: y, width: width, height: 24)
        if selection == nil || drag != nil || ocr != nil ||
           (bounds.contains(labelRect) && !toolbar.frame.intersects(labelRect) && !actions.frame.intersects(labelRect)) {
            NSColor.black.withAlphaComponent(0.80).setFill()
            NSBezierPath(roundedRect: labelRect, xRadius: 6, yRadius: 6).fill()
            label.draw(at: CGPoint(x: x + 9, y: y + 5))
        }
        if let magnifier, let context = NSGraphicsContext.current?.cgContext {
            bitmap.magnify(magnifier, in: context)
        }
    }
}
