import AppKit

final class WindowCard: NSView {
    let entry: WindowEntry
    private let icon: NSImage?
    private let number: Int
    private var downOnClose = false
    private var tracking: NSTrackingArea?
    private var hovering = false
    var onHover: (() -> Void)?
    var onPick: ((Bool) -> Void)?
    var preview: NSImage? { didSet { needsDisplay = true } }
    var selected = false {
        didSet {
            guard oldValue != selected else { return }
            needsDisplay = true
            guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
            // 仅做一次轻微缩放，布局与点击区域始终固定。
            let zoom = CABasicAnimation(keyPath: "transform.scale")
            zoom.fromValue = layer?.presentation()?.value(forKeyPath: "transform.scale") ?? (selected ? 1.0 : 1.025)
            zoom.toValue = selected ? 1.025 : 1.0
            zoom.duration = 0.14
            zoom.timingFunction = CAMediaTimingFunction(name: .easeOut)
            zoom.isRemovedOnCompletion = false
            zoom.fillMode = .forwards
            layer?.add(zoom, forKey: "zoom")
        }
    }
    override var isFlipped: Bool { true }

    init(entry: WindowEntry, number: Int, icon: NSImage?, frame: NSRect) {
        self.entry = entry
        self.number = number
        self.icon = icon
        super.init(frame: frame)
        wantsLayer = true
        toolTip = entry.name == entry.appName ? entry.appName : entry.appName + " · " + entry.name
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(toolTip)
    }

    required init?(coder: NSCoder) { fatalError() }
    override func accessibilityPerformPress() -> Bool { onPick?(false); return true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseMoved(with event: NSEvent) {
        guard !hovering else { return }
        hovering = true
        needsDisplay = true
        onHover?()
    }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }
    override func mouseDown(with event: NSEvent) {
        downOnClose = hovering && closeRect.contains(convert(event.locationInWindow, from: nil))
    }
    override func mouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard bounds.contains(p), downOnClose == closeRect.contains(p) else { return }
        onPick?(downOnClose)
    }

    private var closeRect: CGRect { CGRect(x: 1, y: 0, width: 22, height: 22) }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let w = bounds.width
        let body = CGRect(x: 8, y: 7, width: w - 16, height: bounds.height - 36)
        let shell = NSBezierPath(roundedRect: body, xRadius: 13, yRadius: 13)
        NSColor.white.withAlphaComponent(dark ? 0.10 : 0.36).setFill()
        shell.fill()
        NSColor.white.withAlphaComponent(dark ? 0.13 : 0.46).setStroke()
        shell.lineWidth = 0.8
        shell.stroke()
        if let preview {
            let area = body.insetBy(dx: 5, dy: 5)
            let ratio = min(area.width / preview.size.width, area.height / preview.size.height)
            let size = CGSize(width: preview.size.width * ratio, height: preview.size.height * ratio)
            let target = CGRect(x: body.midX - size.width / 2, y: body.midY - size.height / 2,
                                width: size.width, height: size.height)
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: target, xRadius: 9, yRadius: 9).addClip()
            preview.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
        } else {
            let side = min(body.height * 0.52, 66)
            icon?.draw(in: CGRect(x: body.midX - side/2, y: body.midY - side/2, width: side, height: side))
        }

        if number <= 9 {
            let badge = CGRect(x: body.minX + 6, y: body.maxY - 26, width: 21, height: 21)
            (selected ? NSColor.systemBlue : .black.withAlphaComponent(0.88)).setFill()
            NSBezierPath(roundedRect: badge, xRadius: 5.5, yRadius: 5.5).fill()
            centered(String(number), in: badge, font: .monospacedDigitSystemFont(ofSize: 13, weight: .semibold), color: .white)
        }
        if let icon {
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = .black.withAlphaComponent(0.24)
            shadow.shadowBlurRadius = 3
            shadow.shadowOffset = CGSize(width: 0, height: -1)
            shadow.set()
            icon.draw(in: CGRect(x: body.maxX - 34, y: body.maxY - 34, width: 37, height: 37))
            NSGraphicsContext.restoreGraphicsState()
        }
        centered(entry.name, in: CGRect(x: 9, y: body.maxY + 1, width: w - 18, height: 23),
                 font: .systemFont(ofSize: 13, weight: selected ? .semibold : .medium), color: .labelColor)

        if hovering {
            let box = closeRect.insetBy(dx: 2, dy: 2)
            NSColor(srgbRed: 1, green: 0.39, blue: 0.36, alpha: 1).setFill()
            NSBezierPath(ovalIn: box).fill()
            let cross = NSBezierPath()
            for sign: CGFloat in [-1, 1] {
                cross.move(to: CGPoint(x: box.midX - 3, y: box.midY - 3 * sign))
                cross.line(to: CGPoint(x: box.midX + 3, y: box.midY + 3 * sign))
            }
            cross.lineWidth = 1.45
            cross.lineCapStyle = .round
            NSColor.black.withAlphaComponent(0.66).setStroke()
            cross.stroke()
        }
    }

    private func centered(_ string: String, in rect: CGRect, font: NSFont, color: NSColor) {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byTruncatingTail
        let text = NSAttributedString(string: string, attributes: [
            .font: font, .foregroundColor: color, .paragraphStyle: style
        ])
        let height = ceil(text.size().height)
        text.draw(in: NSRect(x: rect.minX, y: floor(rect.midY - height / 2), width: rect.width, height: height))
    }
}
