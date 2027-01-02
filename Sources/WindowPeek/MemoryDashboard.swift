import AppKit
import SwiftUI

// 命令行工具链未附带 SwiftUIMacros，明确使用 macOS 14 已支持的属性包装器。
typealias PanelState<Value> = SwiftUI.State<Value>

@MainActor
struct MemoryDashboard: View {
    @ObservedObject var monitor: MemoryMonitor
    @ObservedObject private var options: MemoryOptions
    @PanelState private var section = "系统资源"
    @PanelState private var serviceID: String?
    @PanelState private var portFilter = ""
    private var ports: Bool { section == "端口管理" }
    private var services: Bool { section == "开发服务" }
    @StateObject private var portModel = PortModel()
    @PanelState private var query = MemoryQuery()
    @PanelState private var selection = Set<String>()
    @PanelState private var detailID: String?
    @PanelState private var target: Int32?
    @FocusState private var searching: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var solid

    init(monitor: MemoryMonitor, target: Int32? = nil, services: Bool = false) {
        _section = State(initialValue: services ? "开发服务" : "系统资源")
        self.monitor = monitor
        self.options = monitor.options
        _target = State(initialValue: target)
    }

    private var panelBackground: Color {
        // 浅色面板使用不透明底色，避免背后的深色窗口降低进程文字的对比度。
        if ports || services { return .toolSurface }
        if scheme == .light { return Color(settingsRGB: 0xF5F5F7) }
        return solid ? Color(nsColor: .windowBackgroundColor) : .clear
    }

    var body: some View {
        GeometryReader { geo in
            let narrow = geo.size.width < 382
            let compact = geo.size.height < 510 || narrow
            VStack(spacing: 0) {
                if (!ports || portModel.selected == nil) && (!services || serviceID == nil) {
                    header
                    if detailID == nil {
                        SettingsSegments(label: "监控内容", items: ["系统资源", "端口管理", "开发服务"], selection: $section,
                                         width: max(70, (geo.size.width - 32) / 3), height: 28, neutral: true,
                                         symbol: { ["系统资源":"chart.bar.fill", "端口管理":"network", "开发服务":"server.rack"][$0] }) {
                            $0
                        }.padding(.bottom, 9)
                    }
                }
                if services {
                    DevDashboard(selected: $serviceID) { port in
                        serviceID = nil
                        portFilter = String(port)
                        section = "端口管理"
                    }
                } else if ports {
                    PortDashboard(monitor: monitor, model: portModel, initialQuery: portFilter).onDisappear { portFilter = "" }
                } else if let snapshot = monitor.snapshot {
                    let rows = filtered(snapshot, query: query)
                    MemoryPages(showDetail: detailID != nil) {
                        overview(snapshot, rows: rows, compact: compact, narrow: narrow)
                    } detail: {
                        if let detailID, let group = snapshot.groups.first(where: { $0.id == detailID }) {
                            detail(group, rows: rows, compact: compact)
                        } else { missing }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if monitor.failed {
                    NetworkSummary(feed: monitor.network, compact: compact)
                        .padding(.horizontal, 12)
                    ContentUnavailableView {
                        Label("暂时无法读取内存", systemImage: "memorychip")
                    } actions: { Button("重试") { monitor.refresh() } }
                } else {
                    ProgressView("正在读取进程…").frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                MemoryQuitFeedback(status: monitor.quitStatus, dismiss: monitor.dismissResult)
            }
            .background(panelBackground)
            .disabled(monitor.prompt != nil)
            .allowsHitTesting(monitor.prompt == nil)
            .accessibilityHidden(monitor.prompt != nil)
            .overlay {
                if let prompt = monitor.prompt {
                    MemoryQuitDialog(prompt: prompt, answer: monitor.respondToQuit)
                        .transition(.opacity)
                }
            }
        }
        .onChange(of: monitor.quitStatus.exited) { _, exited in
            selection.subtract(exited)
            if let id = detailID, exited.contains(id) { detailID = nil }
        }
        .onChange(of: monitor.snapshot?.date, initial: true) { _, _ in
            guard let snapshot = monitor.snapshot else { return }
            if let pid = target {
                self.target = nil
                detailID = snapshot.groups.first { $0.processes.contains { $0.pid == pid } }?.id ?? "unavailable"
            }
            if !selection.isEmpty { selection.formIntersection(snapshot.groups.map(\.id)) }
        }
        .onChange(of: detailID) { _, value in
            if value != nil { searching = false }
        }
        .onChange(of: query.scope) { _, _ in selection.removeAll() }
        .onChange(of: query.text) { _, _ in selection.removeAll() }
        .onExitCommand {
            if monitor.prompt != nil { monitor.respondToQuit(false) }
            else if services && serviceID != nil { serviceID = nil }
            else if ports && portModel.confirming { portModel.confirming = false }
            else if ports && portModel.selected != nil { portModel.selected = nil }
            else if detailID != nil { detailID = nil }
            else if !query.text.isEmpty { query.text = "" }
            else { monitor.close() }
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            if detailID != nil {
                Button { detailID = nil } label: {
                    Image(systemName: "chevron.backward").frame(width: 26, height: 28)
                }.help("返回应用列表").accessibilityLabel("返回应用列表")
            }
            if detailID == nil {
                Image(systemName: "waveform.path.ecg").symbolRenderingMode(.hierarchical)
                    .foregroundStyle(Color.blue).font(.system(size: 20)).accessibilityHidden(true)
            }
            Text(detailID == nil ? "系统监控" : "进程详情")
                .font(.system(size: 16, weight: .semibold)).accessibilityAddTraits(.isHeader)
            Spacer()
            Button {
                if services { Task { await DevCenter.shared.refresh() } }
                else if ports { Task { await portModel.refresh() } } else { monitor.refresh() }
            } label: {
                Image(systemName: "arrow.clockwise").frame(width: 28, height: 28)
            }.keyboardShortcut("r").help("刷新 ⌘R").accessibilityLabel("刷新")
            Button { monitor.openSettings() } label: {
                Image(systemName: "gearshape").frame(width: 28, height: 28)
            }.help("系统监控设置").accessibilityLabel("系统监控设置")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 9)
    }

    private func filtered(_ data: MemorySnapshot, query: MemoryQuery) -> [MemoryGroup] {
        let result = query.results(data, threshold: options.threshold, protected: options.protected,
                                   activity: monitor.activity)
        let exited = monitor.quitStatus.exited
        let available = exited.isEmpty ? result : result.filter { !exited.contains($0.id) }
        return query.scope == .suggested
            ? available.filter { monitor.canOfferQuit($0) }
            : available
    }

    private func overview(_ data: MemorySnapshot, rows: [MemoryGroup], compact: Bool, narrow: Bool) -> some View {
        let selected = selection.isEmpty ? [] : rows.filter { selection.contains($0.id) && monitor.canOfferQuit($0) }
        // 快照在采样队列已按内存降序排列，所有分类和搜索结果使用同一把尺。
        let peak = data.groups.first?.bytes ?? 0
        let allQuery = MemoryQuery(text: query.text, scope: .all, order: query.order)
        func table(_ items: [MemoryGroup], _ filter: MemoryQuery) -> MemoryTable<MemoryGroup, some View> {
            MemoryTable(items: items, contextID: filter, sample: data.date, selection: selection,
                        protection: options.protected, threshold: options.threshold, quit: monitor.quitStatus) { _, group in
                row(group, peak: peak, narrow: narrow)
                    .overlay(alignment: .bottom) {
                        Divider().padding(.leading, 68).accessibilityHidden(true)
                    }
            }
        }
        return VStack(spacing: 0) {
            MemorySummary(snapshot: data, points: monitor.activity.system, network: monitor.network, compact: compact)
                .padding(.bottom, compact ? 7 : 10).padding(.horizontal, 12)
            if narrow {
                HStack(spacing: 6) {
                    search
                    filters.pickerStyle(.menu).fixedSize()
                }.padding(.horizontal, 12)
            } else {
                search.padding(.horizontal, 12)
                MemoryFilters(scope: $query.scope).padding(.horizontal, 12).padding(.top, 7)
            }
            HStack(spacing: 8) {
                Text("应用与进程 · \(rows.count)").lineLimit(1)
                Spacer(minLength: 2)
                sort("CPU", .cpu, width: 58)
                sort("内存", .memory, width: 78)
                Color.clear.frame(width: 24, height: 1)
            }.font(.callout).foregroundStyle(Color.memoryInk).padding(.horizontal, 15).padding(.top, 4)
            Divider()
            MemoryGroupList(
                all: table(query.scope == .all ? rows : filtered(data, query: allQuery), allQuery),
                filtered: query.scope == .all ? nil : table(rows, query)
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityHidden(rows.isEmpty)
            .overlay {
                if rows.isEmpty {
                    ContentUnavailableView(emptyTitle, systemImage: query.text.isEmpty ? "tray" : "magnifyingglass")
                }
            }
            Divider()
            footer(data, selected: selected, narrow: narrow)
        }
    }

    private func footer(_ data: MemorySnapshot, selected: [MemoryGroup], narrow: Bool) -> some View {
        HStack(spacing: 7) {
            if monitor.quitStatus.isBusy {
                ProgressView().controlSize(.small)
                Text("正在退出 \(monitor.quitStatus.pending.count) 个应用…")
                Spacer()
            } else if selected.isEmpty {
                Image(systemName: "cpu").foregroundStyle(.teal).accessibilityHidden(true)
                Text("\(data.groups.compactMap(\.bundleID).count) 个应用组")
                Text("·").foregroundStyle(.secondary)
                Text("\(data.groups.reduce(0) { $0 + $1.processes.count }) 个可读进程")
                Spacer()
                Image(systemName: "info.circle").foregroundStyle(.secondary)
                    .help("统计当前可读取的全部进程。应用组包含主进程和归属明确的子进程，合计仅供参考。")
                    .accessibilityLabel("仅统计可读取的进程，应用合计仅供参考")
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text("已选 \(selected.count) 个应用").fontWeight(.medium)
                    let total = selected.reduce(UInt64(0)) { $0 + $1.bytes }
                    Text("合计占用 \(MemoryFormat.bytes(total))").font(.caption).foregroundStyle(Color.memoryInk)
                }
                Spacer(minLength: 0)
                Button("取消选择") { selection.removeAll() }.buttonStyle(.link)
                Button(narrow ? "退出…" : "退出所选应用…") { monitor.requestQuit(selected, force: false) }
                    .accessibilityLabel("退出所选应用")
            }
        }
        .font(.callout).monospacedDigit().padding(.horizontal, narrow ? 10 : 15)
        .frame(minHeight: 48)
    }

    private var emptyTitle: String {
        if !query.text.isEmpty { return "没有匹配的应用或进程" }
        switch query.scope {
        case .large: return "没有达到 \(options.gigabytes) GB 的应用"
        case .protected: return "没有正在运行的受保护应用"
        case .suggested: return "暂无建议退出的应用"
        default: return "暂无可显示的进程"
        }
    }

    private var filters: some View {
        Picker("筛选应用", selection: $query.scope) {
            ForEach(MemoryScope.allCases, id: \.self) { scope in Text(scope.rawValue).tag(scope) }
        }.labelsHidden()
    }

    private var search: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(Color.memoryInk)
            TextField("搜索应用、进程或 PID", text: $query.text)
                .textFieldStyle(.plain).focused($searching)
            if !query.text.isEmpty {
                Button { query.text = ""; searching = true } label: {
                    Image(systemName: "xmark.circle.fill").frame(width: 22, height: 24)
                }.buttonStyle(.plain).accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 10).frame(height: 30)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(searching ? Color.accentColor : .clear))
    }

    private func sort(_ title: String, _ order: MemoryOrder, width: CGFloat) -> some View {
        Button { query.order = order } label: {
            HStack(spacing: 3) {
                if query.order == order { Image(systemName: "chevron.down").font(.caption.bold()) }
                Text(title)
            }
            .foregroundStyle(query.order == order ? Color.accentColor : Color.memoryInk)
            .frame(width: width, height: 28, alignment: .trailing).contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityLabel("按\(title)从高到低排序")
            .accessibilityAddTraits(query.order == order ? .isSelected : [])
            .help(order == .cpu ? "按 CPU 使用率排序，100% 代表一个逻辑核心" : "按应用内存总量排序")
    }

    private func row(_ group: MemoryGroup, peak: UInt64, narrow: Bool) -> some View {
        let canQuit = monitor.canOfferQuit(group)
        let checked = canQuit && selection.contains(group.id)
        let locked = group.bundleID.map(options.protected.contains) ?? false
        let growing = monitor.activity.growing(group.id)
        let quitting = monitor.quitStatus.pending.contains(group.id)
        let issue = monitor.quitStatus.result?.issues[group.id]
        return HStack(spacing: 8) {
            if canQuit {
                Toggle(group.name, isOn: Binding(get: { checked }, set: { value in
                    if value { selection.insert(group.id) } else { selection.remove(group.id) }
                })).labelsHidden().toggleStyle(.checkbox).frame(width: 22, height: 30)
                    .accessibilityLabel("选择 \(group.name)")
            } else {
                Image(systemName: locked ? "shield.fill" : "lock")
                    .foregroundStyle(locked ? Color.green : Color.memoryInk).frame(width: 22)
                    .help(locked ? "已保护" : "仅查看").accessibilityLabel(locked ? "已保护" : "仅查看")
            }
            Button { detailID = group.id } label: {
                HStack(spacing: 8) {
                    MemoryAppIcon(group: group, size: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(group.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                        if quitting {
                            Label("正在退出…", systemImage: "hourglass").font(.caption).foregroundStyle(Color.accentColor)
                        } else if let issue {
                            Label { Text(issue).lineLimit(1).truncationMode(.tail) } icon: {
                                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
                            }.font(.caption).help(issue)
                        } else if narrow {
                            Text("CPU  \(MemoryFormat.cpu(group.cpu))").font(.caption).foregroundStyle(Color.memoryInk)
                        } else {
                            Text(growing ? "持续增长" : group.processes.count > 1
                                 ? "\(group.processes.count) 个进程" : "PID \(String(group.root.pid))")
                                .font(.caption).foregroundStyle(Color.memoryInk)
                        }
                    }
                    Spacer(minLength: 0)
                    if !narrow {
                        MemoryMeter.cpu(group.cpu).frame(width: 58, alignment: .trailing)
                    }
                    MemoryMeter.memory(group.bytes, peak: peak, threshold: options.threshold)
                        .frame(width: 78, alignment: .trailing)
                }.lineLimit(1).monospacedDigit().contentShape(Rectangle()).frame(minHeight: 47)
            }.buttonStyle(.plain).help("查看 \(group.name) 的进程详情")
            Menu {
                commands(group, canQuit: canQuit)
            } label: {
                Image(systemName: "ellipsis.circle").frame(width: 24, height: 28)
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .frame(width: 24).accessibilityLabel("\(group.name) 的操作")
        }
        .padding(.horizontal, 15)
        .modifier(MemoryRowHighlight(selected: checked))
        // 复用行时直接显示新进程的数值，同一进程的采样更新仍保留动画。
        .transaction(value: group.id) { $0.disablesAnimations = true }
        .disabled(quitting)
        .contextMenu { commands(group, canQuit: canQuit) }
    }

    @ViewBuilder private func commands(_ group: MemoryGroup, canQuit: Bool) -> some View {
        Button("查看进程详情") { detailID = group.id }
        if let id = group.bundleID, let path = group.path {
            Button("切换到应用") {
                monitor.close()
                if MemoryReader.startTime(group.root.pid) == group.root.started,
                   let app = NSRunningApplication(processIdentifier: group.root.pid),
                   app.bundleIdentifier == id, app.activate(options: []) { return }
                monitor.onNotice?("应用已退出或无法切换")
            }
            Button("在访达中显示") {
                monitor.close()
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            }
            if canQuit || options.protected.contains(id) {
                Divider()
                Button(options.protected.contains(id) ? "取消保护" : "加入保护名单") {
                    selection.remove(group.id)
                    options.toggleProtection(id)
                }
            }
        }
        if canQuit && !monitor.quitStatus.isBusy {
            Divider()
            Button("退出应用…") { monitor.requestQuit([group], force: false) }
            Button("强制退出…", role: .destructive) { monitor.requestQuit([group], force: true) }
        }
    }

    private func stepper(_ index: Int, rows: [MemoryGroup], back: Bool) -> some View {
        let label = back ? "上一个应用或进程" : "下一个应用或进程"
        return Button {
            if detailID != nil, rows.indices.contains(index) { detailID = rows[index].id }
        } label: {
            Image(systemName: back ? "chevron.up" : "chevron.down")
                .frame(width: 28, height: 26).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(!rows.indices.contains(index))
            .accessibilityLabel(label).help(label)
            .keyboardShortcut(detailID == nil ? nil : KeyboardShortcut(back ? .upArrow : .downArrow, modifiers: []))
    }

    private var missing: some View {
        ContentUnavailableView {
            Label("此进程已退出或无法读取", systemImage: "memorychip")
        } actions: { Button("返回应用列表") { detailID = nil } }
    }

    private func detail(_ group: MemoryGroup, rows: [MemoryGroup], compact: Bool) -> some View {
        let canQuit = monitor.canOfferQuit(group)
        return VStack(spacing: 0) {
            HStack {
                MemoryAppIcon(group: group, size: 38)
                VStack(alignment: .leading, spacing: 4) {
                    Text(group.name).font(.headline).lineLimit(1).truncationMode(.middle)
                    Text("\(group.processes.count) 个可读进程").font(.callout).foregroundStyle(Color.memoryInk)
                }
                Spacer()
                if rows.count > 1, let index = rows.firstIndex(where: { $0.id == group.id }) {
                    HStack(spacing: 0) {
                        stepper(index - 1, rows: rows, back: true)
                        stepper(index + 1, rows: rows, back: false)
                    }
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                }
                Menu("操作") { commands(group, canQuit: canQuit) }.fixedSize()
            }.padding(.horizontal, 16).padding(.bottom, 12)
            VStack(spacing: 10) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(MemoryFormat.bytes(group.bytes)).font(.system(size: 21, weight: .semibold))
                        Label("CPU  \(MemoryFormat.cpu(group.cpu))", systemImage: "cpu")
                            .foregroundStyle(Color.memoryInk, Color.teal)
                    }.monospacedDigit()
                    Spacer()
                    MemoryTrend(points: monitor.activity.points(group.id), ceiling: nil)
                        .frame(width: compact ? 108 : 155, height: compact ? 38 : 56)
                }
                if group.processes.count > 1 {
                    ProcessDistribution(group: group).help("前四个进程的内存占比，其余合并为灰色")
                }
            }.padding(12)
                .background(LinearGradient(colors: [.indigo.opacity(0.11), .cyan.opacity(0.12)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing),
                            in: RoundedRectangle(cornerRadius: 16))
                .padding(.horizontal, 12)
            if monitor.activity.growing(group.id) {
                Label("近 5 分钟持续增长，累计增加至少 512 MB", systemImage: "chart.line.uptrend.xyaxis")
                    .font(.callout).padding(.top, 6)
            }
            HStack {
                Text(group.processes.count > 1 && !compact ? "进程 / PID · 由应用统一管理" : "进程 / PID")
                    .lineLimit(1)
                Spacer()
                Text("CPU").frame(width: 58, alignment: .trailing)
                Text("内存").frame(width: 78, alignment: .trailing)
            }.font(.callout).foregroundStyle(Color.memoryInk).padding(.horizontal, 16).padding(.vertical, 10)
            Divider()
            MemoryTable(items: group.processes, contextID: group.id, sample: monitor.snapshot?.date ?? .distantPast,
                        threshold: options.threshold) { rank, process in
                HStack(spacing: 7) {
                    Circle().fill(ProcessDistribution.color(at: rank)).frame(width: 7, height: 7)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(process.name).lineLimit(1).truncationMode(.middle).help(process.name)
                        Text((group.root.pid == process.pid ? "主进程  " : "") + String(process.pid))
                            .font(.caption).foregroundStyle(Color.memoryInk)
                    }
                    Spacer(minLength: 0)
                    MemoryMeter.cpu(process.cpu).frame(width: 58, alignment: .trailing)
                    MemoryMeter.memory(process.bytes, peak: group.processes.first?.bytes ?? 0,
                                       threshold: options.threshold)
                        .frame(width: 78, alignment: .trailing)
                }.monospacedDigit().padding(.horizontal, 16)
                    .modifier(MemoryRowHighlight(selected: false))
                    .transaction(value: process.id) { $0.disablesAnimations = true }
                    .overlay(alignment: .bottom) { Divider().padding(.leading, 30) }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack {
                if monitor.quitStatus.pending.contains(group.id) {
                    ProgressView().controlSize(.small)
                    Text("正在退出…")
                } else if canQuit && !monitor.quitStatus.isBusy {
                    Button("强制退出…", role: .destructive) { monitor.requestQuit([group], force: true) }
                    Spacer()
                    Button("退出应用…") { monitor.requestQuit([group], force: false) }
                } else if let id = group.bundleID, options.protected.contains(id) {
                    Label("已保护", systemImage: "shield.fill")
                    Spacer()
                    Button("取消保护") { options.toggleProtection(id) }
                } else {
                    Label("此进程仅供查看", systemImage: "lock").foregroundStyle(Color.memoryInk)
                }
            }.padding(.horizontal, 16).frame(minHeight: 48)
        }
    }
}

struct MemoryAppIcon: View {
    let group: MemoryGroup
    let size: CGFloat
    @PanelState private var loaded: (key: String, image: NSImage)?
    private static let icons: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 96
        return cache
    }()

    var body: some View {
        Group {
            // 复用行时按 PID、启动时间和路径核对图标，避免显示上一行的应用。
            if let path = group.path {
                let key = "\(group.id):\(path)"
                if let image = loaded?.key == key ? loaded?.image : Self.icons.object(forKey: key as NSString) {
                    Image(nsImage: image).resizable()
                } else {
                    placeholder.task(id: key) {
                        guard !Task.isCancelled, let app = NSRunningApplication(processIdentifier: group.root.pid),
                              app.bundleURL?.path == path, let image = app.icon else { return }
                        Self.icons.setObject(image, forKey: key as NSString)
                        loaded = (key, image)
                    }
                }
            } else {
                placeholder
            }
        }.frame(width: size, height: size).accessibilityHidden(true)
    }

    private var placeholder: some View {
        let app = group.bundleID != nil
        return RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
            .fill((app ? Color.blue : Color.teal).gradient)
            .frame(width: size * 0.85, height: size * 0.85)
            .overlay {
                Image(systemName: app ? "macwindow" : "gearshape.2.fill")
                    .font(.system(size: size * 0.49, weight: .medium)).foregroundStyle(.white)
            }
    }
}
