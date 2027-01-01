import AppKit

enum LongTool: String, CaseIterable {
    case crop = "裁剪", cut = "删除中段", box = "标注", arrow = "箭头", highlight = "高亮"
    var icon: String {
        switch self {
        case .crop: "crop"
        case .cut: "scissors"
        case .box: "rectangle"
        case .arrow: "arrow.up.right"
        case .highlight: "highlighter"
        }
    }
}

enum LongRender {
    static func context(_ width:Int,_ height:Int) -> CGContext? {
        guard width > 0,height > 0 else { return nil }
        return CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:0,
                         space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    static func edit(_ image:CGImage,tool:LongTool,area:CGRect,origin:CGPoint) -> CGImage? {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let full = CGRect(x:0,y:0,width:w,height:h)
        let pixels = area.applying(.init(scaleX:w,y:h)).integral.intersection(full)
        guard pixels.height >= 1, pixels.width >= 1 else { return nil }
        switch tool {
        case .crop: return image.cropping(to:pixels)
        case .cut:
            guard let ctx = context(image.width,image.height-Int(pixels.height)) else { return nil }
            // CGImage 裁切用左上坐标，绘制用左下坐标。只拷贝保留的两段，不缩放。
            let below = h-pixels.maxY
            if pixels.minY > 0 {
                guard let top = image.cropping(to:CGRect(x:0,y:0,width:w,height:pixels.minY)) else { return nil }
                ctx.draw(top,in:CGRect(x:0,y:below,width:w,height:pixels.minY))
            }
            if below > 0 {
                guard let bottom = image.cropping(to:CGRect(x:0,y:pixels.maxY,width:w,height:below)) else { return nil }
                ctx.draw(bottom,in:CGRect(x:0,y:0,width:w,height:below))
            }
            return ctx.makeImage()
        case .box,.arrow,.highlight:
            guard let ctx = context(image.width,image.height) else { return nil }
            ctx.draw(image,in:full)
            let rect = CGRect(x:pixels.minX,y:h-pixels.maxY,width:pixels.width,height:pixels.height)
            ctx.setStrokeColor(CGColor(red:1,green:0.17,blue:0.13,alpha:1))
            ctx.setLineWidth(max(2,w/360))
            if tool == .highlight {
                ctx.setFillColor(CGColor(red:1,green:0.8,blue:0,alpha:0.38)); ctx.fill(rect)
            } else if tool == .arrow {
                let start = CGPoint(x:origin.x*w,y:(1-origin.y)*h)
                let end = CGPoint(x:start.x < rect.midX ? rect.maxX : rect.minX,y:start.y < rect.midY ? rect.maxY : rect.minY)
                let angle = atan2(end.y-start.y,end.x-start.x)
                let length = min(28,hypot(end.y-start.y,end.x-start.x)/3)
                ctx.move(to:start); ctx.addLine(to:end)
                for d in [-0.45,0.45] {
                    ctx.move(to:end); ctx.addLine(to:CGPoint(x:end.x-cos(angle+d)*length,y:end.y-sin(angle+d)*length))
                }
                ctx.strokePath()
            } else { ctx.stroke(rect) }
            return ctx.makeImage()
        }
    }
    static func redact(_ image:CGImage,masks:[ScreenMask],white:Bool) -> CGImage? {
        guard let ctx = context(image.width,image.height) else { return nil }
        ctx.draw(image,in:CGRect(x:0,y:0,width:image.width,height:image.height))
        // 直接使用位图所用的色彩空间，避免通用灰度色转换后与预览色偏离。
        let components: [CGFloat] = white ? [1,1,1,1] : (masks.first?.components ?? [0,0,0,1])
        guard let color = CGColor(colorSpace:CGColorSpaceCreateDeviceRGB(),components:components) else { return nil }
        ctx.setFillColor(color)
        for mask in masks where mask.enabled {
            let rect = ReviewEngine.flipped(mask.rect).applying(.init(scaleX:CGFloat(image.width),y:CGFloat(image.height))).integral
            ctx.fill(rect)
            if let pixels = mask.pixels { ctx.draw(pixels,in:rect) }
        }
        return ctx.makeImage()
    }

    static func export(_ image:CGImage, folder:URL, height:Int) throws -> Int {
        let fm = FileManager.default
        let directory = folder.appendingPathComponent("星期五分段-" + UUID().uuidString.prefix(8))
        try fm.createDirectory(at:directory,withIntermediateDirectories:false)
        var count = 0
        for y in stride(from:0,to:image.height,by:max(1,height)) {
            try autoreleasepool {
                let rect = CGRect(x:0,y:y,width:image.width,height:min(height,image.height-y))
                guard let slice = image.cropping(to:rect),let data = SnipController.pngData(slice) else { throw CocoaError(.fileWriteUnknown) }
                try data.write(to:directory.appendingPathComponent(String(format:"%03d.png",count+1)),options:.withoutOverwriting)
                count += 1
            }
        }
        return count
    }
}

@MainActor final class LongEditor: ObservableObject {
    @Published var image: CGImage
    @Published var tool: LongTool? { didSet { if oldValue != tool { selection = .zero } } }
    @Published var selection = CGRect.zero
    @Published var review: ReviewModel?
    @Published var message = ""
    @Published var busy = false
    @Published var undo = [CGImage]()
    @Published var redo = [CGImage]()
    var origin = CGPoint.zero
    var onChange: ((CGImage) -> Void)?
    init(_ image:CGImage) { self.image = image }

    func commit() {
        guard let tool,!selection.isEmpty else { return }
        let area = selection, start = origin
        render { LongRender.edit($0,tool:tool,area:area,origin:start) }
    }
    func render(_ operation:@escaping (CGImage) -> CGImage?) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            let result = await Task.detached(priority:.userInitiated) { [image] in operation(image) }.value
            guard let result else { message = "无法完成编辑，请缩小选择范围。"; return }
            undo.append(image); redo = []
            // 按内存限额保留历史，超长图片也能撤销最近一步。
            while undo.count > 1 && (undo.count > 12 || undo.reduce(0,{ $0 + $1.bytesPerRow*$1.height }) > 192*1024*1024) {
                undo.removeFirst()
            }
            replace(result)
        }
    }
    func restore(_ forward:Bool) {
        if forward, let value = redo.popLast() { undo.append(image); replace(value) }
        else if !forward, let value = undo.popLast() { redo.append(image); replace(value) }
    }
    private func replace(_ result:CGImage) {
        image = result; selection = .zero; tool = nil; message = ""; review = nil
        onChange?(result)
    }
    func export(_ height:Int) {
        let picker = NSOpenPanel()
        picker.canChooseFiles = false; picker.canChooseDirectories = true
        picker.canCreateDirectories = true; picker.prompt = "导出到此处"
        picker.level = NSWindow.Level(rawValue:NSWindow.Level.screenSaver.rawValue+1)
        NSApp.activate(ignoringOtherApps:true)
        picker.begin { [weak self] response in
            guard let self,response == .OK,let folder = picker.url else { return }
            self.busy = true
            Task {
                defer { self.busy = false }
                do {
                    let count = try await Task.detached(priority:.utility) { [image = self.image] in
                        try LongRender.export(image,folder:folder,height:height)
                    }.value
                    self.message = "已导出 \(count) 段"
                } catch { self.message = error.localizedDescription }
            }
        }
    }
}
