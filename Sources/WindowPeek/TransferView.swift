import SwiftUI
import QuickLookThumbnailing

private struct TransferDrag: NSViewRepresentable {
    let url: URL?
    func makeNSView(context: Context) -> Source { Source() }
    func updateNSView(_ view: Source, context: Context) { view.url = url }

    final class Source: NSView, NSDraggingSource {
        var url: URL?
        private var origin = CGPoint.zero
        private var moved = false
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {
            moved = false
            origin = event.locationInWindow
            guard let url else { return }
            let model = TransferStation.shared
            if event.clickCount == 2 { model.inspect([url]); return }
            if !event.modifierFlags.intersection([.command,.shift]).isEmpty {
                if !model.selection.insert(url).inserted { model.selection.remove(url) }
            } else if !model.selection.contains(url) { model.selection = [url] }
        }
        override func mouseUp(with event: NSEvent) {
            if url == nil && !moved { TransferStation.shared.hint() }
            if let url, event.modifierFlags.intersection([.command,.shift]).isEmpty { TransferStation.shared.selection = [url] }
        }
        override func mouseDragged(with event: NSEvent) {
            let model = TransferStation.shared
            let p = convert(event.locationInWindow, from: nil)
            guard !model.draggingOut, hypot(event.locationInWindow.x-origin.x,event.locationInWindow.y-origin.y) > 3 else { return }
            let items = model.chosen.map { file in
                let item = NSDraggingItem(pasteboardWriter: file as NSURL)
                item.setDraggingFrame(CGRect(x:p.x-22,y:p.y-22,width:44,height:44), contents:NSWorkspace.shared.icon(forFile:file.path))
                return item
            }
            guard !items.isEmpty else { return }
            moved = true
            model.draggingOut = true
            beginDraggingSession(with: items, event: event, source: self).draggingFormation = .stack
        }
        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            TransferStation.shared.draggingOut = false
        }
    }
}

private struct TransferTile: View {
    let url: URL
    @ObservedObject var model: TransferStation
    @PanelState private var preview: NSImage?
    @PanelState private var size = ""
    var body: some View {
        let grid = model.grid
        let layout = grid ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 10))
        layout {
            Image(nsImage: preview ?? NSWorkspace.shared.icon(forFile:url.path))
                .resizable().scaledToFit().frame(width:grid ? 104 : 36,height:grid ? 83 : 36)
            Text(url.lastPathComponent).font(.system(size:12,weight:.medium)).lineLimit(1).truncationMode(.middle)
            if !grid { Spacer() }
            Text(size).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal,10).frame(maxWidth:.infinity).frame(height:grid ? 148 : 50)
        .background(RoundedRectangle(cornerRadius:13).fill(model.selection.contains(url) ? Color.toolSelection : Color.toolCard.opacity(0.86)))
        .overlay(RoundedRectangle(cornerRadius:13).stroke(model.selection.contains(url) ? Color.accentColor : .primary.opacity(0.08)))
        .overlay(TransferDrag(url:url))
        .contextMenu {
            Button("快速查看") { model.inspect([url]) }
            Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            Button("移出中转站") { model.remove([url]) }
        }
        .accessibilityElement(children:.combine)
        .accessibilityAction { model.selection = [url] }
        .task(id: url) {
            size = await Task.detached(priority:.utility) {
                guard let info = try? url.resourceValues(forKeys:[.fileSizeKey,.isDirectoryKey]) else { return "原件不可用" }
                if info.isDirectory == true {
                    guard let files = try? FileManager.default.contentsOfDirectory(at:url,includingPropertiesForKeys:nil,options:.skipsHiddenFiles) else { return "文件夹" }
                    return "\(files.count) 项"
                }
                return ByteCountFormatter.string(fromByteCount:Int64(info.fileSize ?? 0), countStyle:.file)
            }.value
            let request = QLThumbnailGenerator.Request(fileAt:url,size:CGSize(width:104,height:83),scale:2,representationTypes:.thumbnail)
            if let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for:request), !Task.isCancelled { preview = rep.nsImage }
        }
    }
}

struct TransferView: View {
    @ObservedObject var model: TransferStation
    @Environment(\.accessibilityReduceMotion) private var reduce
    @PanelState private var hoverDrag = false
    private var hint: String {
        if model.span > 0 { return "↓   松开以加入 \(model.span) 个文件" }
        if model.draggingOut { return "拖到目标应用后松开，原文件会保留" }
        if !model.status.isEmpty { return model.status }
        if hoverDrag && !model.files.isEmpty { return "按住并拖到访达或其他应用" }
        return model.files.isEmpty ? "只暂存文件引用，原文件会保留" : "拖入文件或文件夹  ·  空格快速查看"
    }
    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:12) {
                Image(systemName:"tray.full.fill").foregroundStyle(.blue)
                Text("文件中转站").font(.system(size:16,weight:.semibold))
                Text("\(model.files.count) 项").foregroundStyle(.secondary)
                Spacer()
                tool("square.grid.2x2.fill","网格",model.grid) { model.grid = true }
                tool("list.bullet","列表",!model.grid) { model.grid = false }
                Divider().frame(height:17)
                tool(model.pinned ? "pin.fill" : "pin","固定中转站",model.pinned) { model.pinned.toggle() }
                Menu {
                    Button("添加文件…", action:model.pick)
                    Button("文件中转站设置…") { model.hide(); model.settings?() }
                } label: { Image(systemName:"ellipsis.circle") }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                tool("xmark","收起") { model.hide() }
            }.padding(.horizontal,20).frame(height:53)
            Group {
                if model.files.isEmpty {
                    Button(action: model.pick) {
                        VStack(spacing: 12) {
                            Image(systemName: model.span > 0 ? "tray.and.arrow.down.fill" : "tray.and.arrow.down")
                                .font(.system(size:38,weight:.light)).foregroundStyle(Color.toolLink)
                            Text(model.span > 0 ? "松开即可加入" : "将文件或文件夹拖到这里").font(.headline)
                            Label("添加文件",systemImage:"plus.circle").foregroundStyle(Color.toolLink)
                        }.frame(maxWidth:.infinity,maxHeight:.infinity).contentShape(Rectangle())
                    }.buttonStyle(SettingsPressStyle()).padding(7)
                        .overlay(RoundedRectangle(cornerRadius:20).strokeBorder(Color.toolLink.opacity(0.5),
                            style:StrokeStyle(lineWidth:1,dash:[5,5])).allowsHitTesting(false))
                } else { fileGrid }
            }
            .background(model.span > 0 ? Color.toolSelection.opacity(0.5) : Color.primary.opacity(0.025),in:RoundedRectangle(cornerRadius:20))
            .overlay(RoundedRectangle(cornerRadius:20).stroke(.blue,lineWidth:model.span > 0 ? 2 : 0).allowsHitTesting(false))
            .padding(.horizontal,10)
            Text(hint).foregroundStyle(model.span > 0 || model.draggingOut || hoverDrag ? Color.toolLink : .secondary)
                .lineLimit(1).frame(height:38)
            Divider()
            footer
        }
        .background(Color.toolSurface,in:RoundedRectangle(cornerRadius:24))
        .overlay(RoundedRectangle(cornerRadius:24).stroke(Color.primary.opacity(0.17)).allowsHitTesting(false))
        .animation(reduce ? nil : .easeOut(duration:0.16),value:model.span)
        .animation(reduce ? nil : .easeOut(duration:0.14),value:model.files.count)
        .animation(reduce ? nil : .easeOut(duration:0.12),value:model.draggingOut)
    }
    private var fileGrid: some View {
        ScrollView {
                LazyVGrid(columns:Array(repeating: GridItem(.flexible(),spacing:8), count:model.grid ? 3 : 1),spacing:8) {
                    ForEach(model.files,id:\.self) { TransferTile(url:$0,model:model) }
                    Button(action:model.pick) {
                        VStack(spacing:8) {
                            Image(systemName:"plus.circle").font(.title)
                            if model.grid { Text("添加文件") }
                        }.frame(maxWidth:.infinity).frame(height:model.grid ? 148 : 50)
                            .background(.blue.opacity(model.span > 0 ? 0.18 : 0.04),in:RoundedRectangle(cornerRadius:13))
                            .overlay(RoundedRectangle(cornerRadius:13).stroke(.blue.opacity(0.8),style:StrokeStyle(lineWidth:1.5,dash:[4,4])))
                    }.buttonStyle(.plain).foregroundStyle(.blue).accessibilityLabel("添加文件")
                }.padding(7)
            }
    }
    private var footer: some View {
            HStack(spacing:18) {
                Button("全选") { model.selection = Set(model.files) }.foregroundStyle(.blue)
                Button(model.selection.isEmpty ? "清空" : "移出") { model.remove(Set(model.chosen)) }
                Spacer()
                Button(action:model.copyFiles) {
                    Label("复制",systemImage:"doc.on.doc").frame(width:90,height:31)
                        .background(Color.primary.opacity(0.1),in:RoundedRectangle(cornerRadius:10))
                }
                Label(model.selection.isEmpty ? "拖出全部" : "拖出所选",systemImage:"hand.draw")
                    .frame(width:118,height:31).foregroundStyle(model.files.isEmpty ? Color.secondary : Color.white)
                    .background(model.files.isEmpty ? Color.toolField : Color.toolActive,in:RoundedRectangle(cornerRadius:10))
                    .overlay { if !model.files.isEmpty { TransferDrag(url:nil) } }
                    .onHover { hoverDrag = $0 && !model.files.isEmpty }
                    .scaleEffect(model.draggingOut && !reduce ? 0.97 : 1)
                    .accessibilityHint("按住并拖到访达或其他应用，也可使用复制按钮")
                    .help("按住并拖到访达或其他应用")
            }.buttonStyle(.plain).disabled(model.files.isEmpty).padding(.horizontal,20).frame(height:53)
    }
    private func tool(_ symbol:String,_ name:String,_ selected:Bool = false,action:@escaping () -> Void) -> some View {
        Button(action:action) { Image(systemName:symbol).frame(width:16,height:22) }.buttonStyle(.plain)
            .foregroundStyle(selected ? Color.blue : .secondary).help(name).accessibilityLabel(name)
    }
}

struct TransferSettings<Keys: View>: View {
    @ObservedObject var model = TransferStation.shared
    @PanelState private var confirming = false
    let keys: Keys
    var body: some View {
        SettingsSection(grouped:true) {
            HStack(spacing:16) {
                ZStack {
                    ForEach(0..<2,id:\.self) { i in
                        SettingsArtwork(i == 0 ? "wide-d" : "wide-l").scaledToFill().frame(width:49,height:32).clipped()
                            .padding(2).background(.white,in:RoundedRectangle(cornerRadius:3)).shadow(color:.black.opacity(0.2),radius:2)
                            .rotationEffect(.degrees(i == 0 ? 6 : -6)).offset(x:i == 0 ? 5 : -4,y:i == 0 ? -6 : 5)
                    }
                    if !model.files.isEmpty {
                        Text("\(model.files.count)").font(.caption.bold()).foregroundStyle(.white).padding(3)
                            .background(Color.toolActive,in:Capsule()).offset(x:25,y:16)
                    }
                }.frame(width:65).accessibilityHidden(true)
                VStack(alignment:.leading,spacing:4) {
                    Text("启用文件中转站").font(.headline)
                    Text("临时收集文件和截图，再一起拖到其他应用").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("启用文件中转站",isOn:$model.enabled).settingsSwitch()
            }.frame(height:66)
        }
        Group {
            SettingsSection("唤起方式",grouped:true) {
                toggle("拖动文件到屏幕边缘","sidebar.right",.blue,$model.edge)
                line
                row("触发位置","display",.teal) {
                    SettingsSegments(label:"触发位置",items:["左侧","右侧","底部"],selection:$model.position,width:76,neutral:true,title:{$0})
                }.disabled(!model.edge)
                line
                toggle("拖动文件时晃动鼠标","cursorarrow.motionlines",.indigo,$model.shake)
                line
                keys
            }
            SettingsSection("显示与存储",grouped:true) {
                toggle("自动收起到屏幕边缘","arrow.down.and.line.horizontal.and.arrow.up",.blue,$model.collapse)
                line
                toggle("重新打开时恢复文件列表","arrow.counterclockwise",.teal,$model.resume)
                line
                row("临时文件保留时间","clock",.purple) {
                    Picker("",selection:$model.hours) {
                        Text("1 小时").tag(1); Text("24 小时").tag(24); Text("7 天").tag(168)
                    }.labelsHidden().frame(width:110)
                }
                line
                row("已占用 " + (model.bytes == 0 ? "0 KB" : ByteCountFormatter.string(fromByteCount:model.bytes,countStyle:.file)),"internaldrive",.gray) {
                    Button("清理临时文件…") { confirming = true }
                        .confirmationDialog("清理星期五生成的临时图片？原文件将保留。",isPresented:$confirming) {
                            Button("清理",role:.destructive) { model.cleanup(all:true) }
                        }
                }
            }
        }.disabled(!model.enabled)
        Label("清理仅移除星期五生成的临时文件，原文件会保留。",systemImage:"info.circle").font(.callout).foregroundStyle(.secondary)
    }
    private var line:some View { Divider().padding(.leading,34) }
    private func row<C:View>(_ label:String,_ icon:String,_ color:Color,@ViewBuilder _ end:()->C) -> some View {
        HStack(spacing:12) { SettingsIcon(icon,color); Text(label); Spacer(); end() }.frame(minHeight:39)
    }
    private func toggle(_ label:String,_ icon:String,_ color:Color,_ value:Binding<Bool>) -> some View {
        row(label,icon,color) { Toggle(label,isOn:value).settingsSwitch() }
    }
}
