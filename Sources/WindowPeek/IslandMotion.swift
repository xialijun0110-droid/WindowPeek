import AppKit
import SwiftUI

// 裁剪区域和内容共用同一条时间轴。反向时以当前画面为起点，不回到上一段的端点。
struct IslandPose: Equatable {
    var size: CGSize
    var open: CGFloat

    var radius: CGFloat { 15 + 8 * open }
    var opacity: CGFloat {
        let t = min(1, max(0, (open - 0.42) / 0.58))
        return t * t * (3 - 2 * t)
    }

    // 指针可以先移向即将出现的任务行。反向收起时，只有仍看得见的区域能触发展开。
    func hoverSize(towards target: Self) -> CGSize {
        target.open > open ? target.size : size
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
    private let clip = CALayer()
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
        clip.backgroundColor = NSColor.black.cgColor
        clip.anchorPoint = CGPoint(x: 0.5, y: 0)
        clip.cornerCurve = .continuous
        layer?.mask = clip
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

    override func mouseEntered(with event: NSEvent) { trackPointer() }
    override func mouseExited(with event: NSEvent) { trackPointer() }

    private func trackPointer() {
        guard let window, window.isVisible else { return }
        let point = NSEvent.mouseLocation
        let animating = link != nil
        if animating {
            // 画布中尚未显现的部分不能挡住下面的应用。
            let transparent = !anchor.contains(point, size: pose.size)
            if window.ignoresMouseEvents != transparent { window.ignoresMouseEvents = transparent }
        }
        let region = animating ? pose.hoverSize(towards: goal) : pose.size
        island.pointer(anchor.contains(point, size: region), animating: animating)
    }

    func stop() {
        link?.invalidate()
        link = nil
        if window?.ignoresMouseEvents == true { window?.ignoresMouseEvents = false }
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
        } else if next == goal && (link != nil || next == pose) {
            if hide && link == nil { orderOut() }
            return
        }
        goal = next
        stop()
        if next == pose || relocate || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            finish()
            return
        }

        // 只在动画边界调整窗口和 SwiftUI 布局。中途反向时保留已有画布。
        let canvas = CGSize(width: max(window.frame.width, next.size.width),
                            height: max(window.frame.height, next.size.height))
        prepare(canvas)
        from = pose
        let distance = abs(from.open - goal.open)
        duration = distance == 0 ? 0.19 : (expanded ? 0.245 : 0.195) * max(0.42, distance)
        start = 0
        let driver = screen.displayLink(target: self, selector: #selector(step(_:)))
        let rate = Float(screen.maximumFramesPerSecond)
        if rate > 60 {
            driver.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: rate, preferred: rate)
        }
        driver.add(to: .main, forMode: .common)
        link = driver
        trackPointer()
    }

    @objc private func step(_ sender: CADisplayLink) {
        guard link === sender else { return }
        // 首次布局或切换外观较慢时，从首帧开始计时，避免直接跳过动画前半段。
        if start == 0 { start = sender.timestamp }
        let fraction = (sender.targetTimestamp - start) / duration
        if fraction >= 1 || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            finish()
        } else {
            pose = from.towards(goal, progress: fraction)
            apply()
            trackPointer()
        }
    }

    private func finish() {
        stop()
        pose = goal
        prepare(goal.size)
        if pose.open == 0 {
            bodyHost.isHidden = true
            if hideAtEnd { orderOut() }
        }
        trackPointer()
    }

    private func orderOut() {
        window?.orderOut(nil)
        island.pointer(false)
    }

    private func pixel(_ value: CGFloat) -> CGFloat { (value * scale).rounded() / scale }

    private func prepare(_ size: CGSize) {
        guard let window else { return }
        let frame = CGRect(x: pixel(anchor.center - size.width / 2), y: anchor.top - size.height,
                           width: size.width, height: size.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if window.frame != frame { window.setFrame(frame, display: false) }
        clip.maskedCorners = anchor.gap > 0 ? [.layerMinXMaxYCorner, .layerMaxXMaxYCorner] :
            [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        clip.position = CGPoint(x: size.width / 2, y: 0)
        cap.frame = CGRect(x: 0, y: 0, width: size.width, height: anchor.height)
        if goal.open == 1 {
            let body = CGSize(width: goal.size.width, height: goal.size.height - anchor.height)
            if bodyHost.frame.size != body { bodyHost.setFrameSize(body) }
            bodyHost.isHidden = false
        }
        apply()
        CATransaction.commit()
    }

    private func apply() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        clip.bounds = CGRect(origin: .zero, size: pose.size)
        clip.cornerRadius = pose.radius
        let opacity = pose.opacity
        let origin = CGPoint(x: pixel((bounds.width - bodyHost.frame.width) / 2),
                             y: anchor.height + pixel((1 - opacity) * 7))
        if bodyHost.frame.origin != origin { bodyHost.setFrameOrigin(origin) }
        if bodyHost.alphaValue != opacity { bodyHost.alphaValue = opacity }
        CATransaction.commit()
    }
}
