import CoreGraphics
import Foundation

/// 在同一条后台队列串行使用。以最近一次成功拼接的帧为基准，丢帧后可滚回重试。
final class SnipStitcher {
    enum Change { case appended, unchanged, unmatched, limit }

    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
    private let maxPixels: Int
    private var surface: CGContext?
    private var previous: Sample?
    private var pixels = Data()

    // 32 MP 的 BGRA 成图约 122 MiB。只保留一张绘图缓冲、两组稀疏样本和成图。
    init(maxPixels: Int = 32_000_000) {
        self.maxPixels = maxPixels
    }

    var pixelSize: CGSize {
        guard let surface else { return .zero }
        return CGSize(width: surface.width, height: pixels.count / surface.bytesPerRow)
    }

    func append(_ image: CGImage) -> Change {
        let w = image.width, h = image.height
        if let surface, w != surface.width || h != surface.height { return .unmatched }
        guard w >= 16, h >= 32 else { return .unmatched }
        guard w <= 16_384, h <= 16_384, w * h <= maxPixels else { return .limit }
        if surface == nil {
            surface = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: Self.colorSpace, bitmapInfo: Self.bitmapInfo)
            surface?.setBlendMode(.copy)
        }
        guard let surface, let address = surface.data else { return .limit }
        surface.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let bytes = UnsafeRawBufferPointer(start: address, count: surface.bytesPerRow * h)
        let sample = Sample(bytes, width: w, height: h)
        if let previous {
            guard let match = sample.align(to: previous) else { return .unmatched }
            if match.shift == 0 { return .unchanged }
            let newHeight = pixels.count / surface.bytesPerRow + match.shift
            guard newHeight <= 65_535, w * newHeight <= maxPixels else { return .limit }

            // CGImage 的像素行自上而下。在重叠区内切换帧，旧底栏随尾部一起替换，新顶栏不进入成图。
            let start = (newHeight - h + match.seam) * surface.bytesPerRow
            pixels.replaceSubrange(start..., with: bytes[(match.seam * surface.bytesPerRow)...])
        } else {
            pixels = Data(bytes)
        }
        previous = sample
        return .appended
    }

    func result() -> CGImage? {
        guard let surface, !pixels.isEmpty, let provider = CGDataProvider(data: pixels as CFData) else { return nil }
        return CGImage(width: surface.width, height: pixels.count / surface.bytesPerRow, bitsPerComponent: 8,
                       bitsPerPixel: 32, bytesPerRow: surface.bytesPerRow, space: Self.colorSpace,
                       bitmapInfo: CGBitmapInfo(rawValue: Self.bitmapInfo), provider: provider, decode: nil,
                       shouldInterpolate: true, intent: .defaultIntent)
    }

    func preview(maxSize: CGSize) -> CGImage? {
        let size = pixelSize
        guard size.width > 0, size.height > 0, maxSize.width >= 1, maxSize.height >= 1 else { return nil }
        let scale = min(1, maxSize.width / size.width, maxSize.height / size.height)
        let w = max(1, Int(size.width * scale)), h = max(1, Int(size.height * scale))
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: Self.colorSpace, bitmapInfo: Self.bitmapInfo),
              let destination = context.data?.assumingMemoryBound(to: UInt32.self) else { return nil }
        // 只采样缩略图需要的像素，避免每更新一次预览都创建一份全长快照。
        let width = Int(size.width), height = Int(size.height)
        pixels.withUnsafeBytes { raw in
            let source = raw.bindMemory(to: UInt32.self)
            for y in 0..<h {
                let row = ((y * 2 + 1) * height / (h * 2)) * width
                for x in 0..<w {
                    destination[y * w + x] = source[row + (x * 2 + 1) * width / (w * 2)]
                }
            }
        }
        return context.makeImage()
    }

    private struct Sample {
        /// 每个物理像素行都采样，横向跳过两边滚动条。保留行内分布，避免等长文字行仅凭亮度和误配。
        private struct Row {
            let left: Int
            let right: Int
            let contrast: Int

            func resembles(_ other: Row, tolerance: Int) -> Bool {
                abs(left - other.left) + abs(right - other.right) <= tolerance
            }
        }

        private let columns: Int
        private let values: [UInt8]
        private let rows: [Row]

        init(_ bytes: UnsafeRawBufferPointer, width: Int, height: Int) {
            let margin = min(36, width / 12)
            let span = width - margin * 2
            let count = min(span, 128)
            let offsets = (0..<count).map { (margin + $0 * span / count) * 4 }
            var values = [UInt8](repeating: 0, count: count * height)
            var rows = [Row]()
            rows.reserveCapacity(height)
            for y in 0..<height {
                var left = 0, right = 0, low = 255, high = 0
                let start = y * width * 4
                for x in 0..<count {
                    let offset = start + offsets[x]
                    let value = (Int(bytes[offset]) + 2 * Int(bytes[offset + 1]) + Int(bytes[offset + 2])) / 4
                    values[y * count + x] = UInt8(value)
                    if x < count / 2 { left += value } else { right += value }
                    low = min(low, value)
                    high = max(high, value)
                }
                rows.append(Row(left: left, right: right, contrast: high - low))
            }
            self.columns = count
            self.values = values
            self.rows = rows
        }

        private func distance(_ y: Int, _ old: Sample, _ oldY: Int) -> Int {
            var sum = 0
            let a = y * columns, b = oldY * columns
            for x in 0..<columns {
                let difference = abs(Int(values[a + x]) - Int(old.values[b + x]))
                sum += min(80, max(0, difference - 2))
            }
            return sum
        }

        func align(to old: Sample) -> (shift: Int, seam: Int)? {
            let rowTolerance = max(12, columns / 3)
            let changes = rows.indices.map { distance($0, old, $0) }
            let changed = changes.indices.filter { changes[$0] >= rowTolerance }
            guard let top = changed.first, let bottom = changed.last else { return (0, 0) }
            let end = bottom + 1
            let maxShift = end - top - max(12, rows.count / 6)
            guard maxShift > 0 else { return nil }

            // 先用分散的变化行筛选所有正负位移，再对少数候选逐像素行复核。
            // 空行也参与复核，但不单独作为有内容的锚点。
            let anchors = changed.filter { y in
                rows[y].contrast >= 10 || abs(rows[y].left - rows[max(0, y - 1)].left) > columns
            }
            guard anchors.count >= 3 else { return nil }
            let step = max(1, anchors.count / 80)
            let probes = stride(from: 0, to: anchors.count, by: step).map { anchors[$0] }
            var candidates = [(shift: Int, score: Double)]()
            for shift in -maxShift...maxShift where shift != 0 {
                var tested = 0, matches = 0
                for y in probes {
                    let baseline = y + shift
                    guard baseline >= top, baseline < end else { continue }
                    tested += 1
                    if rows[y].resembles(old.rows[baseline], tolerance: columns * 2) { matches += 1 }
                }
                if matches >= 3, matches * 2 >= tested {
                    candidates.append((shift, Double(matches) / Double(tested) + Double(matches) / 500))
                }
            }
            var accepted = [(shift: Int, error: Double)]()
            for candidate in candidates.sorted(by: { $0.score > $1.score }).prefix(10) {
                let offset = candidate.shift
                let overlap = max(top, top - offset)..<min(end, end - offset)
                // 接受小范围的光标或动画变动，但拒绝每行仅差几个像素的重复段落。
                let allowedMismatches = max(2, overlap.count / 10)
                var error = 0, change = 0, mismatchedRows = 0
                for y in overlap {
                    let residual = distance(y, old, y + offset)
                    error += residual
                    if residual > rowTolerance {
                        mismatchedRows += 1
                        if mismatchedRows > allowedMismatches { break }
                    }
                    change += changes[y] + changes[y + offset]
                }
                // 与原地不动的误差比较，避免大片空白背景抬高匹配度。
                guard change > columns * 4, mismatchedRows <= allowedMismatches else { continue }
                let relative = 2 * Double(error) / Double(change)
                if relative < 0.23 { accepted.append((offset, relative)) }
            }
            guard let best = accepted.min(by: { $0.error < $1.error }), best.shift > 0 else { return nil }
            // 等周期列表可能同时符合多个位移，保留上次结果等待更明确的画面。
            let margin = best.error == 0 ? 0 : 0.025
            guard !accepted.contains(where: { $0.shift != best.shift && $0.error <= best.error + margin }) else { return nil }
            let center = (top + end - best.shift) / 2
            // 避免接缝穿过变化的局部内容。优先从重叠区中部一致的行切换。
            for distanceFromCenter in 0..<((end - top - best.shift) / 2) {
                for y in [center - distanceFromCenter, center + distanceFromCenter] {
                    if distance(y, old, y + best.shift) == 0 { return (best.shift, y) }
                }
            }
            return (best.shift, center)
        }
    }
}
