import CoreGraphics
import Foundation
import Testing
@testable import WindowPeek

private func page(width: Int = 240, height: Int = 360, offset: Int = 0,
                  pixel: (_ x: Int, _ y: Int) -> UInt32) -> CGImage {
    var bytes = Data(count: width * height * 4)
    bytes.withUnsafeMutableBytes { raw in
        let pixels = raw.bindMemory(to: UInt32.self)
        for y in 0..<height {
            for x in 0..<width {
                pixels[y * width + x] = 0xFF00_0000 | pixel(x, y + offset)
            }
        }
    }
    return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                   space: CGColorSpace(name: CGColorSpace.sRGB)!,
                   bitmapInfo: [.byteOrder32Little, CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue)],
                   provider: CGDataProvider(data: bytes as CFData)!, decode: nil,
                   shouldInterpolate: false, intent: .defaultIntent)!
}

private func document(_ x: Int, _ y: Int) -> UInt32 {
    // 模拟重复行高、行距和不同长度的文档文字。
    let line = y / 20
    guard y % 20 < 11, x > 25, x < 218 - line * 31 % 77, x % 8 < 6 else { return 0xFAFAFA }
    return y % 3 == 0 || (x + line) % 5 < 3 ? 0x183351 : 0xFAFAFA
}

private func bytes(_ image: CGImage) -> Data {
    image.dataProvider!.data! as Data
}

@Test func snipStitcherKeepsPhysicalPixelsAndFixedBarsExactlyOnce() throws {
    func frame(_ offset: Int, height: Int = 360) -> CGImage {
        page(height: height) { x, y in
            if y < 40 { return 0x134578 }
            if y >= height - 30 { return 0xF3C0D2 }
            return document(x, y + offset)
        }
    }
    let stitcher = SnipStitcher()
    #expect(stitcher.result() == nil)
    #expect(stitcher.preview(maxSize: CGSize(width: 100, height: 100)) == nil)
    #expect(stitcher.append(frame(0)) == .appended)
    let original = try #require(stitcher.result())
    for offset in [1, 35, 110, 112, 299] {
        #expect(stitcher.append(frame(offset)) == .appended)
        #expect(stitcher.append(frame(offset)) == .unchanged)
        #expect(stitcher.pixelSize == CGSize(width: 240, height: 360 + offset))
    }
    let full = try #require(stitcher.result())
    let expected = frame(0, height: 659)
    #expect(bytes(full) == bytes(expected))
    #expect(bytes(original) == bytes(frame(0)))
    let preview = try #require(stitcher.preview(maxSize: CGSize(width: 120, height: 660)))
    #expect(preview.width == 120 && preview.height == 329)
}

@Test func snipStitcherRecoversAfterReverseOrLostOverlap() throws {
    let stitcher = SnipStitcher()
    func frame(_ offset: Int) -> CGImage { page(offset: offset, pixel: document) }
    #expect(stitcher.append(frame(0)) == .appended)
    #expect(stitcher.append(frame(102)) == .appended)
    #expect(stitcher.append(frame(80)) == .unmatched)
    #expect(stitcher.append(frame(760)) == .unmatched)
    #expect(stitcher.append(page(width: 241, pixel: document)) == .unmatched)
    #expect(stitcher.append(frame(102)) == .unchanged)
    #expect(stitcher.append(frame(211)) == .appended)
    let result = try #require(stitcher.result())
    #expect(bytes(result) == bytes(page(height: 571, pixel: document)))
}

@Test func snipStitcherRejectsAmbiguousOrBlankPatterns() throws {
    let stitcher = SnipStitcher()
    func periodic(_ offset: Int) -> CGImage { page(offset: offset) { document($0, $1 % 40) } }
    #expect(stitcher.append(periodic(0)) == .appended)
    #expect(stitcher.append(periodic(6)) == .unmatched)
    #expect(stitcher.append(periodic(40)) == .unchanged)
    #expect(stitcher.append(page { _, _ in 0xFFFFFF }) == .unmatched)
    let result = try #require(stitcher.result())
    #expect(bytes(result) == bytes(periodic(0)))
    let blank = SnipStitcher()
    #expect(blank.append(page { _, _ in 0xFFFFFF }) == .appended)
    #expect(blank.append(page { _, _ in 0xFFFFFF }) == .unchanged)
    #expect(blank.append(page { _, _ in 0 }) == .unmatched)
}

@Test func snipStitcherIgnoresScrollbarAndPreservesOutputAtLimit() throws {
    let stitcher = SnipStitcher(maxPixels: 240 * 420)
    func frame(_ offset: Int, thumb: Int) -> CGImage {
        page(offset: offset) { x, y in
            if x >= 228 { return (thumb..<(thumb + 40)).contains(y - offset) ? 0x303030 : 0xDDDDDD }
            return document(x, y)
        }
    }
    #expect(stitcher.append(frame(0, thumb: 0)) == .appended)
    #expect(stitcher.append(frame(0, thumb: 5)) == .unchanged)
    #expect(stitcher.append(frame(60, thumb: 12)) == .appended)
    let beforeLimit = try #require(stitcher.result())
    #expect(stitcher.append(frame(72, thumb: 13)) == .limit)
    let result = try #require(stitcher.result())
    #expect(bytes(result) == bytes(beforeLimit))
    #expect(stitcher.pixelSize == CGSize(width: 240, height: 420))
}

@Test func snipStitcherDoesNotGuessAcrossMissingPagesWithSimilarLines() {
    let stitcher = SnipStitcher()
    #expect(stitcher.append(page(offset: 2000, pixel: document)) == .appended)
    // 每 15 行只相差几个像素。整页跳过时没有重叠，不能把近似段落当作接缝。
    for offset in [2360, 2361, 2363, 2365, 2367] {
        #expect(stitcher.append(page(offset: offset, pixel: document)) == .unmatched)
    }
    #expect(stitcher.append(page(offset: 2031, pixel: document)) == .appended)
    #expect(stitcher.pixelSize.height == 391)
}

@Test func snipStitcherReconstructsContinuousRetinaScroll() throws {
    let documentImage = page(width: 1200, height: 1760) { x, y in
        document((x % 480) / 2, y / 2)
    }
    let stitcher = SnipStitcher()
    for offset in stride(from: 0, through: 1000, by: 100) {
        let region = CGRect(x: 0, y: offset, width: 1200, height: 760)
        let frame = try #require(documentImage.cropping(to: region))
        #expect(stitcher.append(frame) == .appended)
        #expect(stitcher.pixelSize.height == CGFloat(offset + 760))
        let preview = try #require(stitcher.preview(maxSize: CGSize(width: 420, height: 930)))
        #expect(preview.width <= 420 && preview.height <= 930)
    }
    let result = try #require(stitcher.result())
    #expect(bytes(result) == bytes(documentImage))
}
