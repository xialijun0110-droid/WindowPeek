import AppKit
import Testing
@testable import WindowPeek

struct SnipOCRTests {
    @Test func groupsRowsAndPreservesCharacterBoundaries() throws {
        let document = SnipOCRDocument([
            .init("放晴", rect: CGRect(x: 100, y: 90, width: 42, height: 20)),
            .init("下一段", rect: CGRect(x: 5, y: 5, width: 60, height: 20)),
            .init("西湖🌤️", rect: CGRect(x: 5, y: 88, width: 74, height: 20)),
            .init("Hello", rect: CGRect(x: 5, y: 62, width: 66, height: 20))
        ])
        #expect(document.text == "西湖🌤️ 放晴\nHello\n\n下一段")
        let first = try #require(document.line(at: CGPoint(x: 25, y: 96)))
        let second = try #require(document.line(at: CGPoint(x: 135, y: 95)))
        #expect(first.offsets.count == 4)
        let start = first.index(at: first.stops[2])
        let end = second.index(at: second.rect.maxX)
        let range = NSRange(location: start, length: end - start)
        #expect((document.text as NSString).substring(with: range) == "🌤️ 放晴")
        #expect(first.highlight(range)?.minX == first.stops[2])
        #expect(second.highlight(range)?.maxX == second.rect.maxX)
        #expect(document.lines.last?.highlight(range) == nil)
        #expect(SnipOCRDocument().line(at: .zero) == nil)
    }

    @Test func joinAndSplitKeepEditedTextAndParagraphs() {
        var draft = SnipOCRDraft()
        let input = "断桥\n残雪。\n\nHello\nWindowPeek."
        let joined = draft.join(input)
        #expect(joined == "断桥残雪。\n\nHello WindowPeek.")
        #expect(draft.split(joined) == input)
        #expect(draft.split("校对后。新增内容") == "校对后。\n新增内容")
        #expect(draft.join("") == "")
    }

    @Test @MainActor func panelStaysInBoundsAndClearOfButtons() {
        for size: CGSize in [CGSize(width: 1440, height: 900), CGSize(width: 620, height: 470)] {
            let geometry = SnipGeometry(size: size, pixels: size)
            let bounds = geometry.bounds
            for rect in [bounds, CGRect(x: 0, y: 0, width: 240, height: 150),
                         CGRect(x: size.width - 300, y: size.height - 290, width: 300, height: 290)] {
                let bar = geometry.toolbarFrame(for: rect, natural: CGSize(width: 372, height: 44))
                let panel = SnipOCRView.panelFrame(for: rect, in: bounds, bar: bar, height: 420)
                #expect(bounds.contains(panel))
                #expect(!bar.intersects(panel))
            }
        }
    }

    @Test @MainActor func masksUseOpaquePixelsInsideOffsetRetinaCrop() throws {
        let context = try #require(CGContext(data: nil, width: 200, height: 160, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 200, height: 160))
        let bitmap = SnipBitmap(try #require(context.makeImage()), size: CGSize(width: 100, height: 80))
        let selection = CGRect(x: 10, y: 20, width: 60, height: 40)
        var mark = SnipMark(.mosaic, color: .clear, at: CGPoint(x: 20, y: 50))
        mark.extend(to: CGPoint(x: 30, y: 55))
        let image = try SnipOCR.source(bitmap: bitmap, selection: selection, marks: [mark])
        #expect(image.width == 120 && image.height == 80)
        let data = try #require(image.dataProvider?.data)
        let bytes = try #require(CFDataGetBytePtr(data))
        let masked = 15 * image.bytesPerRow + 30 * 4
        #expect(bytes[masked] == 0 && bytes[masked + 3] == 255)
        #expect(bytes[65 * image.bytesPerRow + 30 * 4] == 255)
        #expect(bytes[15 * image.bytesPerRow + 15 * 4] == 255)
        #expect(throws: SnipOCR.Failure.self) {
            _ = try SnipOCR.source(bitmap: bitmap, selection: .zero, marks: [])
        }
    }
}
