import AppKit
import Testing
@testable import WindowPeek

struct SnipTests {
    @Test @MainActor func toolbarPinIsIconOnlyAndAcceptsTheFirstClick() throws {
        _ = NSApplication.shared
        func button(in view: NSView) -> NSButton? {
            if let item = view as? NSButton, item.toolTip == "贴图 P" { return item }
            return view.subviews.compactMap { button(in: $0) }.first
        }
        for width: CGFloat in [320, 1440] {
            var pinned = false
            let bar = SnipToolbar(availableWidth: width) { action in
                if case .finish(.pin) = action { pinned = true }
            }
            let pin = try #require(button(in: bar))
            #expect(pin.title.isEmpty && pin.image != nil && pin.imagePosition == .imageOnly)
            #expect(pin.acceptsFirstMouse(for: nil))
            #expect(bar.bounds.contains(pin.convert(pin.bounds, to: bar)))
            pin.performClick(nil)
            #expect(pinned)
        }
    }

    @Test @MainActor func toolbarSelectsSpecificColorAndTextSizeWithoutCycling() throws {
        _ = NSApplication.shared
        func buttons(in view: NSView) -> [NSButton] {
            if let button = view as? NSButton { return button.isHidden ? [] : [button] }
            return view.subviews.flatMap { buttons(in: $0) }
        }
        var color = NSColor.systemRed
        var width: CGFloat = 3
        var selected: SnipToolbar.Picker?
        let bar = SnipToolbar(availableWidth: 320) { action in
            switch action {
            case .options(let picker): selected = picker
            case .color(let value): color = value
            case .width(let value): width = value
            default: break
            }
        }
        bar.update(tool: .text, color: color, width: width, canUndo: false, canRedo: false)
        let colors = try #require(buttons(in: bar).first { $0.toolTip == "选择标注颜色" })
        colors.performClick(nil)
        #expect(selected == .color)
        bar.showPicker(.color, tool: .text, color: color, width: width)
        let blue = try #require(buttons(in: bar).first { $0.toolTip == "蓝色" })
        blue.performClick(nil)
        #expect(color == .systemBlue && !bar.dismissPicker())
        let widths = try #require(buttons(in: bar).first { $0.toolTip == "选择字号，当前 20 pt" })
        widths.performClick(nil)
        #expect(selected == .width)
        bar.showPicker(.width, tool: .text, color: color, width: width)
        let large = try #require(buttons(in: bar).first { $0.title == "28 pt" })
        large.performClick(nil)
        #expect(width == 5 && !bar.dismissPicker())
        #expect(buttons(in: bar).contains { $0.toolTip == "文字" })
    }

    private let geometry = SnipGeometry(size: CGSize(width: 800, height: 600), pixels: CGSize(width: 1600, height: 1200))

    @Test func clippedWindowOnNegativeDisplayUsesLocalBottomLeftOrigin() {
        let display = CGRect(x: -800, y: -200, width: 800, height: 600)
        let frame = CGRect(x: -400, y: -250, width: 700, height: 380)
        let local = geometry.localWindow(frame, display: display)
        #expect(local == CGRect(x: 400, y: 270, width: 400, height: 330))
        #expect(geometry.localWindow(CGRect(x: 0, y: 0, width: 40, height: 80), display: display) == nil)
    }

    @Test func pixelsFollowDragInBothDirectionsAndClampToActualBitmap() {
        let a = CGPoint(x: 100, y: 500), b = CGPoint(x: 700, y: 420)
        #expect(SnipGeometry.rect(from: a, to: b) == SnipGeometry.rect(from: b, to: a))
        #expect(geometry.pixelRect(SnipGeometry.rect(from: a, to: b)) == CGRect(x: 200, y: 200, width: 1200, height: 160))
        #expect(geometry.pixelRect(CGRect(x: -10, y: -10, width: 12, height: 12)) == CGRect(x: 0, y: 1196, width: 4, height: 4))
        #expect(geometry.pixelRect(CGRect(x: 800, y: 0, width: 10, height: 10)) == nil)
        #expect(geometry.pixelRect(.zero) == nil)
        #expect(geometry.pixelRect(CGRect(x: 1.5, y: 599.5, width: 0.5, height: 0.5)) == CGRect(x: 3, y: 0, width: 1, height: 1))
    }

    @Test func moveAndResizeKeepAnEditableSelectionWithinOneDisplay() {
        let rect = CGRect(x: 300, y: 100, width: 200, height: 100)
        let shifted = geometry.moved(rect, dx: 800, dy: -300)
        #expect(shifted == CGRect(x: 600, y: 0, width: 200, height: 100))
        let right = geometry.resized(rect, handle: CGPoint(x: 1, y: 0.5), to: CGPoint(x: 999, y: -999))
        #expect(right == CGRect(x: 300, y: 100, width: 500, height: 100))
        let small = geometry.resized(rect, handle: .zero, to: CGPoint(x: 600, y: 500))
        #expect(small == CGRect(x: 499.5, y: 199.5, width: 0.5, height: 0.5))
    }

    @Test func straightLineDragsNeverFallBackToCapturingTheWholeWindow() throws {
        let corner = CGPoint(x: 800, y: 600)
        #expect(geometry.dragged(from: corner, to: corner) == nil)
        let horizontal = try #require(geometry.dragged(from: corner, to: CGPoint(x: 600, y: 600)))
        let vertical = try #require(geometry.dragged(from: corner, to: CGPoint(x: 800, y: 400)))
        #expect(geometry.pixelRect(horizontal) == CGRect(x: 1200, y: 0, width: 400, height: 1))
        #expect(geometry.pixelRect(vertical) == CGRect(x: 1599, y: 0, width: 1, height: 400))
    }

    @Test func nudgesUsePixelsRatherThanPoints() throws {
        let rect = CGRect(x: 400, y: 100, width: 130, height: 80)
        let first = try #require(geometry.pixelRect(rect))
        let moved = geometry.nudged(rect, dx: 1, dy: 10)
        #expect(geometry.pixelRect(moved) == first.offsetBy(dx: 1, dy: -10))
    }

    @Test func toolbarFitsNarrowScreensEvenOnEdgeSelections() {
        for size in [CGSize(width: 320, height: 480), CGSize(width: 1440, height: 900)] {
            let screen = SnipGeometry(size: size, pixels: size)
            let target = CGSize(width: 421, height: 46)
            let corner = CGRect(x: size.width - 20, y: 0, width: 20, height: 20)
            for box in [screen.bounds, corner, CGRect(x: 0, y: size.height - 10, width: 10, height: 10)] {
                let frame = screen.toolbarFrame(for: box, natural: target)
                #expect(frame.width > 0 && frame.height > 0)
                #expect(screen.bounds.contains(frame))
                if box != screen.bounds { #expect(!box.intersects(frame)) }
            }
        }
    }

    // 完全使用红蓝色块，测试不读取真实桌面、无障碍窗口或剪贴板。
    private func fixture() throws -> SnipBitmap {
        let cg = try #require(CGContext(data: nil, width: 200, height: 160, bitsPerComponent: 8, bytesPerRow: 0,
                                       space: CGColorSpaceCreateDeviceRGB(),
                                       bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        cg.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        cg.fill(CGRect(x: 0, y: 80, width: 200, height: 80))
        cg.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        cg.fill(CGRect(x: 0, y: 0, width: 200, height: 80))
        return SnipBitmap(try #require(cg.makeImage()), size: CGSize(width: 100, height: 80))
    }

    @Test func retinaCropOrientationAndAnnotationCoordinatesAgree() throws {
        let bitmap = try fixture()
        let area = CGRect(x: 30, y: 20, width: 40, height: 50)
        var mark = SnipMark(.rectangle, color: .green, at: CGPoint(x: 40, y: 35))
        mark.extend(to: CGPoint(x: 60, y: 60))
        let image = try #require(bitmap.crop(area, marks: [mark]))
        let output = NSBitmapImageRep(cgImage: image)
        #expect(image.width == 80 && image.height == 100)
        #expect((output.colorAt(x: 4, y: 4)?.redComponent ?? 0) > 0.9)
        #expect((output.colorAt(x: 4, y: 96)?.blueComponent ?? 0) > 0.9)
        #expect((output.colorAt(x: 35, y: 20)?.greenComponent ?? 0) > 0.9)
        let original = NSBitmapImageRep(cgImage: try #require(bitmap.crop(area, marks: [])))
        #expect((original.colorAt(x: 35, y: 20)?.redComponent ?? 0) > 0.9)
    }

    @Test func mosaicOnlyAffectsMarkedPixels() throws {
        let bitmap = try fixture()
        var mark = SnipMark(.mosaic, color: .red, at: CGPoint(x: 40, y: 35))
        mark.extend(to: CGPoint(x: 50, y: 45))
        let image = try #require(bitmap.crop(bitmap.geometry.bounds, marks: [mark]))
        let output = NSBitmapImageRep(cgImage: image)
        #expect(output.colorAt(x: 90, y: 75) == output.colorAt(x: 90, y: 85))
        #expect(output.colorAt(x: 40, y: 75) != output.colorAt(x: 40, y: 85))
    }

    @Test func horizontalLineAndEllipseKeepTheirStrokeAndHollowInterior() throws {
        let bitmap = try fixture()
        var line = SnipMark(.line, color: .green, at: CGPoint(x: 10, y: 60), width: 5)
        line.extend(to: CGPoint(x: 90, y: 60))
        #expect(line.isVisible)
        #expect(line.contains(CGPoint(x: 50, y: 60)))
        var ellipse = SnipMark(.ellipse, color: .green, at: CGPoint(x: 30, y: 5))
        ellipse.extend(to: CGPoint(x: 70, y: 35))
        #expect(ellipse.contains(CGPoint(x: 50, y: 35)))
        #expect(!ellipse.contains(CGPoint(x: 50, y: 20)))
        let image = try #require(bitmap.crop(bitmap.geometry.bounds, marks: [line, ellipse]))
        let rep = NSBitmapImageRep(cgImage: image)
        #expect((rep.colorAt(x: 100, y: 44)?.greenComponent ?? 0) > 0.9)
        #expect((rep.colorAt(x: 100, y: 90)?.greenComponent ?? 0) > 0.9)
        #expect((rep.colorAt(x: 100, y: 120)?.blueComponent ?? 0) > 0.9)
    }

    @Test func highlighterBlendsWithUnderlyingPixels() throws {
        let bitmap = try fixture()
        var stroke = SnipMark(.highlighter, color: .yellow, at: CGPoint(x: 10, y: 20))
        stroke.extend(to: CGPoint(x: 90, y: 20))
        let image = try #require(bitmap.crop(bitmap.geometry.bounds, marks: [stroke]))
        let rep = NSBitmapImageRep(cgImage: image)
        let blended = try #require(rep.colorAt(x: 100, y: 120))
        #expect(blended.greenComponent > 0.2 && blended.blueComponent > 0.2)
        #expect((rep.colorAt(x: 100, y: 100)?.blueComponent ?? 0) > 0.9)
    }

    @Test func eraserRemovesTopmostMarkAndUndoesWholeDragInOrder() {
        var history = SnipHistory()
        var line = SnipMark(.line, color: .red, at: CGPoint(x: 0, y: 10))
        line.extend(to: CGPoint(x: 100, y: 10))
        var pen = SnipMark(.pen, color: .blue, at: CGPoint(x: 50, y: 0))
        pen.extend(to: CGPoint(x: 50, y: 100))
        history.append(line)
        history.append(pen)
        history.erase(at: CGPoint(x: 50, y: 10))
        #expect(history.marks.map(\.tool) == [.line])
        history.erase(at: CGPoint(x: 10, y: 10))
        history.finishErasing()
        #expect(history.marks.isEmpty && history.canUndo)
        history.undo()
        #expect(history.marks.map(\.tool) == [.line, .pen])
        history.redo()
        #expect(history.marks.isEmpty)
        history.undo()
        history.undo()
        history.erase(at: CGPoint(x: 90, y: 100))
        history.finishErasing()
        #expect(history.canRedo)
        history.append(line)
        #expect(!history.canRedo)
    }
}
