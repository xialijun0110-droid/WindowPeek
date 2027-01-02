import SwiftUI
import AppKit

struct DevLogo: View {
    let item: DevService
    var size: CGFloat = 28
    var color: Color {
        switch item.symbol {
        case "square.3.layers.3d": .red
        case "cylinder.fill": .blue
        case "cylinder.split.1x2.fill": .teal
        case "externaldrive.fill": .pink
        case "n.square.fill": .green
        case "terminal.fill": .indigo
        case "shippingbox.fill": .cyan
        default: .orange
        }
    }
    var owner:MemoryGroup? {
        guard let process = item.process else { return nil }
        return MemoryMonitor.shared.snapshot?.groups.first { group in
            group.path != nil && group.processes.contains { $0.pid == process.pid }
        }
    }
    var body: some View {
        if let owner { MemoryAppIcon(group:owner,size:size).help(owner.name) }
        else { Image(systemName:item.symbol).font(.system(size:size*0.58,weight:.semibold))
            .foregroundStyle(.white).frame(width:size,height:size)
            .background(color.gradient,in:RoundedRectangle(cornerRadius:size*0.25)) }
    }
}

private struct DevBadge: View {
    let row: DevService
    var body: some View {
        HStack(spacing:5) {
            Image(systemName:row.running ? "circle.fill" : "circle").font(.system(size:7))
            Text(row.label).font(.callout.weight(.medium))
        }.foregroundStyle(row.ready ? Color.toolStatus : row.running ? Color.orange : Color.settingsSecondary)
    }
}

struct DevDashboard: View {
    @Binding var selected: String?
    let port: (UInt16) -> Void
    @ObservedObject var model = DevCenter.shared
    @PanelState private var query = ""
    @PanelState private var filter = "全部"
    @PanelState private var hover: String?
    @PanelState private var samples = [(Double,Double,TimeInterval)]()
    @PanelState private var sampled = false
    @Environment(\.accessibilityReduceMotion) private var reduce
    var items: [DevService] {
        model.rows.filter { row in
            (query.isEmpty || "\(row.name) \(row.displayName) \(row.source) \(row.image) \(row.port) \(row.portList) \(row.docker)".localizedStandardContains(query))
            && (filter == "全部" || (filter == "收藏" && model.favorites.contains(row.id))
                || (filter == "Docker" && !row.docker.isEmpty) || (filter == "本地服务" && row.docker.isEmpty))
        }.sorted { model.favorites.contains($0.id) && !model.favorites.contains($1.id) }
    }
    var body: some View {
        VStack(spacing:0) {
            if let id = selected {
                if let row = model.find(id) { detail(row) }
                else {
                    ContentUnavailableView("服务已断开",systemImage:"server.rack")
                    Button("返回开发服务") { selected = nil }.padding()
                }
            } else { list }
            if !model.message.isEmpty {
                HStack {
                    Text(model.message).lineLimit(2)
                    Spacer()
                    Button("知道了") { model.message = "" }
                }.font(.callout).padding(10)
            }
        }.animation(reduce ? nil : .easeOut(duration:0.16),value:selected)
        .task { await model.watch() }
        .task(id:selected) {
            samples = []; sampled = false
            guard let id = selected else { return }
            while !Task.isCancelled,let row = model.find(id) {
                let start = ProcessInfo.processInfo.systemUptime
                var sample: (Double,Double)?
                if let p = row.process,let group = MemoryMonitor.shared.snapshot?.groups.first(where:{ $0.processes.contains(where:{ $0.pid == p.pid }) }) {
                    sample = (group.cpu ?? 0,Double(group.bytes)/1048576)
                } else if !row.docker.isEmpty { sample = await Task.detached { DevReader.sample(row) }.value }
                guard !Task.isCancelled else { return }
                let now = ProcessInfo.processInfo.systemUptime
                sampled = true
                samples = samples.filter { now - $0.2 < 60 }
                if let sample { samples.append((sample.0,sample.1,now)) }
                do { try await Task.sleep(for:.seconds(max(0.3,3-(now-start)))) } catch { return }
            }
        }
    }

    private var list: some View {
        VStack(spacing:9) {
            HStack(spacing:9) {
                tile(nil)
                Button(action:model.showGroups) { tile(model.groups.first,group:true) }.buttonStyle(.plain)
            }
            ToolSearch(title:"搜索服务、容器或端口",query:$query)
            ToolTabs(items:["全部","本地服务","Docker","收藏"],selected:$filter,height:31)
            HStack {
                Text("服务与来源"); Spacer()
                Text("端口").frame(width:58)
                Text("状态").frame(width:102)
                Color.clear.frame(width:27,height:1)
            }.font(.callout).foregroundStyle(Color.settingsSecondary).padding(.horizontal,8)
            Divider()
            ScrollView {
                LazyVStack(spacing:1) {
                    if !model.loaded { ProgressView("正在读取本机服务…").padding(.top,54) }
                    else if items.isEmpty {
                        ContentUnavailableView(query.isEmpty ? "没有匹配的服务" : "未找到服务",systemImage:"server.rack",
                            description:Text("添加本地启动项，或连接本机 Docker。"))
                    }
                    ForEach(items) { row in
                        HStack(spacing:8) {
                            Button { selected = row.id } label: {
                                HStack(spacing:9) {
                                    DevLogo(item:row)
                                    VStack(alignment:.leading,spacing:2) {
                                        HStack(spacing:3) {
                                            Text(row.displayName).font(.headline).lineLimit(1).truncationMode(.middle)
                                            if model.favorites.contains(row.id) { Image(systemName:"star.fill").font(.caption).foregroundStyle(.orange) }
                                        }
                                        Text(DevLogo(item:row).owner?.name ?? (row.project == nil ? row.source : row.name)).lineLimit(1).font(.callout).foregroundStyle(Color.settingsSecondary)
                                    }
                                    Spacer(minLength:0)
                                    Text(row.port == 0 ? "—" : String(row.port)).monospacedDigit().frame(width:58)
                                        .overlay(alignment:.trailing) {
                                            if Set(row.ports.compactMap(\.local)).count > 1 { Image(systemName:"plus").font(.system(size:9,weight:.bold)).foregroundStyle(Color.toolLink) }
                                        }.help(row.portList)
                                    DevBadge(row:row).frame(width:102)
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain).help("\(row.displayName) · \(row.name)\n\(row.details)\n\(row.portList)")
                            if !row.running && model.controllable(row) {
                                FridayToolButton("play.circle","启动") { model.perform(row,operation:"启动") }.disabled(model.working)
                            } else {
                                Menu { actions(row) } label: { Image(systemName:"ellipsis.circle") }
                                    .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width:28)
                            }
                        }.frame(height:42).padding(.horizontal,8)
                        .background(hover == row.id ? Color.toolSelection : .clear,in:RoundedRectangle(cornerRadius:8))
                        .onHover { if $0 { hover = row.id } else if hover == row.id { hover = nil } }
                        .contextMenu { actions(row) }
                        Divider().padding(.leading,46)
                    }
                }
            }.frame(maxHeight:.infinity)
            Divider()
            HStack {
                Button("添加服务",systemImage:"plus.circle",action:model.add)
                Spacer()
                Text(model.status).font(.caption).lineLimit(1).foregroundStyle(Color.settingsSecondary)
                Spacer()
                Button("管理服务组",systemImage:"square.stack.3d.up",action:model.showGroups)
            }.buttonStyle(.link).padding(.bottom,12)
        }.padding(.horizontal,13)
    }
    func tile(_ config: DevGroup?,group: Bool = false) -> some View {
        let count = group ? config?.members.count ?? 0 : model.rows.count
        let running = group ? config?.members.filter { model.find($0)?.ready == true }.count ?? 0 : model.rows.filter(\.running).count
        return VStack(alignment:.leading,spacing:8) {
            HStack {
                Image(systemName:group ? "square.stack.3d.up.fill" : "server.rack").foregroundStyle(group ? Color.toolStatus : Color.toolLink)
                Text(group ? config?.name ?? "服务组" : "本机服务").font(.headline).lineLimit(1)
                Spacer()
                if group { Image(systemName:"chevron.right").foregroundStyle(.secondary) }
            }
            if group && config == nil {
                Label("新建服务组",systemImage:"plus.circle").foregroundStyle(Color.toolLink).frame(height:36)
            } else {
            HStack(alignment:.firstTextBaseline,spacing:4) {
                Text("\(running)").font(.title2.bold())
                Text("/ \(count) \(group ? "已就绪" : "运行中")").font(.callout).foregroundStyle(Color.settingsSecondary)
            }
            GeometryReader { geo in
                if group && count > 0 && count <= 16 {
                    HStack(spacing:4) {
                        ForEach(0..<count,id:\.self) { i in
                            Capsule().fill(i < running ? Color.panel(0x00BBA6,0x2BD9BD) : Color.toolField)
                        }
                    }
                } else {
                    Capsule().fill(Color.toolField).overlay(alignment:.leading) {
                        Capsule().fill(Color.toolActive).frame(width:geo.size.width*CGFloat(running)/CGFloat(max(1,count)))
                    }
                }
            }.frame(height:5.5)
            }
        }.padding(12).frame(maxWidth:.infinity).toolBox(group ? .panel(0xeaf4f3,0x203533) : .panel(0xeaf1f9,0x24303b))
    }
    @ViewBuilder func actions(_ row:DevService) -> some View {
        Button("服务详情") { selected = row.id }
        Button(model.favorites.contains(row.id) ? "取消收藏" : "收藏") { model.star(row.id) }
        Button("查看日志") { model.logs(row) }
        if row.port != 0 { Button("复制地址") { toolCopy(row.address) } }
        if model.controllable(row) {
            Divider()
            ForEach(row.running ? ["重新启动","停止"] : ["启动"],id:\.self) { verb in
                Button(verb) { model.perform(row,operation:verb) }.disabled(model.working)
            }
        }
        if row.config != nil && !row.running {
            Button("移除本地配置") {
                if toolConfirm("移除「\(row.name)」？","同时从服务组移除，保留程序及日志。","移除") {
                    model.locals.removeAll { $0.id == row.id }
                    for i in model.groups.indices { model.groups[i].members.removeAll { $0 == row.id } }
                    selected = nil; Task { await model.refresh() }
                }
            }.disabled(model.working)
        }
    }
    func detail(_ row:DevService) -> some View {
        VStack(spacing:8) {
            HStack {
                Button("开发服务",systemImage:"chevron.left") { selected = nil }.buttonStyle(.link)
                Spacer()
                Button { model.star(row.id) } label: {
                    Image(systemName:model.favorites.contains(row.id) ? "star.fill" : "star").foregroundStyle(.orange)
                }.buttonStyle(.plain).help("收藏")
            }.overlay { Text("服务详情").font(.headline) }.frame(height:43)
            ScrollView {
                VStack(alignment:.leading,spacing:12) {
                    VStack {
                        HStack {
                            DevLogo(item:row,size:44)
                            VStack(alignment:.leading,spacing:4) {
                                Text(row.displayName).font(.title3.bold()).lineLimit(1).truncationMode(.middle).help(row.displayName)
                                Text(row.docker.isEmpty ? row.source : "\(row.image) · Docker").lineLimit(1).truncationMode(.middle).foregroundStyle(Color.settingsSecondary).help(row.details)
                            }
                            Spacer(); DevBadge(row:row)
                        }
                        Divider()
                        Button { toolCopy(row.address);model.message = "地址已复制" } label: {
                            HStack { Label(row.port == 0 ? "未映射本机端口" : row.address,systemImage:"link");Spacer();Image(systemName:"doc.on.doc") }
                        }.buttonStyle(.link).disabled(row.port == 0)
                    }.padding(14).toolBox(.panel(0xeaf1f9,0x24303b))
                    Text("基本信息").font(.headline)
                    VStack(spacing:0) {
                        field("shippingbox",row.docker.isEmpty ? "可执行文件" : "镜像",row.details)
                        Divider()
                        if row.ports.isEmpty {
                            field("network","监听端口",row.port > 0 ? "\(row.port) / TCP" : "—")
                        } else {
                            ForEach(row.ports,id:\.self) { binding in
                                Button {
                                    if let address = binding.endpoint { toolCopy(address);model.message = "地址已复制" }
                                } label: {
                                    field("network",binding.local == nil ? "容器端口" : "本机 → 容器",binding.description)
                                }.buttonStyle(.plain).disabled(binding.local == nil).help(binding.description)
                            }
                        }
                        Divider()
                        field("clock",row.docker.isEmpty ? "进程 PID" : "运行时间",row.process.map { String($0.pid) } ?? (row.docker.isEmpty ? "—" : row.statusText))
                        Divider()
                        if row.config == nil && row.docker.isEmpty {
                            field("square.stack.3d.up","服务组","外部进程 · 只读")
                        } else {
                            Button { model.openGroup(row) } label: {
                                let group = model.groups.first { $0.members.contains(row.id) }
                                field("square.stack.3d.up","服务组",(group?.name ?? "添加到新组")+"  ›")
                            }.buttonStyle(.plain).foregroundStyle(Color.toolLink)
                        }
                    }.padding(.horizontal,14).toolBox()
                    HStack { Text("资源占用").font(.headline);Spacer();Text(samples.isEmpty ? (row.running ? (sampled ? "暂无采样" : "采集中…") : "已停止") : "最近 1 分钟").font(.callout).foregroundStyle(.secondary) }
                    HStack(spacing:14) {
                        metric("CPU",samples.map(\.0),"%",.toolStatus)
                        Divider()
                        metric("内存",samples.map(\.1)," MB",.toolActive)
                    }.padding(14).frame(height:76).toolBox()
                    VStack(spacing:0) {
                        Button { model.logs(row) } label: { field("doc.text","查看日志",row.name+"  ›") }.buttonStyle(.plain)
                        Divider()
                        Button { port(row.port) } label: { field("network","进入端口管理","\(row.port)  ›") }.buttonStyle(.plain).disabled(row.port == 0)
                    }.padding(.horizontal,14).toolBox()
                }
            }
            HStack {
                Menu("更多操作") { actions(row) }.menuStyle(.borderlessButton).fixedSize()
                Spacer()
                if model.controllable(row) {
                    if row.running {
                        Button("停止服务…") { model.perform(row,operation:"停止") }.buttonStyle(ActionPill(width:99,ink:.panel(0xBE2336,0xFF878D)))
                    }
                    Button(row.running ? "重新启动…" : "启动…") { model.perform(row,operation:row.running ? "重新启动" : "启动") }.buttonStyle(ActionPill(width:108,ink:.toolLink))
                } else { Text("外部进程 · 只读").foregroundStyle(.secondary) }
            }.disabled(model.working).padding(.bottom,12)
        }.padding(.horizontal,13)
    }
    func field(_ icon:String,_ key:String,_ value:String) -> some View {
        HStack {
            Image(systemName:icon).foregroundStyle(Color.toolLink).frame(width:20)
            Text(key).fixedSize()
            Spacer()
            Text(value).foregroundStyle(Color.settingsSecondary).lineLimit(1).truncationMode(.middle).help(value)
        }.toolLine(43).contentShape(Rectangle())
    }
    func metric(_ title:String,_ data:[Double],_ suffix:String,_ tint:Color) -> some View {
        HStack {
            VStack(alignment:.leading) {
                Text(title).foregroundStyle(.secondary)
                Text(data.last.map { String(format:"%.1f",$0)+suffix } ?? "—").font(.headline).monospacedDigit()
            }
            Canvas { ctx,size in
                guard let peak = data.max(), data.count > 1 else { return }
                let points = data.enumerated().map { i,v in CGPoint(x:CGFloat(i)*size.width/CGFloat(data.count-1),y:size.height*(1-v/max(1,peak))) }
                var path = Path(); path.addLines(points)
                var fill = path
                fill.addLine(to:CGPoint(x:size.width,y:size.height))
                fill.addLine(to:CGPoint(x:0,y:size.height))
                fill.closeSubpath()
                ctx.fill(fill,with:.linearGradient(Gradient(colors:[tint.opacity(0.23),tint.opacity(0)]),startPoint:.zero,endPoint:CGPoint(x:0,y:size.height)))
                ctx.stroke(path,with:.color(tint),lineWidth:1.4)
            }.frame(height:28)
        }.frame(maxWidth:.infinity)
    }
}

struct DeveloperSettings: View {
    @ObservedObject var model = DevCenter.shared
    var body: some View {
        SettingsSection("本地开发服务中心",grouped:true) {
            HStack {
                Label("开发服务",systemImage:"server.rack")
                Spacer()
                Button("打开服务总览") { MemoryMonitor.shared.show(services:true) }
            }.toolLine(48)
            Divider()
            HStack { Text("本机启动项 · \(model.locals.count)"); Spacer(); Button("添加服务…",action:model.add) }.toolLine(48)
            Divider()
            HStack { Text("服务组 · \(model.groups.count)"); Spacer(); Button("管理服务组…",action:model.showGroups) }.toolLine(48)
        }
        Text("仅发现本机开发进程和本地 Docker 容器。外部进程只读，启动、停止和重启均需确认。").foregroundStyle(Color.settingsSecondary)
    }
}

struct LocalEditor: View {
    @ObservedObject var model: DevCenter
    @PanelState private var entry = LocalService()
    @PanelState private var port = ""
    @PanelState private var args = ""
    var valid: Bool {
        guard let n = UInt16(port),n > 0,!entry.name.isEmpty,!entry.directory.isEmpty,!entry.executable.isEmpty else { return false }
        return !model.locals.contains { $0.port == n }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            Text("添加本地服务").font(.headline).padding(.top,18)
            TextField("服务名称",text:$entry.name)
            TextField("监听端口（不可与已配置项重复）",text:$port)
            line(false)
            line(true)
            Text("启动参数，每行一个参数，直接执行所选程序。").font(.callout)
            TextEditor(text:$args).font(.system(.body,design:.monospaced)).frame(minHeight:65).border(Color.secondary.opacity(0.2))
            HStack {
                Spacer()
                Button("取消") { ToolWindows.shared.close("dev.add") }
                Button("仅保存") {
                    guard let n = UInt16(port) else { return }
                    entry.port = n
                    entry.arguments = args.components(separatedBy:.newlines).filter { !$0.isEmpty }
                    model.locals.append(entry)
                    ToolWindows.shared.close("dev.add")
                    Task { await model.refresh() }
                }.disabled(!valid).keyboardShortcut(.defaultAction)
            }
        }.padding(24).background(Color.toolSurface)
    }
    func line(_ folder:Bool) -> some View {
        HStack {
            Text(folder ? entry.directory : entry.executable).lineLimit(1).truncationMode(.middle)
            Spacer()
            Button(folder ? "选择工作目录…" : "选择可执行文件…") {
                let panel = NSOpenPanel()
                panel.canChooseFiles = !folder;panel.canChooseDirectories = folder
                guard panel.runModal() == .OK, let url = panel.url else { return }
                if folder { entry.directory = url.path }
                else if FileManager.default.isExecutableFile(atPath:url.path) {
                    entry.executable = url.path
                    if entry.directory.isEmpty { entry.directory = url.deletingLastPathComponent().path }
                    if entry.name.isEmpty { entry.name = url.lastPathComponent }
                } else { panel.message = "请选择可执行程序"; NSSound.beep() }
            }
        }
    }
}
