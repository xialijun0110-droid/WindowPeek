import AppKit

enum PinTransform: CaseIterable {
    case rotateLeft, rotateRight, flipHorizontal, flipVertical, grayscale
    static let maxPixels = 64_000_000

    var title: String {
        switch self {
        case .rotateLeft: "向左旋转 90°"
        case .rotateRight: "向右旋转 90°"
        case .flipHorizontal: "水平翻转"
        case .flipVertical: "垂直翻转"
        case .grayscale: "灰度"
        }
    }

    func apply(to image: NSImage) -> NSImage? {
        let size = image.size
        guard size.width > 0, size.height > 0, size.width * size.height <= CGFloat(Self.maxPixels),
              let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              source.width > 0, source.height > 0, source.width <= Self.maxPixels / source.height else { return nil }

        // 在原始像素上做变换，贴图的显示缩放和屏幕倍率都不影响导出清晰度。
        let rotates = self == .rotateLeft || self == .rotateRight
        let width = rotates ? source.height : source.width
        let height = rotates ? source.width : source.height
        let rgb = source.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpaceCreateDeviceRGB()
        let space = self == .grayscale ? CGColorSpaceCreateDeviceGray() : rgb
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * (space.numberOfComponents + 1), space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        switch self {
        case .rotateLeft:
            context.translateBy(x: CGFloat(width), y: 0)
            context.rotate(by: .pi / 2)
        case .rotateRight:
            context.translateBy(x: 0, y: CGFloat(height))
            context.rotate(by: -.pi / 2)
        case .flipHorizontal:
            context.translateBy(x: CGFloat(width), y: 0)
            context.scaleBy(x: -1, y: 1)
        case .flipVertical:
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: 1, y: -1)
        case .grayscale:
            break
        }
        context.interpolationQuality = .none
        context.setBlendMode(.copy)
        context.draw(source, in: CGRect(x: 0, y: 0, width: source.width, height: source.height))
        guard let result = context.makeImage() else { return nil }
        return NSImage(cgImage: result, size: rotates ? CGSize(width: size.height, height: size.width) : size)
    }
}
