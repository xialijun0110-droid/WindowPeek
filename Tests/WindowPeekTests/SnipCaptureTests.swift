import AppKit
import ScreenCaptureKit
import Testing
@testable import WindowPeek

struct SnipCaptureTests {
    @Test func onlyCompleteScreenFramesAreConvertedAndExported() throws {
        var buffer: CVPixelBuffer?
        let created = CVPixelBufferCreate(nil, 160, 96, kCVPixelFormatType_32BGRA, nil, &buffer)
        try #require(created == kCVReturnSuccess)
        let pixels = try #require(buffer)
        CVPixelBufferLockBaseAddress(pixels, [])
        if let base = CVPixelBufferGetBaseAddress(pixels) {
            memset(base, 255, CVPixelBufferGetBytesPerRow(pixels) * 96)
        }
        CVPixelBufferUnlockBaseAddress(pixels, [])
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixels, formatDescriptionOut: &format)
        var time = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pixels,
            formatDescription: try #require(format), sampleTiming: &time, sampleBufferOut: &sample)
        let frame = try #require(sample)
        let attachments = try #require(CMSampleBufferGetSampleAttachmentsArray(frame, createIfNecessary: true))
        let metadata = try #require((attachments as NSArray).firstObject as? NSMutableDictionary)
        metadata[SCStreamFrameInfo.status.rawValue] = SCFrameStatus.idle.rawValue
        #expect(try SnipScreenFrames.completeFrame(frame) == nil)
        metadata[SCStreamFrameInfo.status.rawValue] = SCFrameStatus.complete.rawValue
        let image = try #require(try SnipScreenFrames.completeFrame(frame))
        let data = try #require(SnipController.pngData(image))
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let result = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(result.width == 160 && result.height == 96)
    }

    @Test func displayCropUsesLocalTopLeftWithRetinaPixelRounding() throws {
        let screen = CGRect(x: -1440, y: 250, width: 1440, height: 900)
        let backing = CGSize(width: 2880, height: 1800)
        let rect = CGRect(x: -1280.5, y: 365.5, width: 432, height: 356.5)
        let crop = try #require(SnipCaptureRegion(selection: rect, screen: screen, backing: backing))
        #expect(crop.sourceRect == CGRect(x: 159.5, y: 428, width: 432, height: 356.5))
        #expect(crop.pixels == CGSize(width: 864, height: 713))
        #expect(SnipCaptureRegion(selection: screen, screen: screen, backing: screen.size)?.sourceRect ==
                CGRect(origin: .zero, size: screen.size))
        #expect(SnipCaptureRegion(selection: rect.offsetBy(dx: -200, dy: 0), screen: screen, backing: backing) == nil)
        #expect(SnipCaptureRegion(selection: CGRect(x: -1200, y: 450, width: 23, height: 120),
                                  screen: screen, backing: backing) == nil)
    }

    @Test @MainActor func actionsDoNotOverlapAnnotationBarAtAnyEdge() {
        for screenSize in [CGSize(width: 1440, height: 900), CGSize(width: 320, height: 480)] {
            let screen = SnipGeometry(size: screenSize, pixels: screenSize)
            let bar = SnipToolbar(availableWidth: screenSize.width) { _ in }
            for box in [screen.bounds, CGRect(x: 0, y: 0, width: 72, height: 120),
                        CGRect(x: 10, y: screenSize.height - 80, width: 30, height: 80),
                        CGRect(x: screenSize.width - 56, y: 90, width: 56, height: 40)] {
                let tools = screen.toolbarFrame(for: box, natural: bar.naturalSize)
                let actions = screen.actionsFrame(for: box, toolbar: tools, natural: SnipSelectionActions.naturalSize)
                #expect(screen.bounds.contains(actions))
                #expect(!tools.intersects(actions))
                if box == screen.bounds { #expect(actions.maxY == box.maxY - 10) }
            }
        }
    }

    @Test @MainActor func longCaptureCannotBypassAnAnnotation() throws {
        var chosen = [SnipSelectionActions.Action]()
        let actions = SnipSelectionActions { chosen.append($0) }
        let buttons = actions.subviews.compactMap { $0 as? NSButton }
        let ocr = try #require(buttons.first { $0.title.contains("识别文字") })
        let scroll = try #require(buttons.first { $0.title.contains("滚动截图") })
        let size = CGSize(width: 1200, height: 704)
        #expect(buttons.allSatisfy { $0.image != nil && $0.acceptsFirstMouse(for: nil) })
        actions.update(pixels: size, annotated: true)
        #expect(!scroll.isEnabled && ocr.isEnabled)
        actions.update(pixels: CGSize(width: 40, height: 634), annotated: false)
        #expect(!scroll.isEnabled && ocr.isEnabled)
        actions.update(pixels: size, annotated: false)
        ocr.performClick(nil)
        scroll.performClick(nil)
        #expect(chosen == [.recognize, .scroll])
    }

    @Test func cancelledFrameCannotSeedTheNextLongImage() async throws {
        let buffer = SnipLongBuffer()
        let context = try #require(CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                                            space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try #require(context.makeImage())
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await buffer.append(image)
        }
        do { _ = try await task.value; Issue.record("应忽略已取消的帧") }
        catch is CancellationError {}
        let empty = await buffer.snapshot()
        #expect(empty.0 == nil)
        let (change, size, preview) = try await buffer.append(image)
        #expect(change == .appended && size == CGSize(width: 200, height: 100) && preview != nil)
        let (duplicate, _, next) = try await buffer.append(image)
        #expect(duplicate == .unchanged && next == nil)
    }
}
