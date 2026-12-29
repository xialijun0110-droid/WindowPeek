import AppKit
import Carbon
import SwiftUI

@MainActor
final class SnipOCRView: NSView {
    private let geometry: SnipGeometry
    private let selection: CGRect
    private let onBack: () -> Void
    private let onCopied: () -> Void
    private var task: Task<Void, Never>?
    private var document = SnipOCRDocument()
    private var anchor: Int?
    private var picked = NSRange(location: 0, length: 0)
    private var bar: NSView?
    private var panel: NSView?
    private let model = OCRModel()

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(bitmap: SnipBitmap, selection: CGRect, marks: [SnipMark], onBack: @escaping () -> Void,
         onCopied: @escaping () -> Void) {
        geometry = bitmap.geometry
        self.selection = selection
        self.onBack = onBack
        self.onCopied = onCopied
        super.init(frame: geometry.bounds)
        wantsLayer = true
        model.action = { [weak self] in self?.perform($0) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .cursorUpdate,
                                                               .mouseMoved], owner: self))
        showBar()
        task = Task { [weak self] in
            do {
                try Task.checkCancellation()
                let image = try SnipOCR.source(bitmap: bitmap, selection: selection, marks: marks)
                let document = try await SnipOCR.recognize(image: image, selection: selection)
                try Task.checkCancellation()
                self?.finish(document)
            } catch {
                if !Task.isCancelled { self?.finish(nil) }
            }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    func cancel() {
        task?.cancel()
        task = nil
    }

    private func finish(_ result: SnipOCRDocument?) {
        task = nil
        guard let result, !result.text.isEmpty else {
            bar?.removeFromSuperview()
            bar = nil
            showPanel(OCRNotice(failed: result == nil, back: onBack), height: 188)
            return
        }
        document = result
        model.original = result.text
        model.editing = result.text
        model.busy = false
        window?.invalidateCursorRects(for: self)
    }

    private func showBar() {
        let natural = CGSize(width: 372, height: 44)
        let frame = geometry.toolbarFrame(for: selection, natural: natural)
        let bar = NSView(frame: frame)
        bar.bounds.size = natural
        bar.addSubview(SnipToolbar.backdrop(frame: bar.bounds, radius: 14))
        let buttons = OCRHost(rootView: OCRBar(model: model))
        buttons.frame = bar.bounds
        bar.addSubview(buttons)
        addSubview(bar)
        self.bar = bar
    }

    // 先尝试选区左右两侧，再利用上下空间；全屏框选时也给工具栏留出操作空间。
    static func panelFrame(for rect: CGRect, in bounds: CGRect, bar: CGRect?, height: CGFloat) -> CGRect {
        let area = bounds.insetBy(dx: 10, dy: 10)
        let width = min(322, area.width)
        let height = min(height, area.height)
        let x = min(area.maxX - width, max(area.minX, rect.maxX - width))
        let y = min(area.maxY - height, max(area.minY, rect.maxY - height))
        let candidates = [
            CGRect(x: rect.maxX + 22, y: y, width: width, height: height),
            CGRect(x: rect.minX - width - 22, y: y, width: width, height: height),
            CGRect(x: x, y: rect.minY - height - 8, width: width, height: height),
            CGRect(x: x, y: rect.maxY + 8, width: width, height: height)
        ]
        if let fit = candidates.first(where: { area.contains($0) && bar?.intersects($0) != true }) { return fit }
        var frame = CGRect(x: area.maxX - width, y: y, width: width, height: height)
        if let bar, frame.intersects(bar) {
            if bar.minX - area.minX >= width + 8 {
                frame.origin.x = area.minX
            } else {
                let top = area.maxY - bar.maxY > bar.minY - area.minY
                frame.size.height = min(height, (top ? area.maxY - bar.maxY : bar.minY - area.minY) - 8)
                frame.origin.y = top ? area.maxY - frame.height : area.minY
            }
        }
        return frame
    }

    private func showPanel<Content: View>(_ content: Content, height: CGFloat) {
        let host = OCRHost(rootView: content)
        host.sizingOptions = []
        host.frame = Self.panelFrame(for: selection, in: bounds, bar: bar?.frame, height: height)
        addSubview(host)
        panel = host
    }

    private func perform(_ action: OCRModel.Action) {
        switch action {
        case .back:
            onBack()
        case .all:
            window?.makeFirstResponder(self)
            select(first: 0, last: document.text.utf16.count)
        case .edit:
            if model.open {
                window?.makeFirstResponder(self)
                panel?.removeFromSuperview()
                panel = nil
            } else {
                showPanel(OCRProof(model: model), height: 420)
            }
            model.open.toggle()
        case .copy:
            let raw = document.text as NSString
            copyText(picked.length == 0 ? document.text : raw.substring(with: picked))
        case .full:
            copyText(model.editing)
        }
    }

    private func copyText(_ text: String) {
        guard !text.isEmpty else { NSSound.beep(); return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        if pasteboard.setString(text, forType: .string) { onCopied() }
        else { model.copyFailed = true }
    }

    private func select(first: Int, last: Int) {
        let range = NSRange(location: min(first, last), length: abs(first - last))
        guard range != picked else { return }
        let previous = picked
        picked = range
        for line in document.lines where line.highlight(previous) != nil || line.highlight(range) != nil {
            setNeedsDisplay(line.rect.insetBy(dx: -2, dy: -2))
        }
        model.picked = range
        if model.copyFailed { model.copyFailed = false }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard picked.length > 0 else { return }
        selection.clip()
        NSColor.selectedTextBackgroundColor.withAlphaComponent(0.52).setFill()
        for line in document.lines where dirtyRect.intersects(line.rect) {
            guard let rect = line.highlight(picked) else { continue }
            NSBezierPath(roundedRect: rect.insetBy(dx: -1, dy: -1), xRadius: 3, yRadius: 3).fill()
        }
    }

    private func inImage(_ point: CGPoint) -> Bool {
        !document.lines.isEmpty && selection.contains(point) && bar?.frame.contains(point) != true
            && panel?.frame.contains(point) != true
    }

    override func cursorUpdate(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let editor = model.editor, editor.bounds.contains(editor.convert(event.locationInWindow, from: nil)) {
            NSCursor.iBeam.set()
        } else {
            (inImage(point) ? NSCursor.iBeam : NSCursor.arrow).set()
        }
    }
    override func mouseMoved(with event: NSEvent) { cursorUpdate(with: event) }
    override func mouseDown(with event: NSEvent) {
        anchor = nil
        let point = convert(event.locationInWindow, from: nil)
        guard inImage(point), let line = document.line(at: point) else { return }
        window?.makeFirstResponder(self)
        if event.clickCount > 1 {
            select(first: line.start, last: line.end)
        } else {
            let index = line.index(at: point.x)
            anchor = index
            select(first: index, last: index)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let anchor, let line = document.line(at: point) else { return }
        select(first: anchor, last: line.index(at: point.x))
    }
    override func mouseUp(with event: NSEvent) { anchor = nil }
    override func rightMouseDown(with event: NSEvent) { onBack() }

    func handleKey(_ event: NSEvent) -> Bool {
        let key = Int(event.keyCode)
        let editor = window?.firstResponder as? NSTextView
        if editor?.hasMarkedText() == true { return false }
        if key == kVK_Escape {
            perform(model.open ? .edit : .back)
            return true
        }
        let command = event.modifierFlags.contains(.command)
        if let editor {
            guard command else { return false }
            // 菜单栏应用没有标准编辑菜单，显式将编辑快捷键交还给文本框。
            switch key {
            case kVK_ANSI_A: editor.selectAll(nil)
            case kVK_ANSI_C: editor.copy(nil)
            case kVK_ANSI_V: editor.paste(nil)
            case kVK_ANSI_X: editor.cut(nil)
            case kVK_ANSI_Z:
                if event.modifierFlags.contains(.shift) { editor.undoManager?.redo() }
                else { editor.undoManager?.undo() }
            default: return false
            }
            return true
        }
        guard !document.lines.isEmpty else { return false }
        if command, key == kVK_ANSI_A { perform(.all); return true }
        if (command && key == kVK_ANSI_C) || key == kVK_Return || key == kVK_ANSI_KeypadEnter {
            perform(.copy)
            return true
        }
        return false
    }
}

private final class OCRHost<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
private final class OCRModel: ObservableObject {
    enum Action { case back, all, edit, copy, full }
    var action: (Action) -> Void = { _ in }
    var original = ""
    weak var editor: NSTextView?
    @Published var picked = NSRange(location: 0, length: 0)
    @Published var editing = ""
    @Published var busy = true
    @Published var waitingForVision = false
    @Published var open = false
    @Published var copyFailed = false
    @Published var joined = false
    private var draft = SnipOCRDraft()

    func setJoined(_ newValue: Bool) {
        guard joined != newValue else { return }
        joined = newValue
        editing = joined ? draft.join(editing) : draft.split(editing)
    }
}

private struct OCRBar: View {
    @ObservedObject var model: OCRModel

    var body: some View {
        HStack(spacing: 4) {
            Button { model.action(.back) } label: { Label("返回选区", systemImage: "chevron.left") }
            Divider().frame(height: 18)
            if model.busy {
                Spacer()
                ProgressView().controlSize(.small)
                Text(model.waitingForVision ? "正在识别，首次使用可能较慢…" : "正在识别文字…")
                    .foregroundStyle(.secondary)
                    .task {
                        try? await Task.sleep(for: .seconds(2))
                        if !Task.isCancelled, model.busy { model.waitingForVision = true }
                    }
                Spacer()
            } else {
                Button("全选") { model.action(.all) }
                Button { model.action(.edit) } label: {
                    Label(model.open ? "收起校对" : "校对文字", systemImage: "square.and.pencil")
                }
                .background(model.open ? Color.primary.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 7))
                Divider().frame(height: 18)
                Button { model.action(.copy) } label: {
                    Label(model.copyFailed ? "复制失败" : (model.picked.length == 0 ? "复制原文" : "复制所选"),
                          systemImage: "doc.on.doc")
                }
                .foregroundStyle(model.open ? Color.accentColor : .white)
                .background(model.open ? .clear : Color.accentColor, in: RoundedRectangle(cornerRadius: 7))
            }
        }
        .buttonStyle(OCRButton())
        .font(.system(size: 13, weight: .medium))
        .lineLimit(1)
        .padding(6)
        .frame(width: 372, height: 44)
    }
}

private struct OCRButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 9).frame(height: 30)
            .contentShape(Rectangle())
            .background(Color.primary.opacity(configuration.isPressed ? 0.15 : 0),
                        in: RoundedRectangle(cornerRadius: 7))
    }
}

private struct OCRProof: View {
    @ObservedObject var model: OCRModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "text.viewfinder").font(.system(size: 18)).foregroundStyle(.tint)
                Text("校对文字").font(.system(size: 15, weight: .semibold))
                Spacer()
                Text("\(model.editing.lazy.filter { !$0.isWhitespace }.count) 字")
                    .monospacedDigit().foregroundStyle(.secondary)
                Button { model.action(.edit) } label: { Image(systemName: "xmark") }
                    .buttonStyle(OCRButton()).help("收起校对").accessibilityLabel("收起校对")
            }
            .frame(height: 48).padding(.leading, 16).padding(.trailing, 8)
            Divider()
            HStack {
                Picker("换行方式", selection: Binding(get: { model.joined }, set: model.setJoined)) {
                    Text("保留换行").tag(false)
                    Text("合并断行").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 180)
                Spacer()
                Button {
                    model.joined = false
                    model.editing = model.original
                } label: { Image(systemName: "arrow.uturn.backward") }
                .buttonStyle(OCRButton()).foregroundStyle(.tint).help("恢复识别原文").accessibilityLabel("恢复识别原文")
            }
            .frame(height: 46).padding(.horizontal, 14)
            OCRText(model: model).padding(.horizontal, 10).padding(.bottom, 10)
            Divider()
            HStack {
                let empty = model.editing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                Label("可直接编辑", systemImage: "square.and.pencil").foregroundStyle(.secondary).font(.callout)
                Spacer()
                Button { model.action(.full) } label: {
                    Label("复制全文", systemImage: "doc.on.doc").padding(.horizontal, 4)
                }
                .buttonStyle(OCRButton()).foregroundStyle(.white)
                .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 8))
                .disabled(empty).opacity(empty ? 0.45 : 1)
            }
            .frame(height: 52).padding(.horizontal, 14)
        }
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.quaternary))
    }
}

private struct OCRText: NSViewRepresentable {
    @ObservedObject var model: OCRModel

    func makeCoordinator() -> Coordinator { Coordinator(model) }

    final class Coordinator: NSObject, NSTextViewDelegate {
        let model: OCRModel
        init(_ model: OCRModel) { self.model = model }
        func textDidChange(_ notification: Notification) {
            guard let text = notification.object as? NSTextView else { return }
            model.editing = text.string
        }
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        guard let text = scroll.documentView as? NSTextView else { return scroll }
        text.delegate = context.coordinator
        text.isRichText = false
        text.allowsUndo = true
        text.drawsBackground = false
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticTextReplacementEnabled = false
        text.isContinuousSpellCheckingEnabled = false
        text.font = .systemFont(ofSize: 14)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 5
        text.defaultParagraphStyle = paragraph
        text.textContainerInset = NSSize(width: 2, height: 2)
        text.setAccessibilityLabel("校对识别结果")
        model.editor = text
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let text = scroll.documentView as? NSTextView, !text.hasMarkedText() else { return }
        if text.string != model.editing {
            text.breakUndoCoalescing()
            text.undoManager?.removeAllActions(withTarget: text)
            text.string = model.editing
            text.setSelectedRange(NSRange(location: 0, length: 0))
            text.scrollToBeginningOfDocument(nil)
        }
        guard let manager = text.layoutManager else { return }
        let full = NSRange(location: 0, length: text.string.utf16.count)
        manager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: full)
        if model.picked.length > 0, model.picked != full, model.editing == model.original {
            manager.addTemporaryAttribute(.backgroundColor, value: NSColor.selectedTextBackgroundColor,
                                          forCharacterRange: model.picked)
            text.scrollRangeToVisible(model.picked)
        }
    }
}

private struct OCRNotice: View {
    let failed: Bool
    let back: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "text.viewfinder").font(.system(size: 27)).foregroundStyle(.tint)
            Text(failed ? "文字识别失败" : "没有识别到文字").font(.headline)
            Text(failed ? "请重新框选后再试。" : "试试放大原文，或缩小选区。").foregroundStyle(.secondary)
            Button("重新框选", action: back).controlSize(.large).padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.quaternary))
    }
}
