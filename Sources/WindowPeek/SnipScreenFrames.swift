import AppKit
import ScreenCaptureKit
import VideoToolbox

typealias SnipFrames = AsyncThrowingStream<CGImage, Error>

struct SnipFrameFeed {
    let frames: SnipFrames
    let stop: @MainActor () -> Void
}

/// 选区和屏幕均为全局 AppKit 坐标。SCStream 的输入以当前显示器左上角为原点，单位仍然是点。
struct SnipCaptureRegion {
    let sourceRect: CGRect
    let pixels: CGSize

    init?(selection: CGRect, screen: CGRect, backing: CGSize) {
        guard !screen.isEmpty, screen.contains(selection), !selection.isEmpty else { return nil }
        let local = selection.offsetBy(dx: -screen.minX, dy: -screen.minY)
        let geometry = SnipGeometry(size: screen.size, pixels: backing)
        guard let pixelRect = geometry.pixelRect(local), pixelRect.width >= 48, pixelRect.height >= 64 else { return nil }
        pixels = pixelRect.size
        sourceRect = CGRect(x: pixelRect.minX / geometry.scaleX, y: pixelRect.minY / geometry.scaleY,
                            width: pixels.width / geometry.scaleX, height: pixels.height / geometry.scaleY)
    }
}

final class SnipScreenFrames: NSObject, SCStreamOutput, SCStreamDelegate {
    enum Failure: Error { case unavailable, invalidFrame }
    private let continuation: SnipFrames.Continuation

    private init(_ continuation: SnipFrames.Continuation) {
        self.continuation = continuation
    }

    @MainActor static func open(screen: NSScreen, rect: CGRect) async throws -> SnipFrameFeed {
        guard CGPreflightScreenCaptureAccess(),
              let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
              let region = SnipCaptureRegion(selection: rect, screen: screen.frame,
                                             backing: screen.convertRectToBacking(screen.frame).size)
        else { throw Failure.unavailable }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        try Task.checkCancellation()
        guard let display = content.displays.first(where: { $0.displayID == id }),
              let app = content.applications.first(where: { $0.processID == ProcessInfo.processInfo.processIdentifier })
        else { throw Failure.unavailable }

        // 排除本进程的遮罩和浮窗，防止小屏幕上预览压进选区后被反复截入。
        let filter = SCContentFilter(display: display, excludingApplications: [app], exceptingWindows: [])
        let config = SCStreamConfiguration()
        config.sourceRect = region.sourceRect
        config.width = Int(region.pixels.width)
        config.height = Int(region.pixels.height)
        config.showsCursor = false
        config.capturesAudio = false
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.colorSpaceName = CGColorSpace.sRGB
        config.minimumFrameInterval = CMTime(value: 1, timescale: 16)
        config.queueDepth = 4
        // 最多排队一帧，拼接落后时舍弃中间帧，避免积压 IOSurface。
        let (frames, continuation) = SnipFrames.makeStream(bufferingPolicy: .bufferingNewest(1))
        let sink = SnipScreenFrames(continuation)
        let stream = SCStream(filter: filter, configuration: config, delegate: sink)
        try stream.addStreamOutput(sink, type: .screen, sampleHandlerQueue:
            DispatchQueue(label: "WindowPeek.snip.frames", qos: .userInitiated))
        try await stream.startCapture()
        return SnipFrameFeed(frames: frames) {
            continuation.finish()
            try? stream.removeStreamOutput(sink, type: .screen)
            stream.stopCapture(completionHandler: nil)
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        continuation.finish(throwing: error)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen else { return }
        do {
            if let image = try Self.completeFrame(sample) { continuation.yield(image) }
        } catch {
            continuation.finish(throwing: error)
        }
    }

    static func completeFrame(_ sample: CMSampleBuffer) throws -> CGImage? {
        guard sample.isValid,
              let metadata = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let status = metadata.first?[.status] as? Int, status == SCFrameStatus.complete.rawValue,
              let buffer = sample.imageBuffer else { return nil }
        var image: CGImage?
        guard VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image) == noErr, let image else {
            throw Failure.invalidFrame
        }
        return image
    }
}
