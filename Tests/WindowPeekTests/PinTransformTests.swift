import AppKit
import Testing
@testable import WindowPeek

struct PinTransformTests {
    // 从左上到右下依次为红、绿、半透明蓝、透明，使用 2 倍位图。
    private func fixture() throws -> NSImage {
        let context = try #require(CGContext(data: nil, width: 6, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.clear(CGRect(x: 0, y: 0, width: 6, height: 4))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 2, width: 3, height: 2))
        context.setFillColor(CGColor(red: 0, green: 1, blue: 0, alpha: 1))
        context.fill(CGRect(x: 3, y: 2, width: 3, height: 2))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 0.5))
        context.fill(CGRect(x: 0, y: 0, width: 3, height: 2))
        return NSImage(cgImage: try #require(context.makeImage()), size: CGSize(width: 3, height: 2))
    }

    private func corners(_ image: NSImage) throws -> [NSColor] {
        let bitmap = try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        #expect(bitmap.width == Int(image.size.width * 2))
        #expect(bitmap.height == Int(image.size.height * 2))
        let rep = NSBitmapImageRep(cgImage: bitmap)
        let right = bitmap.width - 1, bottom = bitmap.height - 1
        return try [(0, 0), (right, 0), (0, bottom), (right, bottom)].map { x, y in
            try #require(rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
        }
    }

    @Test func rotationsAndFlipsPreserveRetinaPixelsAndTransparency() throws {
        let original = try fixture()
        let source = try corners(original)
        let cases: [(PinTransform, [Int])] = [
            (.rotateLeft, [1, 3, 0, 2]), (.rotateRight, [2, 0, 3, 1]),
            (.flipHorizontal, [1, 0, 3, 2]), (.flipVertical, [2, 3, 0, 1])
        ]
        for (transform, order) in cases {
            let output = try #require(transform.apply(to: original))
            let rotates = transform == .rotateLeft || transform == .rotateRight
            #expect(output.size == (rotates ? CGSize(width: 2, height: 3) : original.size))
            let result = try corners(output)
            #expect(result == order.map { source[$0] })
        }
        #expect(try corners(original) == source)
    }

    @Test func grayscalePreservesAlphaAndRelativeBrightness() throws {
        let output = try #require(PinTransform.grayscale.apply(to: fixture()))
        let result = try corners(output)
        for color in result {
            #expect(abs(color.redComponent - color.greenComponent) < 0.01)
            #expect(abs(color.blueComponent - color.greenComponent) < 0.01)
        }
        #expect(result[1].redComponent > result[0].redComponent)
        #expect(abs(result[2].alphaComponent - 0.5) < 0.01)
        #expect(result[3].alphaComponent == 0)
    }

    @Test func rejectsEmptyAndOversizedImagesBeforeRendering() {
        let large = NSImage(size: CGSize(width: 8001, height: 8000), flipped: false) { _ in
            Issue.record("不应渲染超出上限的贴图")
            return false
        }
        #expect(PinTransform.rotateLeft.apply(to: large) == nil)
        #expect(PinTransform.grayscale.apply(to: NSImage(size: .zero)) == nil)
    }
}
