import AppKit
import CoreText
import Vision

struct SnipOCR {
    enum Failure: Error { case crop, unavailable }

    // 标注沿用截图的渲染路径。识别前再将马赛克覆盖成实色，避免从降采样图中读出文字。
    @MainActor static func source(bitmap: SnipBitmap, selection: CGRect, marks: [SnipMark]) throws -> CGImage {
        let geometry = bitmap.geometry
        guard let pixels = geometry.pixelRect(selection) else { throw Failure.crop }
        let masks = marks.filter { $0.tool == .mosaic }.map { SnipGeometry.rect(from: $0.start, to: $0.end) }
        let visible = marks.filter { $0.tool != .mosaic }
        guard let image = visible.isEmpty ? bitmap.image.cropping(to: pixels) : bitmap.crop(selection, marks: visible)
        else { throw Failure.crop }
        guard !masks.isEmpty else { return image }
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw Failure.crop }
        context.draw(image, in: CGRect(origin: .zero, size: pixels.size))
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        for rect in masks {
            let x = rect.minX * geometry.scaleX - pixels.minX
            let y = rect.minY * geometry.scaleY - (geometry.pixels.height - pixels.maxY)
            context.fill(CGRect(x: x, y: y, width: rect.width * geometry.scaleX,
                                height: rect.height * geometry.scaleY).integral)
        }
        guard let result = context.makeImage() else { throw Failure.crop }
        return result
    }

    // 非隔离的异步入口，Vision 同步识别和位置计算都放在后台执行。
    static func recognize(image: CGImage, selection: CGRect) async throws -> SnipOCRDocument {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let supported = try request.supportedRecognitionLanguages()
            let languages = ["zh-Hans", "zh-Hant", "en-US"].filter { supported.contains($0) }
            if !languages.isEmpty { request.recognitionLanguages = languages }
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
            try Task.checkCancellation()
            guard let results = request.results else { throw Failure.unavailable }
            let lines = results.compactMap { observation -> SnipOCRDocument.Line? in
                guard let text = observation.topCandidates(1).first?.string, !text.isEmpty else { return nil }
                let box = observation.boundingBox
                let rect = CGRect(x: selection.minX + box.minX * selection.width,
                                  y: selection.minY + box.minY * selection.height,
                                  width: box.width * selection.width, height: box.height * selection.height)
                    .intersection(selection)
                guard !rect.isEmpty else { return nil }
                return .init(text, rect: rect)
            }
            return SnipOCRDocument(lines)
        } onCancel: {
            request.cancel()
        }
    }
}

struct SnipOCRDocument {
    struct Line {
        let text: String
        let rect: CGRect
        // 每个字形簇共用一个边界，不能从 emoji 或组合字符的中间截断。
        let offsets: [Int]
        let stops: [CGFloat]
        var start = 0
        var end: Int { start + text.utf16.count }

        init(_ text: String, rect: CGRect) {
            self.text = text
            self.rect = rect
            let font = CTFontCreateUIFontForLanguage(.system, 14, nil) ?? CTFontCreateWithName("Helvetica" as CFString, 14, nil)
            let attributed = NSAttributedString(string: text, attributes: [.font: font])
            let line = CTLineCreateWithAttributedString(attributed)
            let width = max(1, CTLineGetTypographicBounds(line, nil, nil, nil))
            offsets = text.indices.map { $0.utf16Offset(in: text) } + [text.utf16.count]
            stops = offsets.map { rect.minX + rect.width * CTLineGetOffsetForStringIndex(line, $0, nil) / width }
        }

        func index(at x: CGFloat) -> Int {
            let nearest = stops.indices.min { abs(stops[$0] - x) < abs(stops[$1] - x) } ?? 0
            return start + offsets[nearest]
        }

        func highlight(_ range: NSRange) -> CGRect? {
            let first = max(start, range.location), last = min(end, NSMaxRange(range))
            guard last > first, let i = offsets.firstIndex(of: first - start),
                  let j = offsets.firstIndex(of: last - start) else { return nil }
            return CGRect(x: stops[i], y: rect.minY, width: stops[j] - stops[i], height: rect.height).standardized
        }
    }

    let text: String
    let lines: [Line]

    init(_ recognized: [Line] = []) {
        // 从上到下按行分组，同一行不同文本框按横向位置排列。保留明显的段间空白。
        var rows = [[Line]]()
        for line in recognized.sorted(by: { $0.rect.midY > $1.rect.midY }) {
            if let row = rows.last?.first,
               abs(row.rect.midY - line.rect.midY) < min(row.rect.height, line.rect.height) * 0.5 {
                rows[rows.count - 1].append(line)
            } else {
                rows.append([line])
            }
        }
        var text = "", lines = [Line]()
        for row in rows {
            for (i, var line) in row.sorted(by: { $0.rect.minX < $1.rect.minX }).enumerated() {
                if let previous = lines.last?.rect {
                    let gap = previous.minY - line.rect.maxY
                    let paragraph = gap > max(previous.height, line.rect.height)
                    text += i > 0 ? " " : (paragraph ? "\n\n" : "\n")
                }
                line.start = text.utf16.count
                text += line.text
                lines.append(line)
            }
        }
        self.text = text
        self.lines = lines
    }

    func line(at point: CGPoint) -> Line? {
        func distance(_ line: Line) -> CGFloat {
            let rect = line.rect
            let dx = max(0, rect.minX - point.x, point.x - rect.maxX)
            let dy = max(0, rect.minY - point.y, point.y - rect.maxY)
            return dx * dx + dy * dy * 16
        }
        return lines.min { distance($0) < distance($1) }
    }
}

struct SnipOCRDraft {
    private var originalLines = ""
    private var merged = ""

    mutating func join(_ text: String) -> String {
        originalLines = text
        // 只合并段内断行，保留段落边界及空白稿。
        merged = text.components(separatedBy: "\n\n").map { paragraph in
            var result = ""
            for line in paragraph.components(separatedBy: .newlines) {
                let part = line.trimmingCharacters(in: .whitespaces)
                if let last = result.last, let first = part.first, last.isASCII, first.isASCII,
                   !last.isWhitespace, last != "-", !",.!?:;)".contains(first) {
                    result += " "
                }
                result += part
            }
            return result
        }.joined(separator: "\n\n")
        return merged
    }

    func split(_ text: String) -> String {
        // 已修改合并稿时不能覆盖校对过的内容，按中文句号重新断句。
        if text == merged { return originalLines }
        return text.replacingOccurrences(of: "。(?!\\n|$)", with: "。\n", options: .regularExpression)
    }
}
