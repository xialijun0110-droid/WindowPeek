import AppKit
import Vision
import PDFKit
import UniformTypeIdentifiers
import CoreImage

struct ToolProblem: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

enum WheelJob: String, Codable, CaseIterable {
    case convert = "格式转换", shrink = "图片压缩", resize = "调整尺寸", stamp = "添加水印"
    case station = "文件中转站", redact = "智能打码", ocr = "提取文字", cut = "智能抠图"
    case extract = "提取页面", split = "拆分 PDF", raster = "转为图片", reduce = "压缩 PDF", markdown = "转为 MD", merge = "合并 PDF"
    case path = "复制路径", folder = "在访达显示", copy = "复制文件", zip = "压缩归档", duplicate = "创建副本", rename = "批量命名", info = "查看信息", voice = "录音转文字"
    var icon: String {
        switch self {
        case .convert: "arrow.triangle.2.circlepath"
        case .shrink, .reduce: "arrow.down.right.and.arrow.up.left"
        case .resize: "arrow.up.left.and.arrow.down.right"
        case .stamp: "drop"
        case .station: "tray.full"
        case .redact: "eye.slash"
        case .ocr: "text.viewfinder"
        case .cut: "person.crop.rectangle"
        case .extract: "doc.on.doc"
        case .split: "scissors"
        case .raster: "photo.on.rectangle"
        case .markdown: "doc.text"
        case .merge: "doc.on.doc.fill"
        case .path: "link"
        case .folder: "folder"
        case .copy: "doc.on.doc"
        case .zip: "doc.zipper"
        case .duplicate: "plus.square.on.square"
        case .rename: "pencil"
        case .info: "info.circle"
        case .voice: "waveform"
        }
    }
    var action: String {
        switch self {
        case .shrink, .reduce: "开始压缩"
        case .merge: "合并 PDF"
        case .extract, .ocr: "开始提取"
        case .split: "开始拆分"
        case .convert, .raster, .markdown: "开始转换"
        default: "开始处理"
        }
    }
    var image: Bool { [.shrink,.convert,.resize,.redact,.cut,.stamp].contains(self) }
}

enum WheelKind: String, CaseIterable {
    case image = "图片", pdf = "PDF", document = "文档", media = "音视频", folder = "文件夹"
    static func kind(of urls: [URL]) -> Self {
        if urls.contains(where: \.hasDirectoryPath) { return .folder }
        let types = urls.map { UTType(filenameExtension: $0.pathExtension) ?? .data }
        if types.allSatisfy({ $0.conforms(to: .pdf) }) { return .pdf }
        if types.allSatisfy({ $0.conforms(to: .image) }) { return .image }
        if types.allSatisfy({ $0.conforms(to: .audiovisualContent) }) { return .media }
        return .document
    }
    var items: [WheelJob] {
        switch self {
        case .image: [.convert,.shrink,.resize,.stamp,.station,.redact,.ocr,.cut]
        case .pdf: [.extract,.split,.raster,.ocr,.station,.reduce,.markdown,.merge]
        default: [.path,.zip,.copy,self == .media ? .voice : .rename,.station,.duplicate,.folder,.info]
        }
    }
}

struct WheelInfo {
    var thumb: CGImage?
    var back: CGImage?
    var size = ""
    var bytes: Int64 = 0
    var pages = 0
    // 轮盘只显示类型和大小，完整像素尺寸留给参数页。文件夹不使用目录项的字节数冒充内容大小。
    var dialDetail: String?
    private static func summary(_ title:String, bytes:Int64) -> String {
        title + " · " + ByteCountFormatter.string(fromByteCount:bytes,countStyle:.file)
    }
    static func fetch(_ urls:[URL]) async -> Self {
        let load = Task.detached(priority:.userInitiated) { read(urls) }
        return await withTaskCancellationHandler { await load.value } onCancel: { load.cancel() }
    }
    static func read(_ urls: [URL]) -> Self {
        var value = Self()
        guard let first = urls.first else { return value }
        let kind = WheelKind.kind(of: urls)
        if kind == .folder {
            let folders = urls.filter(\.hasDirectoryPath).count
            value.size = folders == urls.count ? "文件夹" : "文件和文件夹"
            value.dialDetail = value.size
            return value
        }
        let ext = first.pathExtension.uppercased()
        value.size = ext.isEmpty ? "文件" : ext
        let label = urls.allSatisfy { $0.pathExtension.uppercased() == ext } ? value.size : kind.rawValue
        for url in urls {
            if Task.isCancelled { break }
            value.bytes += Int64((try? url.resourceValues(forKeys:[.fileSizeKey]).fileSize) ?? 0)
            if kind == .pdf,let doc = PDFDocument(url:url) {
                value.pages += doc.pageCount
                if value.back == nil,let page = doc.page(at:0) {
                    let thumb = page.thumbnail(of:CGSize(width:100,height:130),for:.mediaBox)
                        .cgImage(forProposedRect:nil,context:nil,hints:nil)
                    if value.thumb == nil { value.thumb = thumb } else { value.back = thumb }
                }
            }
        }
        value.dialDetail = summary(value.pages > 0 ? "共 \(value.pages) 页" : label,bytes:value.bytes)
        if kind == .image, let src = CGImageSourceCreateWithURL(first as CFURL,nil) {
            value.thumb = try? WheelWork.image(src, limit:360)
            if let props = CGImageSourceCopyPropertiesAtIndex(src,0,nil) as? [String: Any],
               let w = props[kCGImagePropertyPixelWidth as String], let h = props[kCGImagePropertyPixelHeight as String] {
                value.size += " · \(w) × \(h) 像素"
            }
        }
        return value
    }
}

struct WheelWork: Equatable {
    var job: WheelJob
    var files: [URL]
    var format = "JPEG"
    var quality = 0.80
    var width = 1280
    var input = ""
    var destination = "原文件夹"
    var keep = true

    var suffix: String {
        switch job {
        case .shrink,.reduce: "压缩"
        case .convert: "转换"
        case .stamp: "水印"
        case .resize: "缩放"
        case .redact: "打码"
        case .cut: "抠图"
        default: job.rawValue
        }
    }
    var ext: String { format == "JPEG" ? "jpg" : format.lowercased() }
    var supportsQuality: Bool { job.image && ["JPEG","HEIC"].contains(format) }
    static func image(_ src: CGImageSource, limit: Int = 16384) throws -> CGImage {
        guard let p = CGImageSourceCopyPropertiesAtIndex(src,0,nil) as? [String:Any],
              let w = p[kCGImagePropertyPixelWidth as String] as? Int, let h = p[kCGImagePropertyPixelHeight as String] as? Int,
              w > 0, h > 0, limit < 16384 || (max(w,h) <= 16384 && w <= 60_000_000 / h),
              let image = CGImageSourceCreateThumbnailAtIndex(src,0,[
                kCGImageSourceCreateThumbnailFromImageAlways:true, kCGImageSourceCreateThumbnailWithTransform:true,
                kCGImageSourceThumbnailMaxPixelSize:limit] as CFDictionary) else {
            throw ToolProblem("无法读取图片，或图片尺寸过大。")
        }
        return image
    }
    func transform(_ url: URL) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL,nil) else { throw ToolProblem("图片无法读取。") }
        let image = try Self.image(source)
        if job == .cut {
            let handler = VNImageRequestHandler(cgImage:image)
            let request = VNGenerateForegroundInstanceMaskRequest()
            try handler.perform([request])
            guard let result = request.results?.first else { throw ToolProblem("没有检测到前景主体。") }
            let mask = try result.generateMaskedImage(ofInstances: result.allInstances, from: handler, croppedToInstancesExtent: false)
            let cut = CIImage(cvPixelBuffer:mask)
            guard let result = CIContext().createCGImage(cut, from:cut.extent) else { throw ToolProblem("无法生成透明图片。") }
            return result
        }
        if ![.redact,.stamp,.resize].contains(job) { return image }
        let w = job == .resize ? width : image.width
        let h = max(1,Int(Double(image.height) * Double(w) / Double(image.width)))
        guard w > 0, w <= 16384, h <= 16384, w*h <= 60_000_000,
              let ctx = CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw ToolProblem("请减小目标尺寸。") }
        let frame = CGRect(x:0,y:0,width:w,height:h)
        ctx.interpolationQuality = .high
        ctx.draw(image,in:frame)
        if job == .stamp {
            guard !input.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { throw ToolProblem("请填写水印文字。") }
            let size = max(10, CGFloat(w) / max(23, CGFloat(input.count) * 1.25))
            let line = CTLineCreateWithAttributedString(NSAttributedString(string:input,attributes:[
                .font:NSFont.systemFont(ofSize:size,weight:.semibold),.foregroundColor:NSColor.white.withAlphaComponent(0.85)]))
            ctx.setShadow(offset:CGSize(width:0,height:-1),blur:size/10,color:CGColor(gray:0,alpha:0.9))
            ctx.textPosition = CGPoint(x:max(0,CGFloat(w)-CGFloat(CTLineGetTypographicBounds(line,nil,nil,nil))-size*0.7),y:size)
            CTLineDraw(line,ctx)
        } else if job == .redact {
            let faces = VNDetectFaceRectanglesRequest(), texts = VNRecognizeTextRequest()
            texts.recognitionLanguages = ["zh-Hans","en-US"]
            try VNImageRequestHandler(cgImage:image).perform([faces,texts])
            var boxes = faces.results?.map(\.boundingBox) ?? []
            for line in texts.results ?? [] {
                let s = line.topCandidates(1).first?.string ?? ""
                if s.range(of:#"\d[\d -]{5,}\d|[^\s@]+@[^\s@]+"#,options:.regularExpression) != nil { boxes.append(line.boundingBox) }
            }
            guard !boxes.isEmpty else { throw ToolProblem("未检出人脸、长数字或邮箱。请手动检查原图。") }
            ctx.setFillColor(CGColor(gray:0.12,alpha:1))
            for b in boxes { ctx.fill(VNImageRectForNormalizedRect(b,w,h).insetBy(dx:-3,dy:-3)) }
        }
        guard let output = ctx.makeImage() else { throw ToolProblem("图片渲染失败。") }
        return output
    }
    func encoded(_ cg: CGImage, as type: String? = nil) throws -> Data {
        let fmt = type ?? format
        if fmt == "WebP" { return try LosslessWebP.encode(cg) }
        let data = NSMutableData()
        let id: UTType = fmt == "PNG" ? .png : fmt == "HEIC" ? .heic : .jpeg
        guard let dest = CGImageDestinationCreateWithData(data,id.identifier as CFString,1,nil) else { throw ToolProblem("此设备无法编码 \(fmt)。") }
        CGImageDestinationAddImage(dest,cg,[kCGImageDestinationLossyCompressionQuality:quality,kCGImageDestinationBackgroundColor:CGColor(gray:1,alpha:1)] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw ToolProblem("\(fmt) 编码失败。") }
        return data as Data
    }
    // 保存选项不参与图像运算。快速预览仅适用于不改变几何或语义的操作。
    var previewInput: Self {
        var input = self
        input.destination = ""
        input.keep = true
        if !supportsQuality { input.quality = 1 }
        return input
    }
    func preview(quick:Bool = false) throws -> (Int64,CGImage) {
        try Task.checkCancellation()
        let image:CGImage
        if quick, [.shrink,.convert].contains(job),let source = CGImageSourceCreateWithURL(files[0] as CFURL,nil) {
            image = try Self.image(source,limit:480)
        } else { image = try transform(files[0]) }
        try Task.checkCancellation()
        let data = try encoded(image)
        try Task.checkCancellation()
        guard let src = CGImageSourceCreateWithData(data as CFData,nil) else { throw ToolProblem("预览失败。") }
        return (Int64(data.count),try Self.image(src,limit:1600))
    }
    func output(_ file: URL, _ name: String, _ ext: String) throws -> URL {
        let dir = destination == "桌面" ? URL.desktopDirectory : destination == "下载" ? URL.downloadsDirectory : file.deletingLastPathComponent()
        guard !name.isEmpty, !name.contains("/"), ![".",".."].contains(name) else { throw ToolProblem("文件名无效。") }
        for i in 0...9999 {
            var url = dir.appendingPathComponent(name + (i == 0 ? "" : " \(i+1)"))
            if !ext.isEmpty { url.appendPathExtension(ext) }
            if !FileManager.default.fileExists(atPath:url.path) { return url }
        }
        throw ToolProblem("同名文件过多，请更换保存位置。")
    }
    // 所有导出先创建新文件，不能因名称相同而覆盖用户文件。
    func write(_ data: Data, _ file: URL, _ name: String, _ ext: String) throws -> URL {
        let dest = try output(file,name,ext)
        try data.write(to:dest,options:.withoutOverwriting)
        return dest
    }
    static func pageNumbers(_ text: String, count: Int) throws -> [Int] {
        var pages = [Int](), seen = Set<Int>()
        let invalid = ToolProblem("页码范围无效，请输入 1 到 \(count) 内的页码，如 1,3-5。")
        for part in text.replacingOccurrences(of:"，",with:",").components(separatedBy:",") {
            let range = part.components(separatedBy:"-").map { Int($0.trimmingCharacters(in:.whitespaces)) ?? 0 }
            guard range.count <= 2, let lo = range.first, let hi = range.last, lo > 0, hi <= count, lo <= hi else { throw invalid }
            for n in lo...hi where seen.insert(n).inserted { pages.append(n-1) }
        }
        return pages
    }

    func run() async throws -> [URL] {
        var outputs = [URL]()
        let merged = PDFDocument()
        for (index,file) in files.enumerated() {
            try Task.checkCancellation()
            let stem = file.deletingPathExtension().lastPathComponent
            if job.image {
                let data = try autoreleasepool { try encoded(transform(file)) }
                outputs.append(try write(data,file,stem+"-"+suffix,ext))
            } else if job == .zip || job == .duplicate || job == .rename {
                let base = job == .rename ? "\(input)-\(index+1)" : stem+"-副本"
                let dst = try output(file,job == .zip ? file.lastPathComponent : base,job == .zip ? "zip" : file.pathExtension)
                guard !dst.standardizedFileURL.path.hasPrefix(file.standardizedFileURL.path+"/") else { throw ToolProblem("不能保存到源文件夹内部。") }
                if job == .zip {
                    let p = Process()
                    p.executableURL = URL(fileURLWithPath:"/usr/bin/ditto")
                    p.arguments = ["-c","-k","--keepParent",file.path,dst.path]
                    try p.run(); p.waitUntilExit()
                    if p.terminationStatus != 0 { throw ToolProblem("归档失败，请检查剩余空间。") }
                } else { try FileManager.default.copyItem(at:file,to:dst) }
                outputs.append(dst)
            } else if job == .ocr && WheelKind.kind(of:[file]) == .image {
                let cg = try transform(file)
                let text = try await SnipOCR.recognize(image:cg,selection:CGRect(x:0,y:0,width:cg.width,height:cg.height)).text
                guard !text.isEmpty else { throw ToolProblem("未识别到文字。") }
                outputs.append(try write(Data(text.utf8),file,stem+"-文字","txt"))
            } else {
                guard let pdf = PDFDocument(url:file), !pdf.isLocked, pdf.pageCount > 0 else { throw ToolProblem("PDF 已加密或无法打开。") }
                let doc = job == .merge ? merged : PDFDocument()
                let pages = job == .extract ? try Self.pageNumbers(input,count:pdf.pageCount) : Array(0..<pdf.pageCount)
                var lines = [String]()
                for n in pages {
                    try Task.checkCancellation()
                    guard let page = pdf.page(at:n) else { throw ToolProblem("无法读取第 \(n+1) 页。") }
                    switch job {
                    case .split:
                        let single = PDFDocument()
                        single.insert(page,at:0)
                        guard let data = single.dataRepresentation() else { throw ToolProblem("拆分失败。") }
                        outputs.append(try write(data,file,"\(stem)-\(n+1)","pdf"))
                    case .raster:
                        let png = try autoreleasepool { try encoded(Self.render(page),as:"PNG") }
                        outputs.append(try write(png,file,"\(stem)-\(n+1)","png"))
                    case .markdown,.ocr:
                        var text = page.string?.trimmingCharacters(in:.whitespacesAndNewlines) ?? ""
                        if text.isEmpty {
                            let cg = try Self.render(page)
                            text = try await SnipOCR.recognize(image:cg,selection:CGRect(x:0,y:0,width:cg.width,height:cg.height)).text
                        }
                        if !text.isEmpty { lines.append((job == .markdown ? "## 第 \(n+1) 页\n\n" : "") + text) }
                    default: doc.insert(page,at:doc.pageCount)
                    }
                }
                switch job {
                case .markdown,.ocr:
                    guard !lines.isEmpty else { throw ToolProblem("文档中未识别到文字。") }
                    outputs.append(try write(Data(lines.joined(separator:"\n\n").utf8),file,stem+"-文字",job == .ocr ? "txt" : "md"))
                case .extract,.reduce:
                    let opts: [PDFDocumentWriteOption:Any] = job == .reduce ? [.saveImagesAsJPEGOption:true,.optimizeImagesForScreenOption:true] : [:]
                    guard let data = (job == .reduce ? pdf : doc).dataRepresentation(options:opts) else { throw ToolProblem("保存 PDF 失败。") }
                    outputs.append(try write(data,file,stem+"-"+suffix,"pdf"))
                default: break
                }
            }
        }
        if job == .merge {
            guard files.count >= 2, let data = merged.dataRepresentation() else { throw ToolProblem("请至少选择两份 PDF。") }
            outputs.append(try write(data,files[0],"合并文档","pdf"))
        }
        return outputs
    }
    static func render(_ page: PDFPage) throws -> CGImage {
        let rect = page.bounds(for:.mediaBox)
        guard rect.width > 0, rect.height > 0 else { throw ToolProblem("页面尺寸无效。") }
        let scale = min(2.5,3200/max(rect.width,rect.height))
        let rotated = page.rotation % 180 != 0
        let size = CGSize(width:(rotated ? rect.height : rect.width)*scale,height:(rotated ? rect.width : rect.height)*scale)
        guard let cg = page.thumbnail(of:size,for:.mediaBox).cgImage(forProposedRect:nil,context:nil,hints:nil) else { throw ToolProblem("页面渲染失败。") }
        return cg
    }
}

// 每个参数窗口最多执行一个编码任务。已进入系统编码器的工作结束后跳过被替代的请求。
actor WheelPreviewQueue {
    func render(_ work:WheelWork,quick:Bool) throws -> (Int64,CGImage) {
        try work.preview(quick:quick)
    }
}
