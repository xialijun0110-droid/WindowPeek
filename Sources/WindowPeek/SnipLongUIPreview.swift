import AppKit
import SwiftUI

// 命令行 SDK 未内置 SwiftUIMacros，使用 macOS 14 支持的属性包装器。
private typealias LongState<Value> = SwiftUI.State<Value>

struct SnipLongPreview: View {
    @Environment(\.colorScheme) private var scheme
    let image: CGImage
    let thumbnail: CGImage?
    let pointsWide: CGFloat
    let size: CGSize
    let atLimit: Bool
    let action: (SnipLongUI.Action) -> Void
    var copying = false

    @LongState private var userZoom: CGFloat?
    @LongState private var navigation = LongNavigation()

    private var zoom: CGFloat {
        userZoom ?? min(0.8, (size.width - sidebarWidth - 35) / pointsWide)
    }

    private var sidebarWidth: CGFloat { min(195, size.width * 0.21) }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 14) {
                    Text("整图").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                    LongMap(thumbnail: thumbnail ?? image, navigation: navigation)
                }
                .padding(.horizontal, 20).padding(.vertical, 17)
                .frame(width: sidebarWidth)
                Divider()
                LongScroll(image: image, width: pointsWide * zoom, navigation: navigation)
                    .background(scheme == .dark ? Color(red: 0.23, green: 0.24, blue: 0.27)
                                             : Color(red: 0.91, green: 0.92, blue: 0.94))
            }
        }
        .frame(width: size.width, height: size.height)
        .background(scheme == .dark ? Color(red: 0.19, green: 0.20, blue: 0.22)
                                   : Color(red: 0.965, green: 0.969, blue: 0.976))
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(.primary.opacity(0.12)).allowsHitTesting(false) }
    }

    private var toolbar: some View {
        let compact = size.width < 590
        return HStack(spacing: compact ? 1 : 6) {
            Button("继续滚动", systemImage: "chevron.left") { action(.continueScrolling) }
                .fixedSize().disabled(atLimit || copying)
            if !compact { Divider().frame(height: 18).padding(.horizontal, 5) }
            HStack {
                if !compact { Text("长图预览").fontWeight(.semibold) }
                if size.width >= 760 {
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
            Button {
                action(.save)
            } label: {
                if compact {
                    Label("保存", systemImage: "square.and.arrow.down").labelStyle(.iconOnly)
                } else {
                    Label("保存", systemImage: "square.and.arrow.down")
                }
            }.keyboardShortcut("s").disabled(copying)
            Button(copying ? "复制中…" : "复制长图", systemImage: "square.on.square") { action(.copy) }
                .fixedSize().buttonStyle(LongButton(primary: true)).keyboardShortcut("c").disabled(copying)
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

private struct LongMap: View {
    let thumbnail: CGImage
    @ObservedObject var navigation: LongNavigation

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
        (scroll.documentView as? LongDocument)?.resize(width: width)
    }
}

private final class LongDocument: NSView {
    override var isFlipped: Bool { true }
    private let image: CGImage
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
            self.navigation.visible = self.visibleFraction
        }
    }

    private var visibleFraction: CGRect {
        guard !imageRect.isEmpty else { return .zero }
        let view = visibleRect.intersection(imageRect)
        guard !view.isEmpty else { return .zero }
        return CGRect(x: (view.minX - imageRect.minX) / imageRect.width, y: (view.minY - imageRect.minY) / imageRect.height,
                      width: view.width / imageRect.width, height: view.height / imageRect.height)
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
    }
}
