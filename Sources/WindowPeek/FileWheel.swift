import AppKit
import SwiftUI

struct WheelPreferences: Codable, Equatable {
    var enabled = true
    var trigger = "⇧ Shift"
    var scale = "标准"
    var location = "原文件夹"
    var keep = true
    var order = [String:[WheelJob]]()
    var key: NSEvent.ModifierFlags { trigger == "⌃ Control" ? .control : trigger == "⌥ Option" ? .option : .shift }
    var factor: CGFloat { scale == "小" ? 0.85 : scale == "大" ? 1.16 : 1 }
    func items(_ kind: WheelKind) -> [WheelJob] {
        guard let list = order[kind.rawValue],list.count == 8,Set(list) == Set(kind.items) else { return kind.items }
        return list
    }
    static func sector(x: CGFloat, y: CGFloat, previous: Int? = nil) -> Int? {
        guard (89...195).contains(hypot(x,y)) else { return nil }
        let angle = atan2(x,-y)
        // 只给相邻扇区之间的切换留 2.5° 余量，回到中心或移出外环立即取消。
        if let previous, (0..<8).contains(previous) {
            let delta = angle - CGFloat(previous) * .pi/4
            if abs(atan2(sin(delta),cos(delta))) <= 25 * .pi/180 { return previous }
        }
        return (Int(floor(angle / (.pi/4) + 0.5)) + 8) % 8
    }
}

@MainActor final class FileWheel: ObservableObject {
    static let shared = FileWheel()
    @Published var preferences = (UserDefaults.standard.data(forKey:"wheel.v1").flatMap { try? JSONDecoder().decode(WheelPreferences.self,from:$0) }) ?? WheelPreferences() {
        didSet {
            UserDefaults.standard.set(try? JSONEncoder().encode(preferences),forKey:"wheel.v1")
            if !preferences.enabled { dismiss() }
        }
    }
    @Published var selection: Int?
    @Published var info = WheelInfo()
    private(set) var files = [URL]()
    private(set) var jobs = [WheelJob]()
    private var panel: DialPanel?
    private var timer: Timer?
    private var loading: Task<Void,Never>?
    private var boardCount = -1
    private var manual = false
    private var released = false
    private var notice: (String) -> Void = { _ in }
    private var factor: CGFloat = 1
    private var originInPanel: CGPoint?
    var pdf: Bool { jobs.contains(.merge) }
    func start(notify: @escaping (String) -> Void) {
        notice = notify
        boardCount = NSPasteboard(name:.drag).changeCount
        let t = Timer(timeInterval:0.065,repeats:true) { [weak self] _ in MainActor.assumeIsolated { self?.watch() } }
        timer = t
        t.tolerance = 0.01
        RunLoop.main.add(t,forMode:.common)
    }
    private func watch() {
        guard !manual,preferences.enabled,!TransferStation.shared.suspended else { return }
        let down = NSEvent.pressedMouseButtons & 1 != 0
        if panel != nil {
            // 让 AppKit 的 performDragOperation 先收到鼠标释放，轮询只做拖出或取消时的兜底。
            if !down {
                if released { dismiss() }
                released = true
            } else if !NSEvent.modifierFlags.contains(preferences.key) { dismiss() }
            return
        }
        guard down,NSEvent.modifierFlags.contains(preferences.key),NSApp.modalWindow == nil else { return }
        let board = NSPasteboard(name:.drag)
        guard board.changeCount != boardCount,board.types?.contains(.fileURL) == true else { return }
        boardCount = board.changeCount
        guard let urls = board.readObjects(forClasses:[NSURL.self],options:[.urlReadingFileURLsOnly:true]) as? [URL] else { return }
        show(urls)
    }

    func choose() {
        let open = NSOpenPanel()
        open.allowsMultipleSelection = true
        open.canChooseDirectories = true
        open.prompt = "打开轮盘"
        if open.runModal() == .OK { show(open.urls,manual:true) }
    }

    func show(_ urls: [URL], manual: Bool = false) {
        dismiss()
        let p = NSEvent.mouseLocation
        guard !urls.isEmpty, let screen = NSScreen.screens.first(where:{ $0.frame.contains(p) }) ?? NSScreen.main else { return }
        let area = screen.visibleFrame
        self.manual = manual
        released = false
        files = urls
        jobs = preferences.items(WheelKind.kind(of:urls))
        info = WheelInfo()
        factor = min(preferences.factor,area.height/476,area.width/408)
        let size = NSSize(width:408*factor,height:464*factor)
        let origin = CGPoint(x:min(max(p.x-size.width/2,area.minX),area.maxX-size.width),
                             y:min(max(p.y-260*factor,area.minY),area.maxY-size.height))
        let rect = NSRect(origin:origin,size:size)
        // 屏幕边沿会把圆心推离鼠标，未主动移动前不允许投放。
        originInPanel = manual ? nil : CGPoint(x:p.x-origin.x,y:p.y-origin.y)
        let w = DialPanel(contentRect:rect,styleMask:manual ? [.borderless] : [.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        w.backgroundColor = .clear
        w.isOpaque = false
        w.hidesOnDeactivate = false
        w.level = .popUpMenu
        w.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.transient]
        w.isReleasedWhenClosed = false
        let host = DialDropHost(rootView:DialView(wheel:self,manual:manual).scaleEffect(factor).frame(width:size.width,height:size.height))
        host.sizingOptions = []
        w.contentView = host
        w.acceptsMouseMovedEvents = true
        host.registerForDraggedTypes([.fileURL])
        panel = w
        w.hasShadow = true
        let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if animate { w.alphaValue = 0.05 }
        if manual { NSApp.activate(); w.makeKeyAndOrderFront(nil) } else { w.orderFrontRegardless() }
        if animate {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.11
                ctx.timingFunction = CAMediaTimingFunction(name:.easeOut)
                w.animator().alphaValue = 1
            }
        }
        let isPDF = pdf
        loading = Task {
            if isPDF && urls.count > 2 {
                let first = await WheelInfo.fetch(Array(urls.prefix(2)))
                guard !Task.isCancelled else { return }
                info = WheelInfo(thumb:first.thumb,back:first.back)
            }
            let value = await WheelInfo.fetch(urls)
            if !Task.isCancelled { info = value }
        }
    }
    func update(_ point: CGPoint) -> Bool {
        if let start = originInPanel {
            guard hypot(point.x-start.x,point.y-start.y) >= 8*factor else { return false }
            originInPanel = nil
        }
        return highlight(x:point.x/factor-204,y:260-point.y/factor)
    }
    func highlight(x:CGFloat,y:CGFloat) -> Bool {
        let next = WheelPreferences.sector(x:x,y:y,previous:selection)
        if selection != next { selection = next }
        return next != nil
    }
    func dismiss() {
        loading?.cancel()
        let old = panel
        panel = nil
        if let old {
            old.ignoresMouseEvents = true
            old.orderOut(nil)
        }
        manual = false
        selection = nil
        files = []
    }
    func drop(_ sender: NSDraggingInfo) -> Bool {
        guard sender.draggingDestinationWindow === panel,
              let urls = sender.draggingPasteboard.readObjects(forClasses:[NSURL.self],options:[.urlReadingFileURLsOnly:true]) as? [URL],
              urls == files,update(sender.draggingLocation),let i = selection else { return false }
        run(i)
        return true
    }
    func run(_ index: Int) {
        guard jobs.indices.contains(index),!files.isEmpty else { return }
        let action = jobs[index], urls = files
        dismiss()
        DispatchQueue.main.async { [self] in
            switch action {
            case .station: TransferStation.shared.add(urls)
            case .folder: NSWorkspace.shared.activateFileViewerSelecting(urls)
            case .path: toolCopy(urls.map(\.path).joined(separator:"\n")); notice("已复制路径")
            case .copy:
                NSPasteboard.general.clearContents()
                notice(NSPasteboard.general.writeObjects(urls as [NSURL]) ? "已复制文件" : "复制失败")
            case .voice:
                if urls.count == 1 { VoiceStudio.shared.load(urls[0]) } else { notice("请一次选择一个音视频文件") }
            case .info:
                let alert = NSAlert()
                alert.messageText = "所选文件 · \(urls.count) 项"
                alert.informativeText = urls.prefix(10).map(\.path).joined(separator:"\n")
                NSApp.activate(); alert.runModal()
            default:
                var task = WheelWork(job:action,files:urls,destination:preferences.location,keep:preferences.keep)
                if [.cut,.redact,.stamp,.resize].contains(action) { task.format = "PNG" }
                if action == .extract { task.input = "1" }
                if action == .rename { task.input = "文件" }
                let id = UUID().uuidString
                ToolWindows.shared.show(id,title:action.rawValue,size:CGSize(width:476,height:526),panel:true) {
                    WheelOptions(work:task,windowID:id)
                }
            }
        }
    }
}

private final class DialPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { FileWheel.shared.dismiss() }
    override func keyDown(with event:NSEvent) {
        let wheel = FileWheel.shared
        switch event.keyCode {
        case 123,126: wheel.selection = ((wheel.selection ?? 1)+7)%8
        case 124,125: wheel.selection = ((wheel.selection ?? 7)+1)%8
        case 36,76: if let index = wheel.selection { wheel.run(index) }
        case 53: wheel.dismiss()
        default: super.keyDown(with:event)
        }
    }
    override func resignKey() { super.resignKey(); if !styleMask.contains(.nonactivatingPanel) { FileWheel.shared.dismiss() } }
}

private final class DialDropHost<V: View>: NSHostingView<V> {
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        FileWheel.shared.update(sender.draggingLocation) ? .copy : []
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { FileWheel.shared.selection = nil }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { FileWheel.shared.drop(sender) }
    override func draggingEnded(_ sender: NSDraggingInfo) { FileWheel.shared.dismiss() }
}

struct WheelThumbnail: View {
    let image: CGImage
    let width: CGFloat
    let height: CGFloat
    var body: some View {
        let ratio = CGFloat(image.width)/CGFloat(max(1,image.height))
        Image(decorative:image,scale:2).resizable()
            .aspectRatio(contentMode:ratio < 1 || ratio > 2.2 ? .fit : .fill)
            .frame(width:width,height:height).clipShape(RoundedRectangle(cornerRadius:6))
    }
}

private struct WheelSlice: Shape {
    let i: Int
    func path(in rect: CGRect) -> Path {
        let a = Double(i)*45 - 90, c = CGPoint(x:rect.midX,y:rect.midY)
        var p = Path()
        p.addArc(center:c,radius:195,startAngle:.degrees(a-22.5),endAngle:.degrees(a+22.5),clockwise:false)
        p.addArc(center:c,radius:89,startAngle:.degrees(a+22.5),endAngle:.degrees(a-22.5),clockwise:true)
        p.closeSubpath()
        return p
    }
}

struct DialView: View {
    @ObservedObject var wheel: FileWheel
    let manual: Bool
    @PanelState private var presented = false
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        VStack(spacing:18) {
            ZStack {
                Circle().fill(Color.panel(0xFCFCFD,0x333336)).shadow(color:.black.opacity(0.15),radius:5,y:2)
                ForEach(Array(wheel.jobs.enumerated()),id:\.offset) { index,job in
                    slice(job,index)
                }
                VStack(spacing:6) {
                    if let thumb = wheel.info.thumb {
                        if wheel.pdf {
                            ZStack {
                                if let back = wheel.info.back {
                                    Image(decorative:back,scale:2).resizable().scaledToFit().rotationEffect(.degrees(-12)).offset(x:-13,y:-3)
                                }
                                Image(decorative:thumb,scale:2).resizable().scaledToFit().rotationEffect(.degrees(5)).offset(x:wheel.info.back == nil ? 0 : 10)
                            }.frame(width:80,height:64).shadow(radius:2)
                        } else {
                            WheelThumbnail(image:thumb,width:94,height:62)
                        }
                    } else if let url = wheel.files.first {
                        if wheel.pdf {
                            ZStack {
                                ForEach(0..<min(2,wheel.files.count),id:\.self) { i in
                                    RoundedRectangle(cornerRadius:4).fill(.white).overlay { Text("PDF").font(.caption.bold()).foregroundStyle(.red) }
                                        .frame(width:43,height:58).rotationEffect(.degrees(i == 0 ? -12 : 5)).offset(x:i == 0 ? -9 : 9).shadow(radius:2)
                                }
                            }.frame(height:64)
                        } else {
                            Image(nsImage:NSWorkspace.shared.icon(forFile:url.path)).resizable().frame(width:64,height:64)
                        }
                    }
                    Text(wheel.files.count == 1 ? wheel.files[0].lastPathComponent : (wheel.pdf ? "\(wheel.files.count) 个 PDF 文件" : "已选 \(wheel.files.count) 项"))
                        .font(.headline).lineLimit(1).truncationMode(.middle).frame(width:143)
                    Text(wheel.info.dialDetail ?? (wheel.pdf ? "正在统计页数…" : "正在读取…"))
                        .font(.caption).foregroundStyle(Color.settingsSecondary).lineLimit(1).frame(maxWidth:143)
                }.frame(width:166,height:166).background(Color.toolCard,in:Circle())
                    .background(Circle().fill(Color.toolSurface).padding(-6))
            }
            .frame(width:390,height:390)
            .onContinuousHover { phase in
                guard manual else { return }
                if case let .active(pt) = phase {
                    _ = wheel.highlight(x:pt.x-195,y:pt.y-195)
                } else { wheel.selection = nil }
            }
            HStack {
                Text(manual ? "Esc" : String(wheel.preferences.trigger.dropFirst(2))).padding(.horizontal,5).padding(.vertical,2).background(Color.toolField,in:RoundedRectangle(cornerRadius:4))
                Text(manual ? "点击操作，按 Esc 取消" : hint)
            }.font(.system(size:12,weight:.medium)).padding(.horizontal,12).frame(height:32).background(Color.toolCard,in:Capsule())
        }.frame(width:408,height:464)
        .scaleEffect(still || presented ? 1 : 0.955,anchor:UnitPoint(x:0.5,y:204/464))
        .onAppear { withAnimation(still ? nil : .smooth(duration:0.14)) { presented = true } }
        .onMoveCommand { direction in
            guard manual else { return }
            let step = direction == .left || direction == .up ? 7 : 1
            wheel.selection = wheel.selection.map { ($0+step)%8 } ?? 0
        }
    }
    var hint: String {
        guard let i = wheel.selection,wheel.jobs.indices.contains(i) else { return "拖到操作上松开" }
        let job = wheel.jobs[i]
        if job == .shrink { return "松开以设置压缩参数" }
        if job == .merge { return "松开以设置合并顺序" }
        return "松开以" + job.rawValue
    }
    func slice(_ job: WheelJob, _ i: Int) -> some View {
        let selected = wheel.selection == i
        let a = Double(i) * .pi/4
        let shape = WheelSlice(i:i)
        return Button { wheel.run(i) } label: {
            ZStack {
                shape.fill(LinearGradient(colors:[Color.panel(0x0875E7,0x0973E2),Color.panel(0x005DC8,0x0062CE)],startPoint:.top,endPoint:.bottom))
                    .opacity(selected ? 1 : 0)
                shape.stroke(Color.primary.opacity(0.09),lineWidth:0.7)
                VStack(spacing:9) {
                    Image(systemName: job.icon).font(.system(size:21,weight:.medium)).foregroundStyle(selected ? Color.white : Color.toolLink)
                    Text(job.rawValue).font(.system(size:13,weight:.medium)).foregroundStyle(selected ? Color.white : Color.primary)
                }.scaleEffect(selected && !still ? 1.035 : 1).offset(x:141*sin(a),y:-141*cos(a))
            }.contentShape(shape)
        }.buttonStyle(.plain).accessibilityLabel(job.rawValue)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .animation(still ? nil : .smooth(duration:0.105),value:selected)
    }
}
