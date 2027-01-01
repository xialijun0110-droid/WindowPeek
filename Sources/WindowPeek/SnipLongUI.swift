import AppKit
import SwiftUI

/// 滚动期间保持原应用的键盘焦点。只有完成后的预览接收键盘事件。
@MainActor
final class SnipLongUI {
    enum Action { case cancel, pause, resume, realign, finish, continueScrolling, save, copy, transfer }
    enum State: Equatable {
        case starting, capturing, paused, unmatched, limit, processing

        var title: String {
            switch self {
            case .starting: return "准备中"
            case .capturing: return "正在拼接"
            case .paused: return "已暂停"
            case .unmatched: return "等待对齐"
            case .limit: return "已达上限"
            case .processing: return "正在生成"
            }
        }

        var busy: Bool { self == .starting || self == .processing }
    }

    private let screen: NSScreen
    private let rect: CGRect
    private let action: (Action) -> Void
    private var mask: LongPanel?
    private var controls: LongPanel?
    private var result: LongPanel?
    var onEdit: ((CGImage) -> Void)?
    private var state = State.starting
    private var atLimit = false
    private var preview: CGImage?
    private var pixelSize = CGSize.zero

    init(screen: NSScreen, rect: CGRect, action: @escaping (Action) -> Void) {
        self.screen = screen
        self.rect = rect
        self.action = action
    }

    func showCapture() {
        result?.close()
        result = nil
        if mask == nil {
            let panel = LongPanel(frame: screen.frame)
            panel.ignoresMouseEvents = true
            panel.hasShadow = false
            panel.contentView = LongHost(rootView: overlay)
            mask = panel
        }
        if controls == nil {
            let frame = Self.controlsFrame(around: rect, in: screen.visibleFrame)
            let panel = LongPanel(frame: frame)
            panel.contentView = LongHost(rootView: capture)
            controls = panel
        }
        mask?.orderFrontRegardless()
        controls?.orderFrontRegardless()
    }

    func update(state: State, preview: CGImage?, pixelSize: CGSize) {
        let redraw = (self.state == .unmatched) != (state == .unmatched)
        self.state = state
        if state != .processing { atLimit = state == .limit }
        if let preview { self.preview = preview }
        self.pixelSize = pixelSize
        // 更新局部缩略图时避免重绘全屏蒙层，也不重置用户拖动过的面板位置。
        if redraw { (mask?.contentView as? LongHost<LongMask>)?.rootView = overlay }
        (controls?.contentView as? LongHost<LongCapture>)?.rootView = capture
    }

    private var overlay: LongMask {
        let local = CGRect(x: rect.minX - screen.frame.minX, y: screen.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
        return LongMask(rect: local, warning: state == .unmatched)
    }

    private var capture: LongCapture {
        LongCapture(state: state, preview: preview, size: pixelSize, rect: rect, action: action)
    }

    func showResult(_ image: CGImage) {
        controls?.orderOut(nil)
        mask?.orderOut(nil)
        if result == nil {
            let area = screen.visibleFrame.insetBy(dx: 12, dy: 12)
            let size = CGSize(width: min(area.width, 1030), height: min(area.height, 670))
            let origin = CGPoint(x: (area.midX - size.width / 2).rounded(), y: (area.midY - size.height / 2).rounded())
            let panel = LongPanel(frame: CGRect(origin: origin, size: size), key: true)
            let editor = LongEditor(image)
            editor.onChange = onEdit
            panel.onCancel = { [weak self, weak editor] in
                if let editor, editor.review != nil { editor.review = nil }
                else if let editor, editor.tool != nil { editor.tool = nil }
                else { self?.action(.cancel) }
            }
            panel.contentView = LongHost(rootView: SnipLongPreview(
                editor: editor, thumbnail: preview, pointsWide: rect.width, size: size,
                atLimit: atLimit, action: action
            ))
            result = panel
        }
        result?.makeKeyAndOrderFront(nil)
    }

    func setCopying(_ busy: Bool) {
        (result?.contentView as? LongHost<SnipLongPreview>)?.rootView.copying = busy
    }

    func hideResultForSave() { result?.orderOut(nil) }

    func close() {
        for panel in [result, controls, mask] { panel?.close() }
        result = nil
        controls = nil
        mask = nil
        preview = nil
    }

    /// 优先并排，再利用选区上、下方的空白。满屏选区只叠放一个可拖动的操作条。
    static func controlsFrame(around rect: CGRect, in visible: CGRect) -> CGRect {
        let area = visible.insetBy(dx: 8, dy: 8)
        let right = area.maxX - rect.maxX
        let left = rect.minX - area.minX
        let sideSpace = max(left, right) - 6
        let width = min(area.width, sideSpace < 242 ? 284 : min(284, sideSpace))
        let height = min(420, area.height)
        let y = max(area.minY, min(area.maxY, rect.maxY) - height)
        if right >= width + 6 {
            return CGRect(x: min(area.maxX - width, rect.maxX + 22), y: y, width: width, height: height)
        }
        if left >= width + 6 {
            return CGRect(x: max(area.minX, rect.minX - width - 22), y: y, width: width, height: height)
        }
        let x = min(max(rect.maxX - width, area.minX), area.maxX - width)
        let above = area.maxY - rect.maxY
        let below = rect.minY - area.minY
        let space = max(above, below) - 8
        let h = min(height, space < 245 ? 148 : space)
        let top = min(area.maxY - h, rect.maxY + 8)
        let bottom = max(area.minY, rect.minY - h - 8)
        return CGRect(x: x, y: above >= below ? top : bottom, width: width, height: h)
    }
}

private final class LongPanel: NSPanel {
    private let key: Bool
    var onCancel: (() -> Void)?
    override var canBecomeKey: Bool { key }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
    override func performClose(_ sender: Any?) { onCancel?() }

    override func sendEvent(_ event: NSEvent) {
        if key, event.type == .keyDown, event.keyCode == 53 {
            onCancel?()
            return
        }
        super.sendEvent(event)
    }

    init(frame: CGRect, key: Bool = false) {
        self.key = key
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        level = .screenSaver
        isOpaque = false
        hasShadow = true
        backgroundColor = .clear
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }
}

private final class LongHost<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        sizingOptions = []
    }
}

private struct LongMask: View {
    let rect: CGRect
    let warning: Bool

    var body: some View {
        GeometryReader { geo in
            let bounds = CGRect(origin: .zero, size: geo.size)
            Path { path in
                path.addRect(bounds)
                path.addRect(rect)
            }.fill(Color.black.opacity(0.44), style: FillStyle(eoFill: true))
            Path(rect).stroke(warning ? Color.orange : Color.blue, lineWidth: 1.5)
            if rect.minY >= 34 || rect.maxY + 34 <= bounds.height {
                Label("滚动截图", systemImage: "rectangle.dashed")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9).frame(height: 25)
                    .background(.black.opacity(0.76), in: RoundedRectangle(cornerRadius: 6))
                    .position(x: min(rect.minX + 46, bounds.maxX - 47), y: rect.minY >= 34 ? rect.minY - 20 : rect.maxY + 20)
            }
        }
    }
}

private struct LongCapture: View {
    @Environment(\.colorScheme) private var scheme
    let state: SnipLongUI.State
    let preview: CGImage?
    let size: CGSize
    let rect: CGRect
    let action: (SnipLongUI.Action) -> Void

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    if state.busy {
                        ProgressView().controlSize(.small)
                    } else {
                        let color: Color = state == .capturing ? .green : .orange
                        Circle().fill(color).frame(width: 8, height: 8).background(color.opacity(0.15), in: Circle().inset(by: -3))
                    }
                    Text(state.title).fontWeight(.semibold)
                    Spacer(minLength: 4)
                    if size.width > 0 {
                        LongSize(size: size)
                    }
                }
                .padding(.horizontal, 14).frame(height: 46)
                .overlay { LongDragHandle() }
                Divider()
                if geo.size.height >= 245 || (state != .limit && state != .unmatched) {
                    ZStack {
                        (scheme == .dark ? Color(white: 0.23) : Color(red: 0.93, green: 0.94, blue: 0.96))
                        if let preview, size.height > 0 {
                            let fraction = min(1, (size.width / size.height) * (rect.height / rect.width))
                            let warning = state == .unmatched
                            let color: Color = warning ? .orange : .blue
                            Image(decorative: preview, scale: 1)
                                .resizable().scaledToFit()
                                .overlay {
                                    GeometryReader { image in
                                        Rectangle().fill(color.opacity(0.12))
                                            .overlay { Rectangle().strokeBorder(color, style: StrokeStyle(lineWidth: 1.6, dash: warning ? [4, 3] : [])) }
                                            .frame(height: max(3, image.size.height * fraction))
                                            .frame(maxHeight: .infinity, alignment: .bottom)
                                    }
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                                .shadow(color: .black.opacity(0.17), radius: 3, y: 1)
                                .padding(.vertical, geo.size.height < 245 ? 5 : warning ? 12 : 17).padding(.horizontal, 20)
                        }
                    }
                    Divider()
                }
                if state == .unmatched || state == .limit {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle")
                        Text(state == .limit ? "已达到长图上限，请完成截图。" : "滚动过快，已保留上一段。\n请向上滚动一点，重新对齐。")
                            .lineSpacing(3)
                    }
                    .font(.system(size: 12)).foregroundStyle(scheme == .dark ? Color.orange : Color.brown)
                    .padding(.horizontal, 14).frame(maxWidth: .infinity, maxHeight: geo.size.height < 245 ? 49 : 58, alignment: .leading)
                    .background(.orange.opacity(0.14))
                    Divider()
                }
                HStack(spacing: 7) {
                    Button("取消") { action(.cancel) }
                    Spacer()
                    if state == .unmatched {
                        Button("重新对齐", systemImage: "arrow.uturn.backward") { action(.realign) }.buttonStyle(LongButton(link: true))
                    } else if state != .limit {
                        let paused = state == .paused
                        Button(paused ? "继续" : "暂停", systemImage: paused ? "play.fill" : "pause.fill") {
                            action(paused ? .resume : .pause)
                        }
                        .buttonStyle(LongButton(quiet: true))
                        .disabled(state.busy)
                    }
                    Button("完成") { action(.finish) }
                        .buttonStyle(LongButton(primary: true))
                        .disabled(state.busy || preview == nil)
                }
                .padding(.horizontal, 12).frame(height: 51)
            }
            .font(.system(size: 13)).buttonStyle(LongButton())
            .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
            .background(scheme == .dark ? Color(red: 0.157, green: 0.165, blue: 0.188) : .white)
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(.primary.opacity(0.12)).allowsHitTesting(false) }
        }
    }
}

struct LongDragHandle: NSViewRepresentable {
    final class Handle: NSView {
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }
    func makeNSView(context: Context) -> Handle { Handle() }
    func updateNSView(_ view: Handle, context: Context) {}
}

struct LongSize: View {
    let size: CGSize
    var body: some View {
        Text("\(Int(size.width).formatted()) × \(Int(size.height).formatted()) px")
            .font(.system(size: 12)).monospacedDigit().foregroundStyle(.secondary)
            .minimumScaleFactor(0.85).lineLimit(1)
    }
}

struct LongButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    var primary = false
    var quiet = false
    var link = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 9).frame(minWidth: 30, minHeight: 30)
            .contentShape(Rectangle())
            .foregroundStyle(primary ? Color.white : link ? Color.blue : Color.primary)
            .background(primary ? Color.blue : Color.primary.opacity(quiet ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 7))
            .background(Color.primary.opacity(configuration.isPressed ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 7))
            .opacity(!enabled ? 0.4 : configuration.isPressed && primary ? 0.75 : 1)
    }
}
