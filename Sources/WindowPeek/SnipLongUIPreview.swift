import AppKit
import SwiftUI

// 命令行 SDK 未内置 SwiftUIMacros，使用 macOS 14 支持的属性包装器。
private typealias LongState<Value> = SwiftUI.State<Value>

struct SnipLongPreview: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var editor: LongEditor
    private var image: CGImage { editor.image }
    let thumbnail: CGImage?
    let pointsWide: CGFloat
    let size: CGSize
    let atLimit: Bool
    let action: (SnipLongUI.Action) -> Void
    var copying = false

    @LongState private var userZoom: CGFloat?
    @LongState private var navigation = LongNavigation()

    private var zoom: CGFloat {
        userZoom ?? min(1, (size.width - sidebarWidth - 35) / max(1,pointsWide))
    }

    private var sidebarWidth: CGFloat { min(190, size.width * 0.21) }

    var body: some View {
        VStack(spacing: 0) {
            toolbar.disabled(editor.busy || editor.review != nil)
            Divider()
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 14) {
                    Text("整图").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                    LongMap(thumbnail: editor.undo.isEmpty ? (thumbnail ?? image) : image, navigation: navigation, editor: editor)
                }
                .padding(.horizontal, 20).padding(.vertical, 17)
                .frame(width: sidebarWidth)
                Divider()
                VStack(spacing:0) {
                    LongScroll(image: image, width: pointsWide * zoom, navigation: navigation, editor: editor)
                        .background(Color.panel(0xE8E9EC,0x393A3E))
                        .overlay { LongSelectionActions(editor:editor,navigation:navigation) }
                    Divider()
                    editingTools.frame(height:68).disabled(copying || editor.busy || editor.review != nil)
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .overlay {
            if let review = editor.review {
                SnipReviewView(model: review, back: { editor.review = nil }, apply: { masks, white in
                    editor.render { LongRender.redact($0, masks: masks, white: white) }
                })
            }
        }
        .background(Color.panel(0xF8F8FA,0x303136))
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(.primary.opacity(0.12)).allowsHitTesting(false) }
    }

    private var editingTools: some View {
        let compact = size.width - sidebarWidth < 720
        return HStack(spacing: compact ? 4 : 18) {
                ForEach([LongTool.crop, .cut], id: \.self) { tool in
                    Button(tool.rawValue, systemImage: tool.icon) { editor.tool = editor.tool == tool ? nil : tool }
                        .help(tool.rawValue)
                        .buttonStyle(LongButton(link:editor.tool == tool))
                        .background(editor.tool == tool ? Color.toolSelection : .clear,in:RoundedRectangle(cornerRadius:9))
                        .accessibilityAddTraits(editor.tool == tool ? .isSelected : [])
                }
                Menu("标注", systemImage: "pencil.tip") {
                    ForEach([LongTool.box, .arrow, .highlight], id: \.self) { tool in
                        Button(tool == .box ? "矩形" : tool.rawValue, systemImage: tool.icon) { editor.tool = tool }
                    }
                }.fixedSize().help("标注").background([LongTool.box,.arrow,.highlight].contains(editor.tool ?? .crop) ? Color.toolSelection : .clear,in:RoundedRectangle(cornerRadius:9))
                Button("智能打码", systemImage: "shield.lefthalf.filled") { editor.review = ReviewModel(image, mode: .redact) }.help("智能打码")
                Menu("分段导出", systemImage: "rectangle.split.2x1") {
                    ForEach([1080, 1600, 2400, 3200], id: \.self) { h in
                        Button("每段 " + String(h) + " px") { editor.export(h) }
                    }
                }.fixedSize()
                .disabled(!editor.selection.isEmpty).help("分段导出")
                Divider().frame(height: 22)
                Button("撤销", systemImage: "arrow.uturn.backward") { editor.restore(false) }
                    .labelStyle(.iconOnly).keyboardShortcut("z").disabled(editor.undo.isEmpty)
                Button("重做", systemImage: "arrow.uturn.forward") { editor.restore(true) }
                    .labelStyle(.iconOnly).keyboardShortcut("z", modifiers: [.command, .shift]).disabled(editor.redo.isEmpty)
                Menu {
                    Button("实际大小") { userZoom = 1 }
                    Button("适合宽度") { userZoom = (size.width-sidebarWidth-35)/max(1,pointsWide) }
                    Divider()
                    Button("取消当前操作") { editor.tool = nil }.disabled(editor.tool == nil)
                } label: { Image(systemName:"ellipsis.circle").frame(width:22,height:26) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("更多操作")
            }.buttonStyle(LongButton()).labelStyle(CompactLongLabel(compact:compact)).lineLimit(1)
    }

    private var toolbar: some View {
        let compact = size.width < 870
        return HStack(spacing: compact ? 1 : 6) {
            Button("继续滚动", systemImage: "chevron.left") { action(.continueScrolling) }
                .fixedSize().disabled(atLimit || copying || !editor.undo.isEmpty || !editor.selection.isEmpty)
                .help(editor.undo.isEmpty ? "继续采集" : "请先撤销编辑，再继续滚动")
            if !compact { Divider().frame(height: 18).padding(.horizontal, 5) }
            HStack {
                if !compact { Text("长图编辑").fontWeight(.semibold) }
                if size.width >= 975 {
                    LongSize(size: CGSize(width: image.width, height: image.height))
                }
                Spacer(minLength: 0)
            }
            .frame(minHeight: 26).overlay { LongDragHandle() }
            Button("缩小", systemImage: "minus") { userZoom = max(0.1, zoom - 0.1) }
                .labelStyle(.iconOnly).disabled(zoom <= 0.101)
            Text(zoom, format: .percent.precision(.fractionLength(0)))
                .font(.system(size: 12)).monospacedDigit().frame(width: 43)
            Button("放大", systemImage: "plus") { userZoom = min(3, zoom + 0.1) }
                .labelStyle(.iconOnly).disabled(zoom >= 2.999)
            if !compact { Divider().frame(height: 18).padding(.horizontal, 5) }
            Button("识别文字", systemImage: "text.viewfinder") { editor.review = ReviewModel(image, mode: .text) }
                .foregroundStyle(.blue).disabled(copying)
            if TransferStation.shared.enabled {
                Button("中转站", systemImage: "tray.full") { action(.transfer) }.disabled(copying || !editor.selection.isEmpty)
            }
            Button {
                action(.save)
            } label: {
                if compact {
                    Label("保存", systemImage: "square.and.arrow.down").labelStyle(.iconOnly)
                } else {
                    Label("保存", systemImage: "square.and.arrow.down")
                }
            }.keyboardShortcut("s").disabled(copying || !editor.selection.isEmpty)
            Button(copying ? "复制中…" : "复制长图", systemImage: "square.on.square") { action(.copy) }
                .fixedSize().buttonStyle(LongButton(primary: true)).keyboardShortcut("c").disabled(copying || !editor.selection.isEmpty)
            Button("关闭", systemImage: "xmark") { action(.cancel) }
                .labelStyle(.iconOnly).keyboardShortcut("w")
        }
        .lineLimit(1).font(.system(size: 13)).buttonStyle(LongButton())
        .padding(.horizontal, 14).frame(height: 54)
    }
}

/// 缩略图只观察归一化的可视区域，滚动时无需重新布局顶部工具栏和大图。
@MainActor
private final class LongNavigation: ObservableObject {
    @Published var visible = CGRect.zero
    weak var document: LongDocument?
}

private struct CompactLongLabel: LabelStyle {
    let compact: Bool
    func makeBody(configuration:Configuration) -> some View {
        if compact { Label(configuration).labelStyle(.iconOnly) }
        else { Label(configuration).labelStyle(.titleAndIcon) }
    }
}

// 将确认操作固定在图像视口中，拖动、滚动、缩放时跟随选区，不改变文档可用高度。
private struct LongSelectionActions: View {
    @ObservedObject var editor: LongEditor
    @ObservedObject var navigation: LongNavigation
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            if editor.busy {
                ProgressView().controlSize(.small).padding(12).background(Color.toolCard,in:Capsule())
                    .position(x:size.width/2,y:34)
            } else if let tool = editor.tool, !editor.selection.isEmpty {
                let area = navigation.document?.viewportArea(editor.selection) ?? .zero
                let x = min(size.width-120,max(120,area.maxX-120))
                let target = area.height >= 64 ? area.midY : (area.maxY+46 <= size.height ? area.maxY+32 : area.minY-32)
                let y = min(max(28,target),size.height-28)
                let pixels = editor.selection.applying(.init(scaleX:CGFloat(editor.image.width),y:CGFloat(editor.image.height))).integral
                HStack(spacing:10) {
                    Button("取消") { editor.tool = nil }
                    Divider().frame(height:16)
                    Button(tool == .cut ? "删除此段" : "应用" + tool.rawValue,systemImage:tool.icon) { editor.commit() }
                        .foregroundStyle(tool == .cut ? Color.panel(0xC32F30,0xFF8084) : .toolLink)
                        .disabled(tool == .cut && Int(pixels.height) >= editor.image.height)
                    Text("\(String(Int(pixels.height))) px").monospacedDigit().font(.callout).foregroundStyle(.secondary)
                }.font(.system(size:12,weight:.medium)).buttonStyle(SettingsPressStyle())
                    .fixedSize().padding(.horizontal,12).frame(height:40)
                    .background(Color.toolCard,in:RoundedRectangle(cornerRadius:13))
                    .overlay(RoundedRectangle(cornerRadius:13).stroke(Color.primary.opacity(0.14)).allowsHitTesting(false))
                    .shadow(color:.black.opacity(0.22),radius:6,y:2)
                    .position(x:x,y:y)
            }
            if !editor.message.isEmpty || (editor.tool != nil && editor.selection.isEmpty) {
                Text(editor.message.isEmpty ? "在长图上拖动框选要\(editor.tool?.rawValue ?? "")的区域" : editor.message)
                    .font(.callout).padding(.horizontal,12).frame(height:29).background(Color.toolCard,in:Capsule())
                    .position(x:size.width/2,y:size.height-26).allowsHitTesting(false)
            }
        }.animation(reduce ? nil : .easeOut(duration:0.12),value:editor.selection.isEmpty)
    }
}

private struct LongMap: View {
    let thumbnail: CGImage
    @ObservedObject var navigation: LongNavigation
    @ObservedObject var editor: LongEditor

    var body: some View {
        GeometryReader { _ in
            Image(decorative: thumbnail, scale: 1)
                .resizable().scaledToFit()
                .overlay {
                    GeometryReader { geo in
                        let size = geo.size
                        let visible = navigation.visible
                        Rectangle().fill(Color.blue.opacity(0.10))
                            .overlay { Rectangle().strokeBorder(Color.blue, lineWidth: 2) }
                            .frame(width: max(3, size.width * visible.width), height: max(3, size.height * visible.height))
                            .position(x: size.width * visible.midX, y: size.height * visible.midY)
                        if !editor.selection.isEmpty {
                            let r = editor.selection
                            Rectangle().fill(.red.opacity(0.2)).border(.red.opacity(0.7))
                                .frame(width: size.width*r.width, height: size.height*r.height)
                                .position(x: size.width*r.midX, y: size.height*r.midY)
                        }
                        Color.clear.contentShape(Rectangle())
                            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                                navigation.document?.center(on: CGPoint(x: drag.location.x / size.width,
                                                                       y: drag.location.y / size.height))
                            })
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .shadow(color: .black.opacity(0.15), radius: 3, y: 1)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }
}

private struct LongScroll: NSViewRepresentable {
    let image: CGImage
    let width: CGFloat
    let navigation: LongNavigation
    let editor: LongEditor

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.horizontalLineScroll = 20
        scroll.verticalLineScroll = 20
        let doc = LongDocument(image: image, navigation: navigation)
        doc.editor = editor
        scroll.documentView = doc
        navigation.document = doc
        doc.resize(width: width)
        let clip = scroll.contentView
        clip.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(doc, selector: #selector(LongDocument.updateViewport),
                                               name: NSView.frameDidChangeNotification, object: clip)
        clip.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(doc, selector: #selector(LongDocument.updateViewport),
                                               name: NSView.boundsDidChangeNotification, object: clip)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let document = scroll.documentView as? LongDocument else { return }
        if document.image !== image { document.replace(image) }
        document.resize(width: width)
        document.needsDisplay = true
    }
}

private final class LongDocument: NSView {
    override var isFlipped: Bool { true }
    fileprivate var image: CGImage
    weak var editor: LongEditor?
    private var start: CGPoint?
    func replace(_ new: CGImage) {
        image = new
        viewportSize = .zero
    }

    private func point(_ event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        return CGPoint(x: max(0, min(1, (p.x-imageRect.minX)/imageRect.width)),
                       y: max(0, min(1, (p.y-imageRect.minY)/imageRect.height)))
    }
    override func mouseDown(with event: NSEvent) {
        guard let editor, editor.tool != nil, !editor.busy else { return }
        let p = point(event)
        // 在红色上下边缘再次拖动，只调整这一端，保留已选的另一端。
        if editor.tool == .cut, !editor.selection.isEmpty {
            let area = editor.selection
            if abs(p.y-area.minY)*imageRect.height < 9 { start = CGPoint(x: 0, y: area.maxY); return }
            if abs(p.y-area.maxY)*imageRect.height < 9 { start = CGPoint(x: 0, y: area.minY); return }
        }
        start = p
        if let start { editor.origin = start }
        editor.selection = .zero
    }
    override func mouseDragged(with event: NSEvent) {
        guard let start, let editor, let tool = editor.tool, !editor.busy else { return }
        autoscroll(with: event)
        var rect = SnipGeometry.rect(from: start, to: point(event))
        if tool == .cut { rect.origin.x = 0; rect.size.width = 1 }
        editor.selection = rect
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) { start = nil }
    private let navigation: LongNavigation
    private var imageRect = CGRect.zero
    private var desiredWidth: CGFloat = 0
    private var viewportSize = CGSize.zero
    private var queued = false

    init(image: CGImage, navigation: LongNavigation) {
        self.image = image
        self.navigation = navigation
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    func resize(width: CGFloat) {
        desiredWidth = width
        updateViewport()
    }

    @objc func updateViewport() {
        guard let scroll = enclosingScrollView else { return }
        let size = scroll.contentSize
        guard size.width > 0, size.height > 0, desiredWidth > 0 else { return }
        if desiredWidth != imageRect.width || size != viewportSize {
            let position = visibleFraction
            let initial = imageRect.isEmpty
            viewportSize = size
            let height = desiredWidth * CGFloat(image.height) / CGFloat(image.width)
            let extent = CGSize(width: max(size.width, ceil(desiredWidth) + 34),
                                height: max(size.height, ceil(height) + 34))
            imageRect = CGRect(x: floor((extent.width - desiredWidth) / 2), y: floor((extent.height - height) / 2),
                               width: desiredWidth, height: height)
            setFrameSize(extent)
            center(on: initial ? CGPoint(x: 0.5, y: 0) : CGPoint(x: position.midX, y: position.midY))
            needsDisplay = true
        }

        // 合并同一轮的滚轮通知，避免在 SwiftUI 更新视图的过程中同步发布状态。
        guard !queued else { return }
        queued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.queued = false
            let visible = self.visibleFraction
            if self.navigation.visible != visible { self.navigation.visible = visible }
        }
    }

    private var visibleFraction: CGRect {
        guard !imageRect.isEmpty else { return .zero }
        let view = visibleRect.intersection(imageRect)
        guard !view.isEmpty else { return .zero }
        return CGRect(x: (view.minX - imageRect.minX) / imageRect.width, y: (view.minY - imageRect.minY) / imageRect.height,
                      width: view.width / imageRect.width, height: view.height / imageRect.height)
    }

    func viewportArea(_ rect:CGRect) -> CGRect {
        rect.applying(.init(scaleX:imageRect.width,y:imageRect.height))
            .offsetBy(dx:imageRect.minX-visibleRect.minX,dy:imageRect.minY-visibleRect.minY)
    }

    func center(on point: CGPoint) {
        let x = imageRect.minX + imageRect.width * point.x - viewportSize.width / 2
        let y = imageRect.minY + imageRect.height * point.y - viewportSize.height / 2
        scroll(CGPoint(x: max(0, min(x, bounds.width - viewportSize.width)),
                       y: max(0, min(y, bounds.height - viewportSize.height))))
    }

    override func draw(_ dirtyRect: NSRect) {
        // 只裁切当前脏区的原始像素。放大长图也不产生一整张高倍位图。
        let dirty = imageRect.intersection(dirtyRect)
        guard !dirty.isEmpty, let context = NSGraphicsContext.current?.cgContext else { return }
        let scale = CGFloat(image.width) / imageRect.width
        let pixels = dirty.offsetBy(dx: -imageRect.minX, dy: -imageRect.minY)
            .applying(CGAffineTransform(scaleX: scale, y: scale)).integral
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let part = image.cropping(to: pixels) else { return }
        context.saveGState()
        context.translateBy(x: imageRect.minX, y: imageRect.minY + pixels.maxY / scale)
        context.scaleBy(x: 1 / scale, y: -1 / scale)
        context.draw(part, in: CGRect(origin: CGPoint(x: pixels.minX, y: 0), size: pixels.size))
        context.restoreGState()
        if let editor, !editor.selection.isEmpty {
            let area = editor.selection.applying(.init(scaleX: imageRect.width, y: imageRect.height))
                .offsetBy(dx: imageRect.minX, dy: imageRect.minY)
            let tint: NSColor = editor.tool == .crop ? .systemBlue : .systemRed
            tint.withAlphaComponent(0.13).setFill()
            area.fill()
            tint.setStroke()
            NSBezierPath(rect: area).stroke()
            if editor.tool == .cut {
                tint.setFill()
                for y in [area.minY,area.maxY] {
                    let handle = CGRect(x:area.midX-20,y:y-3,width:40,height:6)
                    let path = NSBezierPath(roundedRect:handle,xRadius:3,yRadius:3)
                    path.fill()
                    NSColor.white.setStroke(); path.stroke()
                    NSBezierPath.strokeLine(from:CGPoint(x:area.midX-9,y:y),to:CGPoint(x:area.midX+9,y:y))
                }
            }
        }
    }
}
