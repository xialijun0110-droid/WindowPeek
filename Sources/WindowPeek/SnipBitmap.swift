import AppKit

// 画布和标注都使用屏幕内部的 AppKit 点坐标，只有读写位图时才翻转坐标并换算成像素。
struct SnipGeometry {
    let size: CGSize
    let pixels: CGSize
    var bounds: CGRect { CGRect(origin: .zero, size: size) }
    var scaleX: CGFloat { pixels.width / size.width }
    var scaleY: CGFloat { pixels.height / size.height }

    func localWindow(_ frame: CGRect, display: CGRect) -> CGRect? {
        let intersection = frame.intersection(display)
        guard !intersection.isEmpty, !display.isEmpty else { return nil }
        let sx = size.width / display.width, sy = size.height / display.height
        return CGRect(x: (intersection.minX - display.minX) * sx, y: (display.maxY - intersection.maxY) * sy,
                      width: intersection.width * sx, height: intersection.height * sy)
    }

    func pixelRect(_ selection: CGRect) -> CGRect? {
        let rect = selection.standardized.intersection(bounds)
        guard !rect.isEmpty else { return nil }
        let x = (rect.minX * scaleX).rounded(), y = ((size.height - rect.maxY) * scaleY).rounded()
        let width = (rect.maxX * scaleX).rounded() - x
        let height = ((size.height - rect.minY) * scaleY).rounded() - y
        guard width >= 1, height >= 1 else { return nil }
        return CGRect(x: x, y: y, width: width, height: height)
    }

    func clamped(_ point: CGPoint, to area: CGRect? = nil) -> CGPoint {
        let area = area ?? bounds
        return CGPoint(x: min(area.maxX, max(area.minX, point.x)), y: min(area.maxY, max(area.minY, point.y)))
    }

    func moved(_ rect: CGRect, dx: CGFloat, dy: CGFloat) -> CGRect {
        let x = min(size.width - rect.width, max(0, rect.minX + dx))
        let y = min(size.height - rect.height, max(0, rect.minY + dy))
        return CGRect(origin: CGPoint(x: x, y: y), size: rect.size)
    }

    func nudged(_ rect: CGRect, dx: Int, dy: Int) -> CGRect {
        moved(rect, dx: CGFloat(dx) / scaleX, dy: CGFloat(dy) / scaleY)
    }

    func dragged(from start: CGPoint, to end: CGPoint) -> CGRect? {
        guard start != end else { return nil }
        // 纯水平或垂直拖动也属于框选，不能退回整窗截图。短边至少保留一个像素。
        var rect = Self.rect(from: start, to: end)
        rect.size.width = max(1 / scaleX, rect.width)
        rect.size.height = max(1 / scaleY, rect.height)
        return moved(rect, dx: 0, dy: 0)
    }

    func toolbarFrame(for rect: CGRect, natural: CGSize) -> CGRect {
        let margin: CGFloat = 10
        let scale = min(1, (size.width - margin * 2) / natural.width, (size.height - margin * 2) / natural.height)
        let width = natural.width * scale, height = natural.height * scale
        let x = min(size.width - width - margin, max(margin, rect.maxX - width))
        let below = rect.minY - height - margin
        let above = rect.maxY + margin
        let y = below >= margin ? below : (above + height + margin <= size.height ? above : margin)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    func resized(_ rect: CGRect, handle: CGPoint, to point: CGPoint) -> CGRect {
        let p = clamped(point)
        let x0 = handle.x == 0 ? min(p.x, rect.maxX - 1 / scaleX) : rect.minX
        let y0 = handle.y == 0 ? min(p.y, rect.maxY - 1 / scaleY) : rect.minY
        let x1 = handle.x == 1 ? max(p.x, rect.minX + 1 / scaleX) : rect.maxX
        let y1 = handle.y == 1 ? max(p.y, rect.minY + 1 / scaleY) : rect.maxY
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    static func rect(from a: CGPoint, to b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }
}

enum SnipTool: Int, CaseIterable {
    case rectangle, arrow, pen, text, mosaic

    var label: (String, String) {
        switch self {
        case .rectangle: return ("rectangle", "矩形")
        case .arrow: return ("arrow.up.right", "箭头")
        case .pen: return ("pencil.tip", "画笔")
        case .text: return ("textformat", "文字")
        case .mosaic: return ("checkerboard.rectangle", "马赛克")
        }
    }
}

struct SnipMark {
    let tool: SnipTool
    let color: NSColor
    let start: CGPoint
    var end: CGPoint
    var text = ""
    var stroke: NSBezierPath?

    init(_ tool: SnipTool, color: NSColor, at point: CGPoint) {
        self.tool = tool
        self.color = color
        start = point
        end = point
        if tool == .pen {
            stroke = NSBezierPath()
            stroke?.lineCapStyle = .round
            stroke?.lineJoinStyle = .round
            stroke?.lineWidth = 3
            stroke?.move(to: point)
        }
    }

    mutating func extend(to point: CGPoint) {
        if point != end { stroke?.line(to: point) }
        end = point
    }

    var isVisible: Bool {
        switch tool {
        case .text: return !text.isEmpty
        case .pen: return (stroke?.elementCount ?? 0) > 1
        case .arrow: return hypot(end.x - start.x, end.y - start.y) >= 3
        default: return !SnipGeometry.rect(from: start, to: end).isEmpty
        }
    }
}

struct SnipBitmap {
    let image: CGImage
    let geometry: SnipGeometry

    init(_ image: CGImage, size: CGSize) {
        self.image = image
        geometry = SnipGeometry(size: size, pixels: CGSize(width: image.width, height: image.height))
    }

    private func bitmap(_ width: Int, _ height: Int) -> CGContext? {
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpaceCreateDeviceRGB()
        return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                         bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    // 放大选区边缘的原始像素，靠近屏幕边界时保留中心像素的位置，用深色填充边界外区域。
    func magnify(_ point: CGPoint, in context: CGContext) {
        let edge: CGFloat = 91, gap: CGFloat = 18, radius: CGFloat = 6, zoom: CGFloat = 7
        guard geometry.size.width > edge + gap, geometry.size.height > edge + gap else { return }
        let centerX = min(geometry.pixels.width - 1, floor(point.x * geometry.scaleX))
        let centerY = min(geometry.pixels.height - 1, floor((geometry.size.height - point.y) * geometry.scaleY))
        let sample = CGRect(x: centerX - radius, y: centerY - radius, width: 13, height: 13)
        let source = sample.intersection(CGRect(origin: .zero, size: geometry.pixels))
        guard let patch = image.cropping(to: source) else { return }
        func origin(_ value: CGFloat, limit: CGFloat) -> CGFloat {
            value + gap + edge < limit ? value + gap : max(0, value - gap - edge)
        }
        let frame = CGRect(x: origin(point.x, limit: geometry.size.width), y: origin(point.y, limit: geometry.size.height),
                           width: edge, height: edge)
        let outline = NSBezierPath(roundedRect: frame, xRadius: 9, yRadius: 9)
        context.saveGState()
        outline.addClip()
        NSColor.black.setFill()
        frame.fill()
        context.interpolationQuality = .none
        context.draw(patch, in: CGRect(x: frame.minX + (source.minX - sample.minX) * zoom,
                                       y: frame.minY + (sample.maxY - source.maxY) * zoom,
                                       width: source.width * zoom, height: source.height * zoom))
        context.restoreGState()
        NSColor.white.setStroke()
        outline.lineWidth = 2
        outline.stroke()
        NSColor.systemRed.setStroke()
        frame.insetBy(dx: radius * zoom, dy: radius * zoom).frame()
    }

    // 仅渲染选区内容。输出独立像素缓冲区，贴图不会一直持有原始的整屏截图。
    func crop(_ selection: CGRect, marks: [SnipMark]) -> CGImage? {
        guard let pixels = geometry.pixelRect(selection), let piece = image.cropping(to: pixels),
              let context = bitmap(piece.width, piece.height) else { return nil }
        context.draw(piece, in: CGRect(origin: .zero, size: pixels.size))
        if !marks.isEmpty {
            context.scaleBy(x: geometry.scaleX, y: geometry.scaleY)
            context.translateBy(x: -pixels.minX / geometry.scaleX,
                                y: -(geometry.size.height - pixels.maxY / geometry.scaleY))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            for mark in marks { draw(mark) }
            NSGraphicsContext.restoreGraphicsState()
        }
        return context.makeImage()
    }

    func draw(_ mark: SnipMark) {
        let a = mark.start, b = mark.end, rect = SnipGeometry.rect(from: a, to: b)
        mark.color.set()
        switch mark.tool {
        case .rectangle:
            let path = NSBezierPath(rect: rect)
            path.lineWidth = 3
            path.stroke()
        case .pen:
            mark.stroke?.stroke()
        case .arrow:
            let angle = atan2(b.y - a.y, b.x - a.x)
            let head = min(16, hypot(b.y - a.y, b.x - a.x) * 0.45)
            let arrow = NSBezierPath()
            arrow.lineWidth = 3
            arrow.lineCapStyle = .round
            arrow.move(to: a)
            arrow.line(to: b)
            for offset in [-0.48, 0.48] {
                arrow.move(to: b)
                arrow.line(to: CGPoint(x: b.x - head * cos(angle + offset), y: b.y - head * sin(angle + offset)))
            }
            arrow.stroke()
        case .text:
            (mark.text as NSString).draw(at: a, withAttributes: [
                .font: NSFont.systemFont(ofSize: 20, weight: .semibold), .foregroundColor: mark.color
            ])
        case .mosaic:
            // 只对用户选中的区域降采样，不从选区外引入颜色。失败时用实色遮挡。
            guard let px = geometry.pixelRect(rect), let source = image.cropping(to: px),
                  let small = bitmap(max(1, Int(rect.width / 12)), max(1, Int(rect.height / 12))),
                  let context = NSGraphicsContext.current?.cgContext else {
                NSColor.black.setFill()
                rect.fill()
                return
            }
            small.interpolationQuality = .high
            small.draw(source, in: CGRect(x: 0, y: 0, width: small.width, height: small.height))
            context.saveGState()
            context.interpolationQuality = .none
            if let mask = small.makeImage() { context.draw(mask, in: rect) }
            else { context.setFillColor(CGColor(gray: 0, alpha: 1)); context.fill(rect) }
            context.restoreGState()
        }
    }
}
