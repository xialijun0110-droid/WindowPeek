import AppKit
import SwiftUI

// 窗口与内容共用同一条时间轴。反向时以当前画面为起点，不回到上一段的端点。
struct IslandPose: Equatable {
    var size: CGSize
    var open: CGFloat

    var radius: CGFloat { 15 + 8 * open }
    var opacity: CGFloat {
        let t = min(1, max(0, (open - 0.42) / 0.58))
        return t * t * (3 - 2 * t)
    }

    func towards(_ target: Self, progress: Double) -> Self {
        if progress >= 1 { return target }
        let t = CGFloat(max(0, progress))
        let u = t * t * (3 - 2 * t)
        func blend(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * u }
        return Self(size: CGSize(width: blend(size.width, target.size.width),
                                 height: blend(size.height, target.size.height)),
                    open: blend(open, target.open))
    }
}

@MainActor final class IslandFrame: NSView {
    override var isFlipped: Bool { true }
    private let island: TaskIsland
    private let cap: NSHostingView<IslandHeader>
    private let bodyHost: NSHostingView<IslandBody>
    private var tracking: NSTrackingArea?
    private var link: CADisplayLink?
    private var start = 0.0
    private var duration = 0.0
    private var from: IslandPose
    private var pose: IslandPose
    private var goal: IslandPose
    private var anchor: IslandGeometry
    private var hideAtEnd = false
    private var scale: CGFloat = 2

    init(island: TaskIsland, compact: CGRect) {
        self.island = island
        self.anchor = island.geometry
        cap = NSHostingView(rootView: IslandHeader(island: island))
        bodyHost = NSHostingView(rootView: IslandBody(island: island))
        pose = IslandPose(size: compact.size, open: 0)
        from = pose
        goal = pose
        super.init(frame: CGRect(origin: .zero, size: compact.size))
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.masksToBounds = true
        layer?.cornerCurve = .continuous
        cap.sizingOptions = []
        bodyHost.sizingOptions = []
        cap.safeAreaRegions = []
        bodyHost.safeAreaRegions = []
        bodyHost.isHidden = true
        addSubview(bodyHost)
        addSubview(cap)
    }

    required init?(coder: NSCoder) { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if tracking == nil {
            let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                      owner: self, userInfo: nil)
            addTrackingArea(area)
            tracking = area
        }
    }

    override func mouseEntered(with event: NSEvent) { island.pointer(true) }
    override func mouseExited(with event: NSEvent) { island.pointer(false) }

    func stop() {
        link?.invalidate()
        link = nil
    }

    func move(on screen: NSScreen, expanded: Bool, count: Int, hide: Bool) {
        guard let window else { return }
        let layout = island.geometry
        let target = layout.rect(expanded: expanded, available: screen.frame.size, count: count)
        let next = IslandPose(size: target.size, open: expanded ? 1 : 0)
        hideAtEnd = hide
        let relocate = layout != anchor || screen.backingScaleFactor != scale
        anchor = layout
        scale = screen.backingScaleFactor
        if !window.isVisible || relocate {
            stop()
            pose = IslandPose(size: layout.rect(expanded: false, available: screen.frame.size).size, open: 0)
            apply()
        } else if next == goal && link != nil { return }

        // 面板伸缩时只裁剪最终宽度的内容，避免文字每帧重新换行。
        if expanded {
            if pose.open < 1 { bodyHost.setFrameSize(CGSize(width: target.width, height: target.height - layout.height)) }
            bodyHost.isHidden = false
        }
        goal = next
        stop()
        if next == pose || relocate || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            finish()
            return
        }
        from = pose
        let distance = abs(from.open - goal.open)
        duration = distance == 0 ? 0.19 : (expanded ? 0.29 : 0.235) * max(0.42, distance)
        start = CACurrentMediaTime()
        let driver = screen.displayLink(target: self, selector: #selector(step(_:)))
        driver.add(to: .main, forMode: .common)
        link = driver
    }

    @objc private func step(_ sender: CADisplayLink) {
        guard link === sender else { return }
        let fraction = (CACurrentMediaTime() - start) / duration
        if fraction >= 1 || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            finish()
        } else {
            pose = from.towards(goal, progress: fraction)
            apply()
        }
    }

    private func finish() {
        stop()
        pose = goal
        apply()
        if pose.open == 0 {
            bodyHost.isHidden = true
            if hideAtEnd { window?.orderOut(nil) }
        }
    }

    private func apply() {
        guard let window else { return }
        func pixel(_ value: CGFloat) -> CGFloat { (value * scale).rounded() / scale }
        let w = pixel(pose.size.width), h = pixel(pose.size.height)
        let frame = CGRect(x: pixel(anchor.center - w / 2), y: anchor.top - h, width: w, height: h)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if window.frame != frame { window.setFrame(frame, display: false) }
        layer?.cornerRadius = pose.radius
        layer?.maskedCorners = anchor.gap > 0 ? [.layerMinXMaxYCorner, .layerMaxXMaxYCorner] :
            [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        cap.frame = CGRect(x: 0, y: 0, width: w, height: anchor.height)
        if pose.open == 1 && !bodyHost.isHidden {
            bodyHost.setFrameSize(CGSize(width: w, height: h - anchor.height))
        }
        bodyHost.setFrameOrigin(CGPoint(x: pixel((w - bodyHost.frame.width) / 2),
                                        y: anchor.height + pixel((1 - pose.opacity) * 7)))
        bodyHost.alphaValue = pose.opacity
        CATransaction.commit()
    }
}
