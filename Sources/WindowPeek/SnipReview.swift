import AppKit
import CoreImage
import UniformTypeIdentifiers

enum ReviewMode { case redact, table, text }

enum MaskStyle: String, CaseIterable { case solid = "实色遮挡", pixel = "马赛克", blur = "模糊" }

struct ScreenMask: Identifiable {
    let id = UUID()
    var category: String
    var rect: CGRect
    var enabled = true
    var pixels: CGImage?
    var darkInk = false
    var components: [CGFloat] {
        let rgb: [CGFloat] = darkInk ? [14,16,20] : [41,43,49]
        return rgb.map { $0 / 255 } + [1]
    }
    var ink: NSColor { NSColor(srgbRed:components[0],green:components[1],blue:components[2],alpha:1) }
}

struct ReviewCell: Equatable {
    var value: String
    var rect: CGRect?
}

enum ReviewEngine {
    // 首次加载 Vision 可能需要编译模型。每个进程至多用一张本地生成的样条预热一次，
    // 不读取剪贴板或屏幕，不缓存真实截图；实际请求仍使用原来的识别精度和语言设置。
    @MainActor private static var prepared = false
    @MainActor static func prepare() {
        guard !prepared, !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        prepared = true
        let size = CGSize(width:480,height:72)
        let sample = NSImage(size:size,flipped:false) { rect in
            NSColor.white.setFill(); rect.fill()
            ("星期五  Friday  123" as NSString).draw(at:CGPoint(x:16,y:14),
                withAttributes:[.font:NSFont.systemFont(ofSize:32),.foregroundColor:NSColor.black])
            return true
        }
        guard let image = sample.cgImage(forProposedRect:nil,context:nil,hints:nil) else { return }
        Task.detached(priority:.utility) {
            do { _ = try await SnipOCR.recognize(image:image,selection:bounds) }
            catch { NSLog("星期五：识别预热未完成，将在使用时重新加载。") }
        }
    }

    static let bounds = CGRect(x:0,y:0,width:1,height:1)
    static let categories = ["手机号码","电子邮箱","姓名","身份证号"]
    // 所有审校坐标统一以左上角为原点，避免显示缩放改变最终选区。
    static func flipped(_ box: CGRect) -> CGRect {
        CGRect(x:box.minX,y:1-box.maxY,width:box.width,height:box.height)
    }

    static func rows(_ document: SnipOCRDocument) -> [[SnipOCRDocument.Line]] {
        var result = [[SnipOCRDocument.Line]]()
        for line in document.lines {
            if let last = result.last?.first, abs(last.rect.midY-line.rect.midY) < min(last.rect.height,line.rect.height)*0.55 {
                result[result.count-1].append(line)
            } else { result.append([line]) }
        }
        return result
    }

    static func detect(_ doc: SnipOCRDocument, keyword: String? = nil) -> [ScreenMask] {
        let patterns = keyword.map { [("关键词",NSRegularExpression.escapedPattern(for:$0))] } ?? [
            ("手机号码", #"(?<!\d)(?:\+?86[ -]?)?1[3-9]\d[ -]?\d{4}[ -]?\d{4}(?!\d)"#),
            ("电子邮箱", #"[a-z0-9._%+\-]+\s*[@＠]\s*[a-z0-9.\-]+\.[a-z]{2,}"#),
            ("身份证号", #"(?<!\d)[1-9]\d{16}[\dX](?!\d)"#),
            ("姓名", #"(?<=姓名[：:])\s*[\p{Han}]{2,4}"#)
        ]
        var found = [ScreenMask]()
        func add(_ kind:String, _ area:CGRect) {
            let box = flipped(area.insetBy(dx:-area.height*0.2,dy:-area.height*0.14)).intersection(bounds)
            guard !box.isEmpty else { return }
            found.append(ScreenMask(category:kind,rect:box,enabled:kind != "姓名"))
        }
        for (kind,pattern) in patterns {
            guard !pattern.isEmpty, let regex = try? NSRegularExpression(pattern:pattern,options:.caseInsensitive) else { continue }
            for line in doc.lines {
                for match in regex.matches(in:line.text,range:NSRange(location:0,length:line.text.utf16.count)) {
                    let range = NSRange(location:line.start+match.range.location,length:match.range.length)
                    add(kind,line.highlight(range) ?? line.rect)
                }
            }
        }
        // 姓名只按显式标题推断，默认不选中，避免把普通中文短语当作姓名。
        if keyword == nil, let header = doc.lines.first(where:{ $0.text == "姓名" }) {
            for line in doc.lines where line.rect.midY < header.rect.minY &&
                abs(line.rect.minX-header.rect.minX) < 0.04 && line.text.range(of:#"^[\p{Han}]{2,4}$"#,options:.regularExpression) != nil {
                add("姓名",line.rect)
            }
        }
        return found
    }

    static func table(_ document: SnipOCRDocument) -> [[ReviewCell]] {
        let all = rows(document)
        let tabular = all.filter { $0.count > 1 }
        guard !tabular.isEmpty else { return all.map { $0.map { ReviewCell(value:$0.text,rect:flipped($0.rect)) } } }
        // 用最常见列数的行确定列位置，遇到空单元格按距列首的距离保留空位。
        let counts = Dictionary(grouping:tabular,by:\.count).mapValues(\.count)
        let columns = counts.keys.max { (counts[$0]!, $0) < (counts[$1]!, $1) } ?? 1
        let anchors = tabular.first { $0.count == columns }!.map { $0.rect.minX }
        // 多列行只用于估计列锚点。保留表内所有行及等距对齐的首尾稀疏行，排除选区里的独立标题。
        guard var first = all.firstIndex(where: { $0.count > 1 }),
              var last = all.lastIndex(where: { $0.count > 1 }) else { return [] }
        let pitches = zip(tabular, tabular.dropFirst()).map { $0[0].rect.midY - $1[0].rect.midY }.sorted()
        let pitch = pitches.isEmpty ? tabular[0][0].rect.height * 2.5 : pitches[(pitches.count-1)/2]
        func adjacent(_ i: Int, to j: Int) -> Bool {
            let cell = all[i][0], reference = all[j][0]
            let gap = abs(cell.rect.midY - reference.rect.midY)
            // 独立标题常与首列左对齐，却跨过下一列。仅在表外判断跨列，表内单元格一律保留。
            guard gap <= pitch * 1.35, cell.rect.height <= reference.rect.height * 1.4,
                  let column = anchors.firstIndex(where: { abs($0-cell.rect.minX) < max(0.015,cell.rect.height*0.65) })
            else { return false }
            return column+1 == columns || cell.rect.maxX <= anchors[column+1]
        }
        while first > 0 && adjacent(first-1,to:first) { first -= 1 }
        while last+1 < all.count && adjacent(last+1,to:last) { last += 1 }
        return all[first...last].map { row in
            var cells = Array(repeating:ReviewCell(value:""),count:columns)
            for (i,line) in row.enumerated() {
                let index = row.count == columns ? i : anchors.indices.min {
                    abs(anchors[$0]-line.rect.minX) < abs(anchors[$1]-line.rect.minX)
                } ?? 0
                if !cells[index].value.isEmpty { cells[index].value += " " }
                cells[index].value += line.text
                cells[index].rect = (cells[index].rect ?? .null).union(flipped(line.rect))
            }
            return cells
        }
    }

    enum Format { case markdown, csv, tsv }
    static func encoded(_ cells:[[ReviewCell]],_ format:Format) -> String {
        var lines = [String]()
        for (index,row) in cells.enumerated() {
            let values = row.map { cell -> String in
                var value = cell.value
                if format == .markdown {
                    return value.replacingOccurrences(of:"\\",with:"\\\\").replacingOccurrences(of:"|",with:"\\|")
                        .replacingOccurrences(of:"\n",with:"<br>")
                }
                // 避免外部截图中的公式在电子表格中自动执行。
                if let first = value.trimmingCharacters(in:.whitespacesAndNewlines).first, "=+-@".contains(first), Double(value) == nil {
                    value = "'" + value
                }
                if format == .csv { return "\"" + value.replacingOccurrences(of:"\"",with:"\"\"") + "\"" }
                return value.components(separatedBy:CharacterSet(charactersIn:"\n\t\r")).joined(separator:" ")
            }
            if format == .markdown {
                lines.append("| " + values.joined(separator:" | ") + " |")
                if index == 0 { lines.append("|" + String(repeating:" --- |",count:values.count)) }
            } else { lines.append(values.joined(separator:format == .csv ? "," : "\t")) }
        }
        return lines.joined(separator:format == .csv ? "\r\n" : "\n")
    }

    private static let context = CIContext(options:[.cacheIntermediates:false])
    static func texture(_ image:CGImage,_ mask:ScreenMask,_ style:MaskStyle) -> CGImage? {
        guard style != .solid else { return nil }
        let rect = mask.rect.applying(.init(scaleX:CGFloat(image.width),y:CGFloat(image.height))).integral
        guard let crop = image.cropping(to:rect) else { return nil }
        let source = CIImage(cgImage:crop)
        let filter = style == .pixel ? "CIPixellate" : "CIGaussianBlur"
        let result = source.clampedToExtent().applyingFilter(filter,parameters:[
            style == .pixel ? kCIInputScaleKey : kCIInputRadiusKey: style == .pixel ? 16 : 12
        ])
        return context.createCGImage(result,from:source.extent)
    }

    // 后处理也在后台执行，长图识别后不会占住主线程。
    static func analyze(_ image: CGImage) async throws -> (document: SnipOCRDocument, table: [[ReviewCell]], masks: [ScreenMask]) {
        let doc = try await recognize(image)
        try Task.checkCancellation()
        let cells = table(doc)
        try Task.checkCancellation()
        return (doc, cells, detect(doc))
    }

    static func recognize(_ image:CGImage) async throws -> SnipOCRDocument {
        // 长图按原始分辨率分段识别，重叠区域只接收中心点属于当前段的文本。
        let height = CGFloat(image.height), stride = 3000
        var lines = [SnipOCRDocument.Line]()
        for y in Swift.stride(from:0,to:image.height,by:stride) {
            try Task.checkCancellation()
            let start = CGFloat(max(0,y-90)), end = CGFloat(min(image.height,y+stride+90))
            guard let part = image.cropping(to:CGRect(x:0,y:start,width:CGFloat(image.width),height:end-start)) else { throw SnipOCR.Failure.crop }
            let box = CGRect(x:0,y:1-end/height,width:1,height:(end-start)/height)
            let page = try await SnipOCR.recognize(image:part,selection:box)
            lines += page.lines.filter { line in
                let mid = (1-line.rect.midY)*height
                return mid >= CGFloat(y) && mid < CGFloat(y+stride)
            }
        }
        return SnipOCRDocument(lines)
    }
}

@MainActor final class ReviewModel: ObservableObject {
    let image: CGImage
    @Published var mode: ReviewMode
    @Published var masks = [ScreenMask]()
    @Published var style = MaskStyle.solid
    @Published var white = false
    @Published var manual = false
    @Published var focusedMask: UUID?
    @Published var preparing = false
    @Published var retry = 0
    @Published var failed = false
    @Published var keyword = ""
    @Published var cells = [[ReviewCell]]()
    @Published var active: IndexPath?
    @Published var text = ""
    @Published var busy = true
    @Published var status = ""
    @Published var undo = [[[ReviewCell]]]()
    @Published var redo = [[[ReviewCell]]]()
    private var doc = SnipOCRDocument()
    private var task: Task<Void,Never>?
    var selected: [ScreenMask] { masks.filter(\.enabled) }
    var highlight: CGRect? {
        guard let active,cells.indices.contains(active[0]),cells[active[0]].indices.contains(active[1]) else { return nil }
        return cells[active[0]][active[1]].rect
    }
    init(_ image: CGImage, mode:ReviewMode) { self.image = image; self.mode = mode }
    private var recognized = false
    func manualOnly() {
        recognized = true
        retry += 1
        busy = false; failed = false; status = ""; manual = true
    }
    func run() async {
        guard !recognized else { return }
        busy = true; failed = false; status = ""
        let reminder = Task { [weak self] in
            try await Task.sleep(for: .seconds(2))
            guard self?.recognized == false else { return }
            self?.status = "正在加载本机识别模型，可取消后重试。"
        }
        defer { reminder.cancel(); busy = false }
        do {
            let result = try await ReviewEngine.analyze(image)
            try Task.checkCancellation()
            guard !recognized else { return }
            doc = result.document
            text = doc.text; cells = result.table
            masks += result.masks
            focusedMask = selected.first?.id
            recognized = true
            textures()
            status = doc.lines.isEmpty ? "没有识别到文字，请检查选区。" : ""
        } catch {
            if !Task.isCancelled && !recognized { failed = true; status = "识别失败，请重试或重新框选。" }
        }
    }

    func cancelEffects() { task?.cancel() }
    func textures() {
        task?.cancel()
        preparing = style != .solid
        if masks.contains(where: { $0.pixels != nil }) {
            masks = masks.map { var item = $0; item.pixels = nil; return item }
        }
        guard style != .solid else { return }
        let snapshot = masks
        task = Task { [weak self,image,style] in
            defer { if !Task.isCancelled { self?.preparing = false } }
            for mask in snapshot {
                if Task.isCancelled { return }
                let part = await Task.detached { ReviewEngine.texture(image,mask,style) }.value
                guard !Task.isCancelled,let self,let i = self.masks.firstIndex(where:{ $0.id == mask.id }) else { return }
                self.masks[i].pixels = part
                if part == nil { self.status = "部分区域无法生成效果，已用实色遮挡。" }
            }
        }
    }
    func addKeyword() {
        let term = keyword.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !term.isEmpty else { return }
        let found = ReviewEngine.detect(doc,keyword:term)
        for item in found where !masks.contains(where:{ $0.rect == item.rect }) { masks.append(item) }
        status = "匹配 \(found.count) 处"; keyword = ""; textures()
    }
    func update(_ next:[[ReviewCell]]) {
        guard next != cells else { return }
        undo = Array(undo.suffix(19)) + [cells]; redo = []; cells = next
    }
    func restore(_ forward: Bool) {
        if forward,let value = redo.popLast() { undo.append(cells); cells = value }
        else if !forward,let value = undo.popLast() { redo.append(cells); cells = value }
        active = nil
    }
    func copy(_ value:String) {
        NSPasteboard.general.clearContents()
        status = NSPasteboard.general.setString(value,forType:.string) ? "已复制" : "无法复制"
    }
    func export() {
        let data = "\u{FEFF}" + ReviewEngine.encoded(cells,.csv)
        let dialog = NSSavePanel()
        dialog.allowedContentTypes = [.commaSeparatedText]; dialog.nameFieldStringValue = "识别表格.csv"
        dialog.level = NSWindow.Level(rawValue:NSWindow.Level.screenSaver.rawValue+1)
        NSApp.activate(ignoringOtherApps:true)
        dialog.begin { [weak self] result in
            guard let self, result == .OK, let url = dialog.url else { return }
            do { try data.write(to:url,atomically:true,encoding:.utf8); self.status = "已导出 CSV" }
            catch { self.status = error.localizedDescription }
        }
    }
}
