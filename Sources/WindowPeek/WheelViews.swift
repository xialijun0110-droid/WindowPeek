import SwiftUI
import AppKit

struct WheelSettings: View {
    @ObservedObject var wheel = FileWheel.shared
    @PanelState private var kind = "图片"
    @PanelState private var insertion: Int?
    @Environment(\.accessibilityReduceMotion) private var still
    private var category: WheelKind { WheelKind(rawValue:kind) ?? .image }
    private var options: [WheelJob] { wheel.preferences.items(category) }
    let layout: SettingsLayout

    var body: some View {
        CompactSettingsGroup {
            HStack {
                SettingsIcon("circle.grid.2x2", .blue).frame(width: 18)
                Text("拖动文件时显示轮盘").fontWeight(.medium)
                Spacer()
                Toggle("轮盘", isOn: $wheel.preferences.enabled).settingsSwitch(.small)
            }
            .toolLine(layout.scaled(32, 43))
            .help("按住触发键，拖到想用的操作上松开。")
            Divider()
            HStack {
                SettingsIcon("keyboard", .indigo).frame(width: 18)
                Text("触发键")
                Spacer()
                let keys = ["⇧ Shift", "⌃ Control", "⌥ Option"]
                if layout.usesTriggerMenu {
                    SettingsMenu(label: "触发键", items: keys, selection: $wheel.preferences.trigger, width: 107) { $0 }
                } else {
                    ToolTabs(items: keys, selected: $wheel.preferences.trigger, height: 26, label: "触发键")
                        .frame(width: 254)
                }
            }.toolLine(layout.scaled(33, 42))
        }
        VStack(alignment: .leading, spacing: layout.scaled(7, 10)) {
            HStack(spacing: 12) {
                Text("轮盘操作").font(.system(size: 13.5, weight: .semibold))
                SettingsMenu(label: "文件类型", items: WheelKind.allCases.map(\.rawValue), selection: $kind, width: 90) { $0 }
                Spacer()
                Button("试用轮盘…", action: wheel.choose).foregroundStyle(Color.toolLink)
                Divider().frame(height: 13)
                Button("恢复默认顺序") { wheel.preferences.order[kind] = nil }.foregroundStyle(Color.toolLink)
            }
            .buttonStyle(SettingsPressStyle())
            .font(.system(size: 12.5, weight: .medium))
            .frame(minHeight: 26)
            VStack(alignment: .leading, spacing: 0) {
                CompactSettingsGroup(inset: 0) {
                    HStack(spacing: 15) {
                        column(0)
                        column(4)
                    }
                    .padding(.horizontal, 15)
                    .overlay { Color.primary.opacity(0.09).frame(width: 0.5).padding(.vertical, 10).allowsHitTesting(false) }
                }
                Text("拖动手柄调整顺序，轮盘从正上方起顺时针排列。")
                    .font(.callout).foregroundStyle(Color.panel(0x505259, 0xD1D1D6))
                    .fixedSize(horizontal: false, vertical: true)
                    .opacity(min(1, max(0, (layout.expansion - 0.65) * 5)))
                    .frame(height: layout.scaled(0, 25), alignment: .bottom)
            }
        }
        CompactSettingsGroup("显示与保存") {
            HStack {
                SettingsIcon("arrow.up.left.and.arrow.down.right", .blue).frame(width: 18)
                Text("轮盘大小")
                Spacer()
                ToolTabs(items: ["小","标准","大"], selected: $wheel.preferences.scale,
                         height: layout.scaled(24, 26), label: "轮盘大小").frame(width: 187)
            }.toolLine(layout.scaled(34, 40))
            Divider()
            HStack {
                SettingsIcon("folder", .orange).frame(width: 18)
                Text("默认保存位置")
                Spacer()
                SettingsMenu(label: "保存位置", items: ["原文件夹", "桌面", "下载"],
                             selection: $wheel.preferences.location, width: 113) { $0 }
            }.toolLine(layout.scaled(33, 39))
            Divider()
            HStack {
                SettingsIcon("doc.on.doc", .teal).frame(width: 18)
                Text("保留原文件")
                Spacer()
                Toggle("保留原文件", isOn: $wheel.preferences.keep).settingsSwitch(.small)
            }.toolLine(layout.scaled(34, 40))
        }
    }
    func move(_ j:Int,to i:Int) {
        guard i != j,options.indices.contains(i),options.indices.contains(j) else { return }
        var list = options
        list.insert(list.remove(at:j),at:i)
        withAnimation(still ? nil : .smooth(duration:0.16)) { wheel.preferences.order[kind] = list }
    }
    // 同类文件操作共享图标颜色，拖动排序后颜色跟随操作。
    private func iconColor(_ job: WheelJob) -> Color {
        switch job {
        case .convert, .raster, .folder, .path, .info: .blue
        case .shrink, .reduce, .zip, .merge: .green
        case .resize, .extract, .copy, .duplicate: .indigo
        case .station, .rename: .orange
        case .stamp, .ocr, .markdown: .teal
        case .redact, .split, .voice: .red
        case .cut: .purple
        }
    }

    func column(_ start: Int) -> some View {
        VStack(spacing:0) {
            ForEach(start..<(start+4),id:\.self) { i in
                let job = options[i]
                HStack {
                    SettingsIcon(job.icon, iconColor(job)).frame(width: 18)
                    Text(job.rawValue)
                    Spacer()
                    Image(systemName:"line.3.horizontal").foregroundStyle(Color.settingsSecondary).frame(width:24,height:29)
                        .contentShape(Rectangle()).draggable("wheel-\(kind)-\(job.rawValue)")
                }.toolLine(layout.scaled(30.5, 36.5)).contentShape(Rectangle())
                .focusable()
                .onMoveCommand { direction in
                    if direction == .up || direction == .down { move(i,to:i+(direction == .up ? -1 : 1)) }
                }
                .contextMenu {
                    Button("上移") { move(i,to:i-1) }.disabled(i == 0)
                    Button("下移") { move(i,to:i+1) }.disabled(i == 7)
                }
                .accessibilityElement(children:.combine)
                .accessibilityAction(named:"上移") { move(i,to:i-1) }
                .accessibilityAction(named:"下移") { move(i,to:i+1) }
                .overlay(alignment:.top) { if insertion == i { Capsule().fill(Color.toolLink).frame(height:2) } }
                .dropDestination(for:String.self) { strings,_ in
                    guard let j = options.firstIndex(where:{ "wheel-\(kind)-\($0.rawValue)" == strings.first }) else { return false }
                    move(j,to:i)
                    return true
                } isTargeted: { inside in
                    if inside { insertion = i } else if insertion == i { insertion = nil }
                }
                if i%4 != 3 { Color.settingsLine.frame(height: 0.5).padding(.leading, 25) }
            }
        }
    }
}

private struct WheelLocation: View {
    @Binding var value: String
    var body: some View {
        Picker("保存位置",selection:$value) {
            ForEach(["原文件夹","桌面","下载"],id:\.self) { Text($0) }
        }.labelsHidden().pickerStyle(.menu).frame(width:164,height:27)
            .overlay {
                HStack(spacing:8) {
                    Image(systemName:"folder.fill").foregroundStyle(Color.toolLink)
                    Text(value)
                    Spacer()
                    Image(systemName:"chevron.up.chevron.down").font(.caption)
                }.padding(.horizontal,9).frame(width:164,height:27)
                    .toolBox(.panel(0xFFFFFF,0x464649),radius:6)
                    .allowsHitTesting(false)
            }.accessibilityLabel("保存位置，\(value)")
    }
}

struct WheelOptions: View {
    @PanelState var work: WheelWork
    let windowID: String
    @PanelState private var info = WheelInfo()
    @PanelState private var preview: CGImage?
    @PanelState private var bytes: Int64?
    @PanelState private var adjusting = false
    @PanelState private var rendered: WheelWork?
    @PanelState private var queue = WheelPreviewQueue()
    private var pending: Bool { image && (adjusting || rendered != work.previewInput) }
    private struct PreviewRequest:Equatable { let work:WheelWork; let adjusting:Bool }
    @PanelState private var problem = ""
    @PanelState private var showPreview = false
    @PanelState private var busy = false
    @PanelState private var success = [URL]()
    private var job: WheelJob { work.job }
    private var first: URL { work.files[0] }
    private var image: Bool { job.image }
    private var canTrash: Bool { [.convert,.shrink,.resize,.stamp].contains(job) }
    private var title: String { work.files.count == 1 ? first.lastPathComponent : "\(work.files.count) 个文件" }
    var body: some View {
        VStack(spacing:0) {
            HStack {
                Image(systemName:job.icon).foregroundStyle(Color.toolLink)
                Text(job.rawValue).font(.system(size:16,weight:.semibold))
                Spacer()
                FridayToolButton("xmark","关闭",action:close).disabled(busy)
            }.padding(.horizontal,18).frame(height:52)
            VStack(spacing:13) {
                summary
                if image {
                    HStack {
                        Text("输出格式").font(.headline); Spacer()
                        ToolTabs(items:["JPEG","PNG","HEIC","WebP"],selected:$work.format,label:"输出格式").frame(width:290)
                            .disabled(job == .cut)
                    }.padding(.horizontal,10).toolLine(36)
                    parameters
                } else { other }
                Spacer(minLength:0)
                HStack { Text("保存位置"); Spacer(); WheelLocation(value:$work.destination) }.padding(.horizontal,9)
                HStack {
                    if canTrash { Toggle("保留原文件",isOn:$work.keep).toggleStyle(.checkbox) }
                    else { Label("保留原文件",systemImage:"checkmark.shield") }
                    Spacer()
                    if image {
                        Text(first.deletingPathExtension().lastPathComponent + "-\(work.suffix)." + work.ext)
                            .lineLimit(1).truncationMode(.middle).foregroundStyle(Color.settingsSecondary)
                    }
                }.padding(.horizontal,9).padding(.bottom,10)
            }.padding(.horizontal,14).disabled(busy || !success.isEmpty)
            if !problem.isEmpty {
                Text(problem).font(.callout).foregroundStyle(.red).lineLimit(2).help(problem).padding(.horizontal).padding(.bottom,6)
            }
            Divider()
            HStack {
                if busy { ProgressView().controlSize(.small); Text("处理中…") }
                else if !success.isEmpty {
                    Label("已生成 \(success.count) 项",systemImage:"checkmark.circle").foregroundStyle(Color.toolStatus)
                } else if image {
                    Button("预览效果",systemImage:"eye") { showPreview = true }.buttonStyle(.link).disabled(preview == nil || !problem.isEmpty).help(pending ? "预览更新中，暂时显示上一帧" : "查看处理后的图片")
                }
                Spacer()
                Button(success.isEmpty ? "取消" : "完成",action:close).buttonStyle(ActionPill(width:74)).disabled(busy)
                Button(success.isEmpty ? job.action : "在访达显示",action:run)
                    .buttonStyle(ActionPill(tint:.toolActive,width:110)).disabled(busy || (success.isEmpty && image && (preview == nil || (pending && (![.shrink,.convert].contains(job) || !problem.isEmpty)))))
            }.padding(.horizontal,18).frame(height:58)
        }.background(Color.toolSurface,in:RoundedRectangle(cornerRadius:21)).onExitCommand(perform:close)
        .task {
            let files = work.files
            let value = await WheelInfo.fetch(files)
            if !Task.isCancelled && files == work.files { info = value }
        }
        .task(id:adjusting) {
            guard adjusting, [.shrink,.convert].contains(job) else { return }
            // 限频而非一直等拖动结束，慢编码器也只处理最新的质量值。
            var last:Double?
            while !Task.isCancelled {
                let task = work.previewInput
                if task.quality != last {
                    last = task.quality
                    do {
                        let result = try await queue.render(task,quick:true)
                        try Task.checkCancellation()
                        guard !busy,adjusting else { return }
                        preview = result.1
                        rendered = nil
                    } catch { return } // 完整预览负责显示编码错误。
                }
                do { try await Task.sleep(for:.milliseconds(50)) } catch { return }
            }
        }
        .task(id:PreviewRequest(work:work.previewInput,adjusting:adjusting)) {
            guard image,!adjusting,!busy,success.isEmpty else { return }
            let task = work.previewInput
            problem = ""
            guard task != rendered else { return }
            do {
                if preview != nil { try await Task.sleep(for:.milliseconds(65)) }
                let result = try await queue.render(task,quick:false)
                try Task.checkCancellation()
                guard !busy,success.isEmpty else { return }
                preview = result.1;bytes = result.0;rendered = task
            } catch {
                if !Task.isCancelled && !busy && success.isEmpty {
                    problem = error.localizedDescription
                    rendered = nil
                }
            }
        }
        .sheet(isPresented:$showPreview) {
            VStack {
                if let preview { Image(decorative:preview,scale:1).resizable().scaledToFit().frame(width:650,height:446) }
                Button("完成") { showPreview = false }.keyboardShortcut(.defaultAction)
            }.padding()
        }
    }
    var summary: some View {
        HStack(spacing:18) {
            if let thumb = (pending && [.convert,.shrink].contains(job) ? preview : nil) ?? info.thumb {
                WheelThumbnail(image:thumb,width:150,height:93)
            } else {
                Image(nsImage:NSWorkspace.shared.icon(forFile:first.path)).resizable().frame(width:74,height:74)
            }
            VStack(alignment:.leading,spacing:9) {
                Text(title).font(.headline).lineLimit(1).truncationMode(.middle)
                Text(info.pages > 0 ? "共 \(info.pages) 页" : info.size).foregroundStyle(Color.settingsSecondary)
                Text("原始大小  " + ByteCountFormatter.string(fromByteCount:info.bytes,countStyle:.file)).foregroundStyle(Color.settingsSecondary)
            }
            Spacer()
        }.padding(12).frame(height:117).toolBox()
    }
    var parameters: some View {
        VStack(spacing:9) {
            if job == .stamp { TextField("水印文字",text:$work.input) }
            if job == .resize { Stepper("目标宽度 \(work.width) 像素 · 等比缩放",value:$work.width,in:16...16384,step:16) }
            if work.supportsQuality {
                HStack { Text("压缩质量").font(.headline); Spacer(); Text(work.quality,format:.percent).bold().foregroundStyle(Color.toolLink) }
                Slider(value:$work.quality,in:0.01...1,onEditingChanged:{ adjusting = $0 }).tint(Color.toolActive).accessibilityLabel("压缩质量")
            } else {
                Text(job == .redact ? "检测人脸、邮箱与长数字，导出前请预览核对。" : "无损输出 · 保留透明通道").foregroundStyle(Color.settingsSecondary)
            }
            Divider()
            HStack {
                Text(pending && bytes != nil ? "上次预估" : work.files.count == 1 ? "预计大小" : "首张预计").foregroundStyle(Color.settingsSecondary)
                if pending && problem.isEmpty { ProgressView().controlSize(.small) }
                if let bytes,problem.isEmpty {
                    Text(ByteCountFormatter.string(fromByteCount:bytes,countStyle:.file)).font(.headline)
                    Spacer()
                    if info.bytes > 0,work.files.count == 1 {
                        let saved = 1-Double(bytes)/Double(info.bytes)
                        Label(saved >= 0 ? "节省 \(saved.formatted(.percent.precision(.fractionLength(1))))" : "大于原图",systemImage:saved >= 0 ? "arrow.down.circle" : "arrow.up.circle").fontWeight(.medium)
                            .foregroundStyle(saved >= 0 ? Color.toolStatus : Color.orange)
                    }
                } else { Spacer() }
            }.frame(height:24)
        }.padding(15).frame(maxWidth:.infinity,minHeight:135).toolBox()
    }
    var other: some View {
        VStack(alignment:.leading) {
            if job == .extract { TextField("输入页码，如 1,3-5",text:$work.input) }
            if job == .rename { TextField("副本名称前缀",text:$work.input) }
            if job == .reduce { Text("优化内嵌图片，保留文字层。输出大小取决于原文档。").font(.callout) }
            if job == .merge {
                HStack {
                    Text("合并顺序").font(.headline)
                    Spacer()
                    Button("添加 PDF…") {
                        let p = NSOpenPanel(); p.allowedContentTypes = [.pdf]; p.allowsMultipleSelection = true
                        if p.runModal() == .OK {
                            work.files = TransferFiles.adding(p.urls,to:work.files)
                            let files = work.files
                            Task { let value = await WheelInfo.fetch(files); if files == work.files { info = value } }
                        }
                    }
                }
            }
            ScrollView {
                ForEach(Array(work.files.enumerated()),id:\.element) { i,url in
                    HStack {
                        Text("\(i+1)").foregroundStyle(.secondary)
                        Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        if job == .merge {
                            FridayToolButton("arrow.up","上移") { work.files.swapAt(i,i-1) }.disabled(i == 0)
                            FridayToolButton("arrow.down","下移") { work.files.swapAt(i,i+1) }.disabled(i+1 == work.files.count)
                        }
                    }.toolLine(32)
                }
            }
        }.padding(12).toolBox()
    }
    func close() { if !busy { ToolWindows.shared.close(windowID) } }
    func run() {
        if !success.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(success); close(); return }
        let task = work
        let trash = canTrash && !work.keep
        if trash && !toolConfirm("将原件移到废纸篓？","只有在所有输出均保存后才会移走 \(task.files.count) 份原件。","处理并移走原件") { return }
        busy = true; problem = ""
        Task {
            defer { busy = false }
            do {
                success = try await task.run()
                if trash {
                    for f in task.files { try FileManager.default.trashItem(at:f,resultingItemURL:nil) }
                }
            } catch { problem = error.localizedDescription }
        }
    }
}
