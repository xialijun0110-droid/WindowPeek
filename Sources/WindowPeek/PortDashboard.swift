import AppKit
import SwiftUI

// 只在端口页可见时采样。关闭面板后由 SwiftUI 取消周期任务。
@MainActor final class PortModel: ObservableObject {
    @Published var entries: [LocalPort] = []
    @Published var names = UserDefaults.standard.dictionary(forKey: "portBookmarks") as? [String: String] ?? [:] {
        didSet { UserDefaults.standard.set(names, forKey: "portBookmarks") }
    }
    @Published var status = ""
    @Published var loading = false
    @Published var loaded = false
    @Published var refreshedAt: Date?
    @Published var selected: LocalPort?
    @Published var confirming = false
    @Published var stopping = false
    @Published var samples = [(Double, Double)]()
    private var pending = Set<LocalPort>()

    func refresh() async {
        guard !loading, !confirming, !stopping else { return }
        loading = true
        defer { loading = false }
        do {
            let result = try await Task.detached(priority: .utility) { try PortReader.read() }.value
            guard !Task.isCancelled, !confirming, !stopping else { return }
            if entries != result { entries = result }
            loaded = true
            refreshedAt = Date()
            if status == PortReader.Failure.read.localizedDescription { status = "" }
        } catch { status = error.localizedDescription }
    }

    func ask(_ port: LocalPort) {
        pending = Set(entries.filter { $0.pid == port.pid })
        confirming = true
    }

    func stop(_ port: LocalPort) async {
        guard confirming, !stopping else { return }
        let expected = pending
        confirming = false
        stopping = true
        defer { stopping = false }
        do {
            try await Task.detached { try PortReader.stop(port, related: expected) }.value
            for _ in 0..<5 {
                try await Task.sleep(for: .milliseconds(400))
                if MemoryReader.startTime(port.pid) != port.start { break }
            }
            entries = try await Task.detached { try PortReader.read() }.value
            if entries.contains(where: { $0.key == port.key }) { status = "停止请求已发送，端口仍被占用" }
            else { status = "端口 \(port.number) 已释放"; selected = nil }
        } catch { status = error.localizedDescription }
    }
}

struct PortDashboard: View {
    @ObservedObject var monitor: MemoryMonitor
    @ObservedObject var model: PortModel
    init(monitor: MemoryMonitor, model: PortModel, initialQuery: String = "") {
        self.monitor = monitor
        self.model = model
        _query = State(initialValue: initialQuery)
    }
    @PanelState private var query = ""
    @PanelState private var filter = "全部"
    @PanelState private var alias = ""
    @PanelState private var editing: LocalPort?
    @PanelState private var showPath = false
    @PanelState private var highlighted: LocalPort.ID?
    @PanelState private var hovered: LocalPort.ID?
    @PanelState private var showInfo = false
    @PanelState private var expanded = false
    @Environment(\.colorScheme) var scheme
    @Environment(\.accessibilityReduceMotion) var reduce
    private var favorites: [LocalPort] { LocalPort.favorites(model.entries, names: model.names) }
    private var rows: [LocalPort] {
        (filter == "收藏" ? favorites : model.entries).filter { item in
            guard filter == "全部" || filter == "收藏" || filter == item.transport else { return false }
            let name = "\(item.key) \(item.command) \(item.address) \(item.pid) \(model.names[item.key] ?? "")"
            return query.isEmpty || name.localizedStandardContains(query)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let port = model.selected {
                detail(port)
            } else {
                list
            }
            if !model.status.isEmpty {
                HStack {
                    Text(model.status).font(.callout)
                    Spacer()
                    Button("知道了") { model.status = "" }
                }.padding(12)
            }
        }
        .animation(reduce ? nil : .easeOut(duration: 0.15), value: model.selected)
        .onChange(of: filter) { _,_ in hovered = nil; highlighted = nil }
        .task {
            while !Task.isCancelled {
                await model.refresh()
                do { try await Task.sleep(for: .seconds(3)) } catch { break }
            }
        }
        .overlay {
            if let port = editing { bookmark(port) }
            else if model.confirming, let port = model.selected { stopDialog(port) }
        }
        .onChange(of: model.selected) { _, _ in model.samples = []; showPath = false; expanded = false; hovered = nil
            if let active = model.selected { highlighted = active.id } }
    }

    private func group(_ port: LocalPort) -> MemoryGroup? {
        monitor.snapshot?.groups.first { $0.processes.contains { $0.pid == port.pid && $0.started == port.start } }
    }

    private func editable(_ port: LocalPort) -> Bool {
        guard let owner = group(port), owner.root.pid != port.pid || owner.bundleID == nil,
              !monitor.options.protected.contains(owner.bundleID ?? ""),
              owner.bundleID != FanIPC.app else { return false }
        return PortReader.canStop(port)
    }

    private func name(_ port: LocalPort) -> String {
        model.names[port.key] ?? (port.command.isEmpty ? port.key : port.command)
    }

    private func begin(_ port: LocalPort) {
        alias = name(port)
        editing = port
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        model.status = NSPasteboard.general.setString(text, forType: .string) ? "已复制" : "复制失败"
    }

    @ViewBuilder private func menu(_ port: LocalPort) -> some View {
        Button("复制端口号") { copy(String(port.number)) }
        if let url = port.url {
            Button("复制网址") { copy(url.absoluteString) }
            Button("用浏览器打开") { NSWorkspace.shared.open(url) }
        }
        Divider()
        Button(model.names[port.key] == nil ? "收藏端口…" : "编辑别名…") { begin(port) }
        if model.names[port.key] != nil {
            Button("取消收藏") { model.names[port.key] = nil }
        }
    }

    private var list: some View {
        GeometryReader { proxy in
            let compact = proxy.size.height < 405
            let filtered = rows
            VStack(spacing: 0) {
                if !compact {
                    HStack(spacing: 9) { summary(false); summary(true) }.padding(.bottom, 10)
                }
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜索端口、应用或 PID", text: $query).textFieldStyle(.plain)
                    if !query.isEmpty { Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain) }
                }.padding(.horizontal, 10).frame(height: 31).background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
                SettingsSegments(label: "端口筛选", items: ["全部","收藏","TCP","UDP"], selection: $filter,
                                 width: max(45, (proxy.size.width - 30) / 4), height: 28, neutral: true,
                                 symbol: { ["全部":"square.grid.2x2.fill","收藏":"star.fill"][$0] }) { $0 }.padding(.vertical, 8)
                HStack {
                    Text("端口").frame(width: 82, alignment: .leading)
                    Text("进程与服务")
                    Spacer()
                    Text("状态").padding(.trailing, 39)
                }.font(.callout).foregroundStyle(.secondary).padding(.horizontal, 6).padding(.vertical, 6)
                Divider()
                if !model.loaded {
                    if model.status.isEmpty { ProgressView("正在读取端口…").frame(maxHeight: .infinity) }
                    else { Button("重试") { Task { await model.refresh() } }.frame(maxHeight: .infinity) }
                } else if filtered.isEmpty {
                    ContentUnavailableView(filter == "收藏" && query.isEmpty ? "在端口的更多菜单中添加收藏" : "没有匹配的端口", systemImage: "network")
                } else {
                    ScrollViewReader { reader in
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(filtered) { port in
                                    row(port).id(port.id)
                                    Divider().padding(.leading, 5)
                                }
                            }
                        }
                        .onAppear { if let highlighted { reader.scrollTo(highlighted, anchor: .center) } }
                    }
                }
                Divider()
                HStack {
                    Label("\(filtered.count) 个端口记录", systemImage: filter == "收藏" ? "star.fill" : "network")
                    Spacer()
                    if let date = model.refreshedAt {
                        TimelineView(.periodic(from:date,by:10)) { context in
                            if context.date.timeIntervalSince(date) < 10 { Text("刚刚更新") }
                            else { Text(date,style:.relative) + Text("前更新") }
                        }.foregroundStyle(.secondary)
                    }
                    Button { showInfo.toggle() } label: { Image(systemName:"info.circle").frame(width:20,height:20) }
                        .buttonStyle(.plain).help("端口来源与刷新时间")
                        .popover(isPresented:$showInfo) {
                            VStack(alignment:.leading,spacing:6) {
                                Text("仅显示本机可读取的端口，约每 3 秒刷新。")
                                if let date = model.refreshedAt { Text("最近更新 \(date.formatted(date:.omitted,time:.standard))") }
                            }.padding()
                        }
                }.font(.callout).padding(.vertical, 11)
            }.padding(.horizontal, 13)
        }
    }

    private func summary(_ saved: Bool) -> some View {
        let all = model.entries
        let total = saved ? model.names.count : all.count
        let count = saved ? Set(favorites.filter(\.online).map(\.key)).count : all.filter { $0.transport == "TCP" }.count
        let color: Color = saved ? .mint : .blue
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Image(systemName: saved ? "star.fill" : "network").foregroundStyle(color)
                Text(saved ? "常用服务" : "监听端口")
            }.font(.system(size: 12.5, weight: .semibold))
            HStack(alignment: .lastTextBaseline, spacing: 4) {
                Text(!model.loaded ? "—" : String(saved ? count : total)).font(.system(size: 22, weight: .bold))
                Text(saved ? "/ \(total) 正在监听" : "个").font(.callout).foregroundStyle(.secondary)
            }
            Group {
                if saved && (1...12).contains(total) {
                    HStack(spacing: 4) {
                        ForEach(0..<total, id: \.self) { index in Capsule().fill(index < count ? color : Color.secondary.opacity(0.22)) }
                    }
                } else {
                    GeometryReader { g in
                        Capsule().fill(saved || total == 0 ? Color.secondary.opacity(0.22) : Color.indigo)
                        Capsule().fill(color).frame(width: g.size.width * CGFloat(count) / CGFloat(max(1,total)))
                    }
                }
            }.frame(height: 6)
            HStack {
                if saved {
                    if model.loaded, let offline = favorites.first(where: { !$0.online }) {
                        let label = name(offline) + (total-count > 1 ? " 等 \(total-count) 项未监听" : "未监听")
                        Label(label,systemImage:"minus.circle").lineLimit(1).truncationMode(.middle).help(label)
                    } else { Text(total == 0 ? "暂无收藏" : model.loaded ? "全部正在监听" : "正在读取…") }
                }
                else { Text("TCP  \(count)"); Spacer(); Text("UDP  \(total-count)") }
            }.font(.system(size: 11.5, weight: .medium)).foregroundStyle(Color.memoryInk)
        }.monospacedDigit().padding(12).frame(maxWidth: .infinity)
            .background(color.opacity(scheme == .dark ? 0.09 : 0.045), in: RoundedRectangle(cornerRadius: 15))
            .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(.primary.opacity(0.08)))
    }

    private func row(_ port: LocalPort) -> some View {
        let owner = group(port)
        let active = (hovered ?? highlighted) == port.id
        return HStack(spacing: 6) {
            Button {
                highlighted = port.id
                if port.online { model.selected = port } else { begin(port) }
            } label: {
                HStack(spacing: 9) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(String(port.number))").font(.system(size: 15, weight: .semibold))
                        Text(port.transport).font(.caption).foregroundStyle(.secondary)
                    }.frame(width: 51, alignment: .leading)
                    if let owner { MemoryAppIcon(group: owner, size: 29) }
                    else { SettingsIcon(port.online ? "terminal" : "network", port.online ? .blue : .gray) }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(port.online ? (owner?.name ?? port.command) : name(port)).font(.system(size: 13.5, weight: .semibold))
                        Text(port.online ? "\(model.names[port.key] ?? port.address) · PID \(String(port.pid))" : "未找到监听进程")
                            .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }.lineLimit(1)
                    Spacer(minLength: 0)
                    HStack(spacing: 5) {
                        Circle().fill(port.online ? Color.mint : .secondary).frame(width: 7, height: 7)
                        Text(port.online ? "监听中" : "未监听")
                    }
                        .font(.system(size: 11.5)).foregroundStyle(port.online ? (scheme == .dark ? Color.mint : Color(settingsRGB:0x08745E)) : .secondary).fixedSize()
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            Menu { menu(port) } label: {
                Image(systemName:"ellipsis.circle").foregroundStyle(active ? Color.toolLink : .secondary)
                    .frame(width: 20,height: 24).accessibilityLabel("更多操作")
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }.frame(height: 58).padding(.horizontal, 5)
            .background(active ? Color.toolSelection : .clear,in:RoundedRectangle(cornerRadius:10))
            .onHover { inside in
                if inside { hovered = port.id } else if hovered == port.id { hovered = nil }
            }
            .contextMenu { menu(port) }
    }

    private func detail(_ port: LocalPort) -> some View {
        let owner = group(port)
        let proc = owner?.processes.first { $0.pid == port.pid }
        let live = model.entries.contains(port)
        return VStack(spacing: 0) {
            HStack {
                Button("端口管理", systemImage: "chevron.backward") { model.selected = nil }
                Spacer()
                Text("端口详情").font(.headline)
                Spacer()
                Button {
                    if model.names[port.key] == nil { begin(port) } else { model.names[port.key] = nil }
                } label: { Image(systemName: model.names[port.key] == nil ? "star" : "star.fill").foregroundStyle(.orange) }.frame(width: 66, alignment: .trailing)
            }.buttonStyle(.borderless).padding()
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    VStack {
                        HStack {
                            if let owner { MemoryAppIcon(group: owner, size: 50) }
                            else { SettingsIcon("terminal", .blue) }
                            VStack(alignment: .leading) {
                                Text(name(port)).font(.callout).lineLimit(1)
                                Text(String(port.number)).font(.title.bold()) + Text("  " + port.transport).foregroundColor(.secondary)
                            }
                            Spacer()
                            Text(live ? "● 监听中" : "已停止监听").foregroundStyle(live ? Color.toolStatus : .secondary)
                        }
                        Divider()
                        HStack {
                            Text(port.url?.absoluteString ?? "\(port.address):\(port.number)").foregroundStyle(.tint).lineLimit(1)
                            Spacer()
                            if let u = port.url {
                                Button("复制地址", systemImage: "doc.on.doc") { copy(u.absoluteString) }
                                Button("用浏览器打开", systemImage: "arrow.up.right.square") { NSWorkspace.shared.open(u) }.disabled(!live)
                            }
                        }.buttonStyle(.borderless).labelStyle(.iconOnly)
                    }.padding(14).background(.blue.opacity(0.07), in: RoundedRectangle(cornerRadius: 14))
                    Text("进程信息").font(.headline)
                    VStack(spacing: 0) {
                        info("进程名称", "cpu", port.command)
                        info("启动来源", "macwindow", owner?.name ?? "未知")
                        info("进程 PID", "number", String(port.pid))
                        info("监听地址", "network", port.address)
                        let elapsed = Int(Double(mach_absolute_time() &- port.start) * Self.tick)
                        info("运行时间", "clock", port.start == 0 ? "—" : "\(elapsed / 3600) 小时 \(elapsed / 60 % 60) 分钟")
                        if showPath, let path = PortReader.path(port.pid), live {
                            Text(path).textSelection(.enabled).font(.callout).padding(10)
                        }
                    }.background(Color.toolCard, in: RoundedRectangle(cornerRadius: 13))
                    Text("资源占用").font(.headline)
                    HStack {
                        metric("CPU", MemoryFormat.cpu(proc?.cpu), model.samples.map(\.0), .mint)
                        Divider()
                        metric("内存", proc.map { MemoryFormat.bytes($0.bytes) } ?? "—", model.samples.map(\.1), .blue)
                    }.padding(12).background(Color.toolCard, in: RoundedRectangle(cornerRadius: 12))
                    relatedSection(port)
                }.padding(.horizontal, 14).padding(.bottom, 12)
            }
            Divider()
            HStack {
                Menu("更多操作") {
                    menu(port)
                    Button(showPath ? "隐藏运行路径" : "查看运行路径") { showPath.toggle() }.disabled(!live)
                }.fixedSize()
                Spacer()
                Button("停止进程…", role: .destructive) { model.ask(port) }
                    .foregroundStyle(.red).disabled(!live || !editable(port) || model.stopping)
                    .help("仅允许停止当前用户可核验的开发服务")
                Button("复制地址") { copy(port.url?.absoluteString ?? "\(port.address):\(port.number)") }.buttonStyle(.borderedProminent)
            }.padding(14)
        }.onChange(of: monitor.snapshot?.date, initial: true) { _, _ in
            if let proc { model.samples = Array((model.samples + [(proc.cpu ?? 0, Double(proc.bytes))]).suffix(30)) }
        }
    }

    private static let tick: Double = {
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        return Double(base.numer) / Double(base.denom) / 1e9
    }()

    private func relatedSection(_ port: LocalPort) -> some View {
        let peers = model.entries.filter { $0.pid == port.pid && $0.start == port.start }
        return VStack(spacing: 0) {
            Button { expanded.toggle() } label: {
                HStack {
                    Image(systemName:"network").foregroundStyle(Color.toolLink).frame(width:20)
                    Text("关联端口").fixedSize()
                    Spacer()
                    Text(peers.isEmpty ? "—" : peers.map { String($0.number) }.joined(separator:"、"))
                        .foregroundStyle(.secondary).lineLimit(1)
                    Image(systemName: "chevron.right").rotationEffect(.degrees(expanded ? 90 : 0))
                }.padding(.horizontal,14).frame(height:46).contentShape(Rectangle())
            }.disabled(peers.isEmpty)
            if expanded {
                ForEach(peers) { peer in
                    Divider().padding(.leading,40)
                    Button { model.selected = peer } label: {
                        HStack {
                            Text(peer.key).monospacedDigit()
                            Text(name(peer)).lineLimit(1)
                            Spacer()
                            Image(systemName:peer.id == port.id ? "checkmark" : "chevron.right")
                        }.frame(height:32).contentShape(Rectangle())
                    }.padding(.horizontal,16).disabled(peer.id == port.id)
                }
            }
        }.buttonStyle(.plain).background(Color.toolCard,in:RoundedRectangle(cornerRadius:12))
            .animation(reduce ? nil : .easeOut(duration:0.15),value:expanded)
    }

    private func related(_ port: LocalPort) -> String {
        model.entries.filter { $0.pid == port.pid && $0.start == port.start }.map(\.key).joined(separator: "、")
    }

    private func metric(_ label: String, _ text: String, _ values: [Double], _ color: Color) -> some View {
        HStack {
            VStack(alignment: .leading) { Text(label).font(.callout).foregroundStyle(.secondary); Text(text).font(.headline) }
            Spacer()
            Canvas { ctx, size in
                guard values.count > 1, let peak = values.max() else { return }
                var path = Path()
                for (i,value) in values.enumerated() {
                    let pt = CGPoint(x: size.width * Double(i) / Double(values.count-1), y: size.height * (1-value/max(peak,1)))
                    if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
                }
                ctx.stroke(path, with: .color(color), lineWidth: 1.5)
            }.frame(width: 65, height: 24)
        }.frame(maxWidth: .infinity)
    }

    private func info(_ label: String, _ icon: String, _ text: String) -> some View {
        HStack {
            Image(systemName: icon).foregroundStyle(.blue).frame(width: 20)
            Text(label).fixedSize()
            Spacer()
            Text(text).foregroundStyle(.secondary).textSelection(.enabled)
        }.padding(.horizontal, 14).frame(minHeight: 44).overlay(alignment: .bottom) { Divider().padding(.leading, 40) }
    }

    private func dialog<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ZStack {
            Color.black.opacity(0.23).contentShape(Rectangle()).onTapGesture {}
            VStack(alignment: .leading, spacing: 14, content: content).padding(20).frame(maxWidth: 334)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18)).shadow(radius: 10)
        }
    }

    private func bookmark(_ port: LocalPort) -> some View {
        dialog {
            Text("收藏 \(port.key)").font(.headline)
            TextField("服务别名", text: $alias)
            HStack {
                Spacer()
                Button("取消") { editing = nil }
                Button("保存") { model.names[port.key] = String(alias.prefix(60)); editing = nil }
                    .disabled(alias.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty).buttonStyle(.borderedProminent)
            }
        }
    }

    private func stopDialog(_ port: LocalPort) -> some View {
        dialog {
            Text("停止 \(name(port))？").font(.headline)
            Text("将向 PID \(String(port.pid)) 请求正常退出，影响端口 \(related(port))。未保存的工作可能丢失。")
            HStack {
                Spacer()
                Button("取消") { model.confirming = false }.keyboardShortcut(.cancelAction)
                Button("停止进程", role: .destructive) {
                    Task {
                        guard editable(port) else { model.confirming = false; model.status = "进程已变化或受保护"; return }
                        await model.stop(port)
                    }
                }.foregroundStyle(.red)
            }
        }
    }
}
