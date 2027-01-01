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
    case rectangle, ellipse, line, arrow, pen, highlighter, mosaic, text, number, eraser

    var label: (String, String) {
        switch self {
        case .rectangle: return ("rectangle", "矩形")
        case .ellipse: return ("oval", "椭圆")
        case .line: return ("line.diagonal", "直线")
        case .arrow: return ("arrow.up.right", "箭头")
        case .pen: return ("pencil.tip", "画笔")
        case .highlighter: return ("highlighter", "荧光笔")
        case .text: return ("textformat", "文字")
        case .mosaic: return ("checkerboard.rectangle", "马赛克")
        case .number: return ("1.circle", "序号，单击添加")
        case .eraser: return ("eraser", "橡皮擦，点按或拖动擦除标注")
        }
    }
}

struct SnipMark {
    let tool: SnipTool
    let color: NSColor
    let width: CGFloat
    let start: CGPoint
    var end: CGPoint
    var text = ""
    var redacted = false
    var texture: CGImage?
    private var stroke: NSBezierPath?

    init(_ tool: SnipTool, color: NSColor, at point: CGPoint, width: CGFloat = 3) {
        self.tool = tool
        self.color = color
        self.width = tool == .highlighter ? width * 5 : width
        start = point
        end = point
        if tool == .pen || tool == .highlighter {
            stroke = NSBezierPath()
            stroke?.lineCapStyle = .round
            stroke?.lineJoinStyle = .round
            stroke?.lineWidth = self.width
            stroke?.move(to: point)
        }
    }

    mutating func extend(to point: CGPoint) {
        if point != end { stroke?.line(to: point) }
        end = point
    }

    var isVisible: Bool {
        switch tool {
        case .text, .number: return !text.isEmpty
        case .pen, .highlighter: return (stroke?.elementCount ?? 0) > 1
        case .line: return start != end
        case .arrow: return hypot(end.x - start.x, end.y - start.y) >= 3
        case .eraser: return false
        default: return !SnipGeometry.rect(from: start, to: end).isEmpty
        }
    }

    static func font(for width: CGFloat) -> NSFont { .systemFont(ofSize: 8 + width * 4, weight: .semibold) }

    // 显示、导出和擦除共用同一条路径，点在空心形状内部不会误擦边框。
    fileprivate var path: NSBezierPath? {
        let rect = SnipGeometry.rect(from: start, to: end)
        let path: NSBezierPath
        switch tool {
        case .rectangle: path = NSBezierPath(rect: rect)
        case .ellipse: path = NSBezierPath(ovalIn: rect)
        case .pen, .highlighter: return stroke
        case .line, .arrow:
            path = NSBezierPath()
            path.lineCapStyle = .round
            path.move(to: start)
            path.line(to: end)
            if tool == .arrow {
                let angle = atan2(end.y - start.y, end.x - start.x)
                let head = min(10 + 2 * width, hypot(end.y - start.y, end.x - start.x) * 0.45)
                for offset in [-0.48, 0.48] {
                    path.move(to: end)
                    path.line(to: CGPoint(x: end.x - head * cos(angle + offset), y: end.y - head * sin(angle + offset)))
                }
            }
        default: return nil
        }
        path.lineWidth = width
        return path
    }

    var numberRadius: CGFloat { max(10, 7 + width*1.7) }

    func contains(_ point: CGPoint) -> Bool {
        switch tool {
        case .number: return hypot(start.x-point.x,start.y-point.y) <= numberRadius + 2
        case .text:
            let size = (text as NSString).size(withAttributes: [.font: Self.font(for: width)])
            return CGRect(origin: start, size: size).contains(point)
        case .mosaic:
            return SnipGeometry.rect(from: start, to: end).contains(point)
        default:
            let radius = width / 2 + 4
            guard let path, path.bounds.insetBy(dx: -radius, dy: -radius).contains(point) else { return false }
            return path.cgPath.copy(strokingWithWidth: radius * 2, lineCap: .round, lineJoin: .round, miterLimit: 1)
                .contains(point)
        }
    }
}

struct SnipHistory {
    private typealias Removal = (index: Int, mark: SnipMark)
    private enum Edit { case add(SnipMark), redact([SnipMark]), erase([Removal]) }
    private var undoStack = [Edit]()
    private var redoStack = [Edit]()
    private var removals = [Removal]()
    private(set) var marks = [SnipMark]()
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    mutating func append(_ mark: SnipMark) {
        guard mark.isVisible else { return }
        marks.append(mark)
        undoStack.append(.add(mark))
        redoStack.removeAll()
    }

    mutating func applyMasks(_ batch: [SnipMark]) {
        guard !batch.isEmpty else { return }
        marks.append(contentsOf: batch)
        undoStack.append(.redact(batch))
        redoStack.removeAll()
    }

    mutating func erase(at point: CGPoint) {
        guard let index = marks.lastIndex(where: { $0.contains(point) }) else { return }
        removals.append((index, marks.remove(at: index)))
    }

    // 一次拖动只记一步，逆序插回才能保持原先的图层顺序。
    mutating func finishErasing() {
        guard !removals.isEmpty else { return }
        undoStack.append(.erase(removals))
        removals = []
        redoStack.removeAll()
    }

    mutating func undo() {
        guard let edit = undoStack.popLast() else { return }
        switch edit {
        case .add: marks.removeLast()
        case .redact(let batch): marks.removeLast(batch.count)
        case .erase(let batch):
            for (index, mark) in batch.reversed() { marks.insert(mark, at: index) }
        }
        redoStack.append(edit)
    }

    mutating func redo() {
        guard let edit = redoStack.popLast() else { return }
        switch edit {
        case .add(let mark): marks.append(mark)
        case .redact(let batch): marks.append(contentsOf: batch)
        case .erase(let batch):
            for removal in batch { marks.remove(at: removal.index) }
        }
        undoStack.append(edit)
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
        switch mark.tool {
        case .rectangle, .ellipse, .pen, .line, .arrow, .highlighter:
            (mark.tool == .highlighter ? mark.color.withAlphaComponent(0.4) : mark.color).setStroke()
            mark.path?.stroke()
        case .text:
            (mark.text as NSString).draw(at: mark.start, withAttributes: [
                .font: SnipMark.font(for: mark.width), .foregroundColor: mark.color
            ])
        case .number:
            let radius = mark.numberRadius
            let circle = NSBezierPath(ovalIn:CGRect(x:mark.start.x-radius,y:mark.start.y-radius,width:2*radius,height:2*radius))
            mark.color.setFill()
            circle.fill()
            let bright = (mark.color.usingColorSpace(.sRGB).map { $0.redComponent*0.21+$0.greenComponent*0.72+$0.blueComponent*0.07 } ?? 0) > 0.65
            let ink: NSColor = bright ? .black : .white
            let font = NSFont.monospacedDigitSystemFont(ofSize:min(radius*1.25,radius*2.5/CGFloat(max(1,mark.text.count))),weight:.bold)
            let label = NSAttributedString(string:mark.text,attributes:[.font:font,.foregroundColor:ink])
            label.draw(at:CGPoint(x:mark.start.x-label.size().width/2,y:mark.start.y-label.size().height/2))
        case .eraser: break
        case .mosaic:
            let rect = SnipGeometry.rect(from: mark.start, to: mark.end)
            if mark.redacted {
                mark.color.setFill()
                rect.fill()
                if let texture = mark.texture { NSGraphicsContext.current?.cgContext.draw(texture, in: rect) }
                return
            }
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
