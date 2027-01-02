import AppKit
import SwiftUI

// 仅在设置窗口内平滑普通鼠标滚轮，触控板和精细滚轮仍走系统的惯性滚动。
class SettingsWindow: NSWindow {
    private weak var scrolling: NSScrollView?
    private var motion = WheelMotion()
    private var wheelLink: CADisplayLink?
    private var lastInput: CFTimeInterval = 0

    // 滚轮惯性、鼠标按压以及开关回弹期间，主线程优先处理正在操作的页面。
    func canPreparePage(priority: Bool) -> Bool {
        guard wheelLink == nil, NSEvent.pressedMouseButtons == 0 else { return false }
        // 连点时只准备高频页和悬停目标，其他页等待操作停下来。
        return CACurrentMediaTime() - lastInput > (priority ? 0.10 : 0.36)
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .scrollWheel:
            lastInput = CACurrentMediaTime()
            if handleWheel(event) { return }
            stopWheel()
        case .leftMouseDown, .rightMouseDown, .keyDown:
            lastInput = CACurrentMediaTime()
            stopWheel()
        case .leftMouseUp, .rightMouseUp:
            lastInput = CACurrentMediaTime()
        default:
            break
        }
        super.sendEvent(event)
    }

    override func close() {
        stopWheel()
        super.close()
    }

    private func handleWheel(_ event: NSEvent) -> Bool {
        guard !event.hasPreciseScrollingDeltas, event.phase.isEmpty, event.momentumPhase.isEmpty,
              event.scrollingDeltaX == 0, event.scrollingDeltaY != 0,
              event.modifierFlags.intersection([.shift, .command, .control, .option]).isEmpty,
              let hit = contentView?.hitTest(event.locationInWindow),
              let scroll = (hit as? NSScrollView) ?? hit.enclosingScrollView,
              let scroller = scroll.verticalScroller as? SettingsScroller, !scroller.reduceMotion,
              let document = scroll.documentView else { return false }

        let clip = scroll.contentView
        let limit = document.frame.height - clip.bounds.height
        let y = clip.bounds.minY
        guard limit > 0, y >= 0, y <= limit else { return false }
        if scrolling !== scroll { stopWheel() }
        let distance = -event.scrollingDeltaY * scroll.verticalLineScroll
        motion.push(distance, from: y, limit: limit, now: CACurrentMediaTime())
        guard motion.target != nil else { return false }
        if motion.target == y { stopWheel(); return true }
        if wheelLink == nil {
            scrolling = scroll
            let link = displayLink(target: self, selector: #selector(scrollFrame(_:)))
            wheelLink = link
            link.add(to: .main, forMode: .common)
        }
        return true
    }

    @objc private func scrollFrame(_ link: CADisplayLink) {
        guard let scroll = scrolling, scroll.window === self, !scroll.isHiddenOrHasHiddenAncestor,
              let scroller = scroll.verticalScroller as? SettingsScroller, !scroller.reduceMotion,
              !inLiveResize else { stopWheel(); return }
        let clip = scroll.contentView
        var bounds = clip.bounds
        bounds.origin.y = motion.tick(from: bounds.minY, now: CACurrentMediaTime())
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        scroll.reflectScrolledClipView(clip)
        if motion.target == nil { stopWheel() }
    }

    private func stopWheel() {
        guard motion.target != nil || wheelLink != nil else { return }
        wheelLink?.invalidate()
        wheelLink = nil
        scrolling = nil
        motion = WheelMotion()
    }
}

// 侧栏、页头、表单共用窗口尺寸，避免页头高度变化反过来触发正文切换。
struct SettingsLayout: Equatable {
    static let sideInset: CGFloat = 24
    static let topInset: CGFloat = 6
    static let bottomInset: CGFloat = 13
    // 以两个原型的尺寸为端点。中间尺寸按比例分配空间，避免临界高度整页换挡。
    let expansion: CGFloat
    let inset: CGFloat
    let searchWidth: CGFloat

    init(size: CGSize) {
        expansion = min(1, max(0, (size.height - 496) / (618 - 496)))
        let horizontal = min(1, max(0, (size.width - 682) / (832 - 682)))
        inset = 18 + (Self.sideInset - 18) * horizontal
        searchWidth = 154 + 22 * horizontal
    }

    func scaled(_ small: CGFloat, _ regular: CGFloat) -> CGFloat {
        small + (regular - small) * expansion
    }

    var usesTriggerMenu: Bool { expansion < 0.5 }
    var headerHeight: CGFloat { scaled(49, 55) }
    var tabsHeight: CGFloat { scaled(28, 30) }
    var tabsInset: CGFloat { scaled(12, 18) }
    func topHeight(grouped: Bool) -> CGFloat {
        headerHeight + (grouped ? tabsHeight + tabsInset : 0)
    }

    static func sidebarWidth(for width: CGFloat) -> CGFloat {
        min(173, max(155, 155 + (width - 682) * 0.12))
    }
}

struct SettingsScrollView<Content: View>: View {
    let inset: CGFloat
    @ViewBuilder let content: () -> Content

    var body: some View {
        // 以滚动区外侧宽度排版，常显滚动条占用右边距，不压缩表单。
        GeometryReader { viewport in
            ScrollView {
                content()
                    .frame(width: max(0, viewport.size.width - 2 * inset))
                    .padding(.leading, inset)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(ScrollAnchor().frame(width: 0, height: 0))
            }
        }
    }

    private struct ScrollAnchor: NSViewRepresentable {
        final class Anchor: NSView {
            let scroller = SettingsScroller(frame: NSRect(x: 0, y: 0, width: 0, height: 1))

            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                guard window != nil, let scroll = enclosingScrollView,
                      !(scroll.verticalScroller is SettingsScroller) else { return }
                scroll.verticalScroller = scroller
            }
        }

        func makeNSView(context: Context) -> Anchor { Anchor() }

        func updateNSView(_ view: Anchor, context: Context) {
            view.scroller.reduceMotion = context.environment.accessibilityReduceMotion
            view.scroller.highContrast = context.environment.colorSchemeContrast == .increased
        }
    }
}

private final class SettingsScroller: NSScroller {
    private static let maxKnobLength: CGFloat = 56
    private static let knobWidth: CGFloat = 4
    var reduceMotion = false
    var highContrast = false

    override class var isCompatibleWithOverlayScrollers: Bool { true }

    // 只缩短滑块，保留原生滚动比例和命中宽度，位置始终由正文决定。
    override func rect(for part: NSScroller.Part) -> NSRect {
        var rect = super.rect(for: part)
        guard part == .knob, rect.height > Self.maxKnobLength else { return rect }
        rect.origin.y += (rect.height - Self.maxKnobLength) * CGFloat(doubleValue)
        rect.size.height = Self.maxKnobLength
        return rect
    }

    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}

    override func drawKnob() {
        let knob = rect(for: .knob)
        guard !knob.isEmpty else { return }
        let radius = Self.knobWidth / 2
        let frame = NSRect(x: knob.midX - radius, y: knob.minY, width: Self.knobWidth, height: knob.height)
        NSColor.labelColor.withAlphaComponent(highContrast || hitPart == .knob ? 0.62 : 0.29).setFill()
        NSBezierPath(roundedRect: frame, xRadius: radius, yRadius: radius).fill()
    }
}
