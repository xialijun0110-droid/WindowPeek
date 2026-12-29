import SwiftUI

// 浅色标题和选项共用一张卡片，深色标题独立，选项之间用细分隔线。
private struct ToolSettingsGroup<Rows: View>: View {
    let artwork: String
    let title: String
    let subtitle: String
    let height: CGFloat
    @Binding var enabled: Bool
    @ViewBuilder let rows: () -> Rows
    @Environment(\.colorScheme) private var scheme

    private var heading: some View {
        HStack(spacing: 10) {
            SettingsArtwork(artwork).frame(width: 80, height: 56).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.system(size: 14, weight: .semibold))
                Text(subtitle).font(.callout).foregroundStyle(Color.settingsSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Toggle(title, isOn: $enabled).settingsSwitch()
        }.frame(minHeight: height - 5)
    }

    var body: some View {
        if scheme == .dark {
            VStack(spacing: 8) {
                heading.padding(.horizontal, 4).padding(.bottom, 5)
                SettingsSection { rows() }
            }
        } else {
            SettingsSection {
                heading
                Divider()
                rows()
            }
        }
    }
}

// 整行均可展开，按钮仍支持键盘操作。
struct ToolSettingsDetails<Content: View>: View {
    let title: String
    let detail: String
    let symbol: String
    let tint: Color
    @ViewBuilder let content: () -> Content
    @PanelState private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        SettingsSection {
            Button {
                withAnimation(still ? nil : .smooth(duration: 0.17)) { expanded.toggle() }
            } label: {
                HStack(spacing: 12) {
                    SettingsIcon(symbol, tint)
                    Text(title)
                    Spacer(minLength: 4)
                    Text(detail).monospacedDigit().foregroundStyle(Color.settingsSecondary)
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                        .foregroundStyle(Color.settingsSecondary).rotationEffect(.degrees(expanded ? 90 : 0))
                        .accessibilityHidden(true)
                }.frame(minHeight: scheme == .dark ? 40 : 32).contentShape(Rectangle())
            }.buttonStyle(SettingsPressStyle())
                .accessibilityLabel(title)
                .accessibilityValue("\(detail)，\(expanded ? "已展开" : "已折叠")")
            if expanded {
                VStack(alignment: .leading, spacing: 0) {
                    Divider().padding(.leading, 34)
                    content()
                }
                .transition(.opacity)
            }
        }
        .clipped()
    }
}

// 只在占位内容换成真实读数时淡入一次。图层始终透明，短暂的底色过渡交给合成器，
// 避免 SwiftUI 在原生开关回弹期间每帧重算表单。关闭时立刻取消，不保留旧内容。
private struct ReadingReveal: NSViewRepresentable {
    let ready: Bool
    var surface: Color?
    @Environment(\.colorScheme) private var scheme

    final class RevealView: NSView {
        var ready: Bool?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> RevealView {
        let view = RevealView()
        view.wantsLayer = true
        view.setAccessibilityElement(false)
        return view
    }

    func updateNSView(_ view: RevealView, context: Context) {
        let previous = view.ready
        view.ready = ready
        guard let layer = view.layer else { return }
        guard ready, !context.environment.accessibilityReduceMotion,
              context.environment.colorSchemeContrast != .increased else {
            layer.removeAnimation(forKey: "reading")
            return
        }
        guard previous == false, !view.isHiddenOrHasHiddenAncestor else { return }
        let base = surface ?? Color(settingsRGB: scheme == .dark ? 0x1A1E20 : 0xF4F4F4)
        let fade = CABasicAnimation(keyPath: "backgroundColor")
        fade.fromValue = NSColor(base).withAlphaComponent(0.38).cgColor
        fade.toValue = NSColor(base).withAlphaComponent(0).cgColor
        fade.duration = 0.16
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(fade, forKey: "reading")
    }
}

struct ToolSettingsBar: View {
    let fraction: Double?
    let start: Color
    let end: Color
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        GeometryReader { proxy in
            Capsule().fill(.secondary.opacity(0.22))
                .overlay(alignment: .leading) {
                    if let fraction {
                        Capsule().fill(LinearGradient(colors: [start, end], startPoint: .leading, endPoint: .trailing))
                            .frame(width: proxy.size.width * min(1, max(0, fraction)))
                            .animation(still ? nil : .easeOut(duration: 0.18), value: fraction)
                    }
                }
        }.accessibilityHidden(true)
    }
}

struct ClipboardSettings<ShortcutView: View>: View {
    @ObservedObject var history: ClipHistory
    let add: () -> Void
    let willDisable: () -> Void
    @ViewBuilder let shortcut: () -> ShortcutView
    @Environment(\.colorScheme) private var scheme
    private final class Confirmation: ObservableObject {
        @Published var clearing = false
        @Published var retention: (days: Int, count: Int?)?
    }
    @StateObject private var confirmation = Confirmation()

    private var status: String {
        guard history.enabled else { return "已关闭" }
        guard history.loaded else { return history.error == nil ? "正在读取历史…" : "读取失败" }
        if history.error != nil { return "保存失败，已暂停" }
        if history.accessWarning != nil { return "记录受限" }
        return history.paused ? "已暂停" : "正在记录"
    }

    private func changeRetention(_ days: Int) {
        guard history.enabled else { return }
        // 写入 days 会立即清理历史，先按同一规则计算本次影响。
        if days < history.days {
            // 记录关闭或尚未解锁时无法预估数量，不为预览而读取磁盘。
            guard history.loaded else {
                confirmation.retention = (days, nil)
                return
            }
            let kept = ClipPolicy.prune(history.entries, days: days, now: Date())
            let count = history.entries.count - kept.count
            if count > 0 {
                confirmation.retention = (days, count)
                return
            }
        }
        history.days = days
    }

    private func toggleHistory(_ enabled: Bool) {
        if !enabled { willDisable() }
        history.setEnabled(enabled, waitForSave: false)
    }

    var body: some View {
        let foreground = history.enabled ? Color.primary : Color.settingsSecondary
        let ready = history.enabled && history.loaded
        ToolSettingsGroup(artwork: "history", title: "剪贴板历史",
                          subtitle: "记录新复制的文本、图片和文件引用", height: 76,
                          enabled: Binding(get: { history.enabled }, set: toggleHistory)) {
            HStack(spacing: 12) {
                SettingsIcon("clock.arrow.circlepath", history.paused ? .orange : .green)
                // 状态变化时固定数量列，避免“读取中”和实际条数交换时横跳。
                Text(status).frame(minWidth: 104, alignment: .leading)
                    .foregroundStyle(foreground)
                Text(ready ? "\(history.entries.count) 条" : "— 条")
                    .monospacedDigit().foregroundStyle(foreground)
                    .overlay { ReadingReveal(ready: ready).allowsHitTesting(false) }
                Spacer(minLength: 4)
                Button(history.paused ? "继续记录" : "暂停记录") { history.setPaused(!history.paused) }
                    .disabled(!history.loaded || history.error != nil)
            }.frame(minHeight: 47)
                .disabled(!history.enabled)
            Divider().padding(.leading, 34)
            if let error = history.error ?? history.accessWarning {
                HStack {
                    Label(error, systemImage: "exclamationmark.triangle").fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    if history.error != nil { Button("重试") { history.retry() } }
                }.font(.callout).padding(.vertical, 8)
                Divider().padding(.leading, 34)
            }
            shortcut().frame(minHeight: scheme == .dark ? 47 : 42)
                .foregroundStyle(foreground)
                .disabled(!history.enabled)
        }
        SettingsSection("存储与清理") {
            HStack(spacing: 12) {
                SettingsIcon("calendar", .orange)
                Text("普通记录保留时间").foregroundStyle(foreground)
                Spacer()
                Picker("普通记录保留时间", selection: Binding(get: { history.days }, set: changeRetention)) {
                    ForEach(ClipPolicy.days, id: \.self) { days in Text("\(days) 天").tag(days) }
                }.labelsHidden().fixedSize()
            }.frame(minHeight: scheme == .dark ? 47 : 42)
            .alert("缩短普通记录保留时间？", isPresented: Binding(
                get: { confirmation.retention != nil },
                set: { if !$0 { confirmation.retention = nil } }
            ), presenting: confirmation.retention) { change in
                Button("取消", role: .cancel) {}
                Button("缩短保留时间", role: .destructive) { history.days = change.days }
            } message: { change in
                if let count = change.count {
                    Text("改为 \(change.days) 天后，会立即清理过期的普通记录，无法撤销。目前有 \(count) 条，收藏会保留。")
                } else {
                    Text("历史尚未载入。改为 \(change.days) 天后，超过期限的普通记录会自动删除，无法撤销。收藏会保留。")
                }
            }
            Divider().padding(.leading, 34)
            HStack(spacing: 12) {
                SettingsIcon("trash", .red)
                Text("最多 \(ClipPolicy.limit) 条或 \(ClipPolicy.budget / 1_048_576) MB，收藏不自动清除")
                    .foregroundStyle(foreground)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("清空历史…", role: .destructive) { confirmation.clearing = true }
                    .disabled(history.entries.isEmpty)
            }.frame(minHeight: scheme == .dark ? 47 : 42)
        }.padding(.top, 8)
        .disabled(!history.enabled)
        .alert("清空所有剪贴板历史？", isPresented: $confirmation.clearing) {
            Button("取消", role: .cancel) {}
            Button("全部清空", role: .destructive) { history.clear() }
        } message: { Text("将移除「\(AppBrand.name)」保存的记录和收藏，系统剪贴板和原文件会保留。") }
        SettingsSection("隐私") {
            HStack(spacing: 12) {
                SettingsIcon("hand.raised.fill", .blue)
                Text("不记录这些应用").foregroundStyle(foreground)
                if history.excluded.count > 1 {
                    Text("\(history.excluded.count) 个").foregroundStyle(Color.settingsSecondary).monospacedDigit()
                }
                Spacer()
                Button("添加应用…", action: add)
            }.frame(minHeight: scheme == .dark ? 47 : 42)
            ForEach(history.excluded, id: \.self) { id in
                Divider().padding(.leading, 34)
                SettingsApplicationRow(id: id) { name in
                    Button { history.excluded.removeAll { $0 == id } } label: {
                        Image(systemName: "minus.circle").frame(width: 26, height: 26).contentShape(Rectangle())
                    }.buttonStyle(SettingsPressStyle()).foregroundStyle(Color.settingsSecondary)
                        .accessibilityLabel("移除 \(name)").help("移除 \(name)")
                }.frame(minHeight: scheme == .dark ? 47 : 42)
            }
        }.padding(.top, 8)
        .disabled(!history.enabled)
    }
}

// 两处应用名单按标识复用名称和图标，开关、记录数或监控读数更新时不重复访问工作区。
private struct SettingsApplicationRow<Action: View>: View {
    private final class Application: ObservableObject {
        let name: String
        let icon: NSImage?

        init(id: String) {
            let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
            name = url?.deletingPathExtension().lastPathComponent ?? id
            icon = url.map { NSWorkspace.shared.icon(forFile: $0.path) }
        }
    }

    let id: String
    @ViewBuilder let action: (String) -> Action
    @StateObject private var application: Application
    @Environment(\.isEnabled) private var enabled

    init(id: String, @ViewBuilder action: @escaping (String) -> Action) {
        self.id = id
        self.action = action
        _application = StateObject(wrappedValue: Application(id: id))
    }

    var body: some View {
        HStack(spacing: 12) {
            if let icon = application.icon {
                Image(nsImage: icon).resizable().frame(width: 22, height: 22)
                    .opacity(enabled ? 1 : 0.5).accessibilityHidden(true)
            } else { SettingsIcon("app", .gray) }
            Text(application.name).lineLimit(1).truncationMode(.middle).help(id)
                .foregroundStyle(enabled ? Color.primary : Color.settingsSecondary)
            Spacer()
            action(application.name)
        }
    }
}

struct ThermalSettings: View {
    @ObservedObject var monitor: ThermalMonitor
    let spacing: CGFloat
    @Environment(\.colorScheme) private var scheme
    // 只记下可见范围。正常滚动时不发布位置变化，也不刷新设置行。
    private final class Viewport { var bottom: CGFloat? }
    @PanelState private var viewport = Viewport()
    @PanelState private var retainedHeight: CGFloat?

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) { sections }
            .frame(minHeight: retainedHeight, alignment: .topLeading)
            .onGeometryChange(for: CGRect?.self) { $0.bounds(of: .scrollView) } action: { bounds in
                if let bounds, bounds.minY > -SettingsLayout.topInset {
                    viewport.bottom = bounds.maxY - SettingsLayout.bottomInset
                } else {
                    viewport.bottom = nil
                    if retainedHeight != nil { retainedHeight = nil }
                }
            }
    }

    private func toggleMonitoring(_ enabled: Bool) {
        // 手动调速草稿关闭时会重置，小窗口仍需保住当前可见范围。
        if !enabled { retainedHeight = viewport.bottom }
        monitor.setEnabled(enabled)
    }

    @ViewBuilder private var sections: some View {
        let reading = monitor.enabled ? monitor.reading : nil
        let layout = reading.map(ThermalSettingsLayout.init) ?? monitor.lastLayout
        // 状态变化和首个样本到达时都保持上方图表等高，避免开关从指针下移走。
        TemperatureTrend(monitor: monitor)
        SettingsSection {
            HStack(spacing: 12) {
                SettingsIcon("fanblades.fill", .cyan)
                VStack(alignment: .leading, spacing: 3) {
                    Text("菜单栏显示风扇与温度").fontWeight(.medium)
                    Text("每 3 秒刷新，关闭后停止采样和调速")
                        .font(.callout).foregroundStyle(Color.settingsSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Toggle("菜单栏显示风扇与温度", isOn: Binding(get: { monitor.enabled }, set: toggleMonitoring))
                    .settingsSwitch()
            }.frame(minHeight: scheme == .dark ? 55 : 50)
            Divider().padding(.leading, 34)
            ThermalSettingsReadings(reading: reading, layout: layout)
                .overlay { ReadingReveal(ready: reading?.available == true).allowsHitTesting(false) }
        }
        // 关闭和等待首帧时保留相同的视图身份，避免重建控制面板和丢失详情展开状态。
        FanControls(controller: monitor.control, compact: false, inactive: reading == nil)
            .padding(.top, 7)
        ThermalSensorDetails(reading: reading, sensors: layout?.sensors ?? [])
            .padding(.top, 9)
    }
}

private struct TemperatureTrend: View {
    @ObservedObject var monitor: ThermalMonitor
    private var reading: ThermalReading? { monitor.enabled ? monitor.reading : nil }
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var still
    @PanelState private var readings: [Double] = []

    private var average: Double? { reading?.average }
    private var value: String { average.map { String(format: "%.1f°", $0) } ?? "—" }
    private var detail: String {
        guard monitor.enabled else { return "监控已关闭" }
        guard let reading else { return "正在读取…" }
        guard let peak = reading.peak, average != nil else { return "暂无读数" }
        return "最高 \(ThermalReading.temperature(peak))"
    }

    private var tint: Color {
        Color(settingsRGB: scheme == .dark ? 0x4DDFCC : 0x008BCC)
    }

    var body: some View {
        HStack(spacing: 17) {
            ZStack {
                Circle().stroke(tint.opacity(0.16), lineWidth: 6)
                // 首次淡入真实刻度，后续样本间再插值，关闭时立即移除旧读数。
                if let average {
                    Circle().trim(from: 0, to: min(1, max(0, average / 125)))
                        .stroke(tint, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(still ? nil : .easeOut(duration: 0.18), value: average)
                }
                Text(value).font(.system(size: 16, weight: .semibold))
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.82)
            }.frame(width: 68, height: 68)
                .overlay {
                    ReadingReveal(ready: average != nil, surface: scheme == .dark ? Color(settingsRGB: 0x203835) : nil)
                        .padding(-3).allowsHitTesting(false)
                }
                .help("温度环刻度为 0–125°C，仅用于对比读数")
            VStack(alignment: .leading, spacing: 10) {
                Text("CPU 平均温度").font(.system(size: 14, weight: .semibold))
                Text(detail).monospacedDigit()
                    .foregroundStyle(Color.settingsSecondary)
            }.fixedSize().frame(minWidth: 104, alignment: .leading)
            trend.frame(maxWidth: 292).frame(maxWidth: .infinity, alignment: .trailing).frame(height: 68)
        }
        .padding(.horizontal, 26).frame(height: 112)
        .background {
            if scheme == .dark {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(LinearGradient(colors: [Color(settingsRGB: 0x203835), Color(settingsRGB: 0x203131)],
                                         startPoint: .leading, endPoint: .trailing))
            } else {
                SettingsCardBackground()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("CPU 平均温度 \(value)，\(detail)")
        // 只消费已有的采样。即使两次温度相同也保留两个点，随视图销毁一并清空。
        .onReceive(monitor.$reading) { reading in
            guard monitor.enabled, let value = reading?.average else { readings.removeAll(); return }
            readings.append(value)
            if readings.count > 28 { readings.removeFirst() }
        }
    }

    @ViewBuilder private var trend: some View {
        if average == nil {
            Image(systemName: "waveform.path.ecg").font(.title2).foregroundStyle(.secondary)
        } else if let low = readings.min(), let high = readings.max() {
            Canvas { context, size in
                // 第一笔采样只有一个点，第二笔到达再连线，不补造历史温度。
                if readings.count == 1 {
                    let dot = CGRect(x: 1, y: size.height / 2 - 3, width: 6, height: 6)
                    context.fill(Path(ellipseIn: dot), with: .color(tint))
                    return
                }
                let middle = (high + low) / 2
                let span = max(6, high - low)
                let plot = CGRect(origin: .zero, size: size).insetBy(dx: 2, dy: 8)
                var trace = Path()
                for (index, value) in readings.enumerated() {
                    let x = plot.minX + plot.width * CGFloat(index) / CGFloat(readings.count - 1)
                    let y = plot.midY - plot.height * (value - middle) / span
                    let point = CGPoint(x: x, y: y)
                    if index == 0 { trace.move(to: point) } else { trace.addLine(to: point) }
                }
                var area = trace
                area.addLine(to: CGPoint(x: plot.maxX, y: size.height))
                area.addLine(to: CGPoint(x: plot.minX, y: size.height))
                area.closeSubpath()
                context.fill(area, with: .linearGradient(Gradient(colors: [tint.opacity(0.32), tint.opacity(0.02)]),
                                                         startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
                context.stroke(trace, with: .color(tint),
                               style: StrokeStyle(lineWidth: contrast == .increased ? 2.5 : 1.6, lineJoin: .round))
            }
            .overlay {
                if readings.count == 1 {
                    Text("正在记录温度趋势…").font(.callout).foregroundStyle(Color.settingsSecondary)
                }
            }
            .help("最近 \(readings.count) 次 CPU 平均温度，\(ThermalReading.temperature(low)) 至 \(ThermalReading.temperature(high))")
        }
    }
}

struct MemorySettings<Preview: View, ShortcutView: View>: View {
    @ObservedObject var options: MemoryOptions
    @ViewBuilder let preview: (MonitorMenuStyle, MonitorMemoryStyle) -> Preview
    @ViewBuilder let shortcut: () -> ShortcutView

    // 每组只接收自己绘制所需的值，连续步进时不重做菜单栏预览和应用列表。
    var body: some View {
        MemoryDisplaySettings(status: $options.status, menuStyle: $options.menuStyle,
                              memoryStyle: $options.memoryStyle, overview: $options.overview,
                              preview: preview, shortcut: shortcut)
        MemoryAlertSettings(gigabytes: $options.gigabytes, threshold: options.threshold,
                            alerts: $options.alerts, minutes: $options.minutes)
        ProtectedApplications(options: options, protected: options.protected.sorted())
    }
}

@MainActor
private func memorySwitchRow(_ title: String, symbol: String, tint: Color, isOn: Binding<Bool>) -> some View {
    HStack(spacing: 12) {
        SettingsIcon(symbol, tint)
        Text(title)
        Spacer(minLength: 8)
        Toggle(title, isOn: isOn).settingsSwitch()
    }.frame(minHeight: 40)
}

private struct MemoryDisplaySettings<Preview: View, ShortcutView: View>: View {
    @Binding var status: Bool
    @Binding var menuStyle: MonitorMenuStyle
    @Binding var memoryStyle: MonitorMemoryStyle
    @Binding var overview: Bool
    let preview: (MonitorMenuStyle, MonitorMemoryStyle) -> Preview
    let shortcut: () -> ShortcutView
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        menuSettings
        if scheme != .dark {
            SettingsSection { overviewRows }
        }
    }

    private var menuSettings: some View {
        let memoryEnabled = status && menuStyle != .rates
        return ToolSettingsGroup(artwork: "memory", title: "在菜单栏显示系统监控",
                                 subtitle: "点按查看实时网速、内存和进程详情", height: 69,
                                 enabled: $status) {
            // 关掉菜单栏时保留选项和行高，不移动下方仍可操作的内存设置。
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    SettingsIcon("menubar.rectangle", status ? .teal : .gray)
                    Text("显示内容").foregroundStyle(status ? Color.primary : Color.settingsSecondary)
                    Spacer()
                    if scheme == .dark {
                        SettingsSegments(label: "显示内容", items: MonitorMenuStyle.allCases,
                                         selection: $menuStyle, width: 78, height: 22) { $0.rawValue }
                    } else {
                        Picker("显示内容", selection: $menuStyle) {
                            ForEach(MonitorMenuStyle.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }.labelsHidden().frame(width: 112)
                    }
                }.frame(minHeight: 40)
                Divider().padding(.leading, 34)
                HStack(spacing: 12) {
                    SettingsIcon("memorychip", memoryEnabled ? .green : .gray)
                    Text("内存显示方式").foregroundStyle(memoryEnabled ? Color.primary : Color.settingsSecondary)
                    Spacer()
                    Picker("内存显示方式", selection: $memoryStyle) {
                        ForEach(MonitorMemoryStyle.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.labelsHidden().frame(width: 151)
                }.frame(minHeight: 39)
                    .disabled(!memoryEnabled)
                Divider().padding(.leading, 34)
                HStack(spacing: 12) {
                    SettingsIcon("menubar.rectangle", .gray)
                    Text("菜单栏预览").foregroundStyle(status ? Color.primary : Color.settingsSecondary)
                    Spacer()
                    preview(menuStyle, memoryStyle)
                        .opacity(status ? 1 : 0.6)
                }.frame(minHeight: 47)
            }
            .disabled(!status)
            if scheme == .dark {
                Divider().padding(.leading, 34)
                overviewRows
            }
        }
    }

    @ViewBuilder private var overviewRows: some View {
        memorySwitchRow("窗口总览显示所属应用的内存总量", symbol: "rectangle.on.rectangle", tint: .blue, isOn: $overview)
        Divider().padding(.leading, 34)
        shortcut().frame(minHeight: scheme == .dark ? 41 : 36)
    }
}

private struct MemoryAlertSettings: View {
    @Binding var gigabytes: Int
    let threshold: UInt64
    @Binding var alerts: Bool
    @Binding var minutes: Int
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var still

    private var thresholdRow: some View {
        let total = ProcessInfo.processInfo.physicalMemory
        let ratio = Double(threshold) / Double(max(total, 1))
        return HStack(spacing: 12) {
            SettingsIcon("gauge.with.dots.needle.67percent", .indigo)
            VStack(alignment: .leading, spacing: 4) {
                Text("单个应用高占用阈值")
                if total > 0 {
                    HStack(spacing: 10) {
                        ToolSettingsBar(fraction: ratio, start: .purple, end: .indigo)
                            .frame(width: 86, height: 5)
                        Text("占本机 \(total / MemoryFormat.gib) GB 内存的 \(ratio, format: .percent.precision(.fractionLength(1)))")
                            .font(.callout).foregroundStyle(Color.settingsSecondary).monospacedDigit()
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }.padding(.vertical, 6)
            Spacer(minLength: 4)
            Text("\(gigabytes) GB").monospacedDigit().frame(minWidth: 48, alignment: .trailing)
                .contentTransition(still ? .identity : .numericText(value: Double(gigabytes)))
                .animation(still ? nil : .easeOut(duration: 0.12), value: gigabytes)
                .accessibilityHidden(true)
            Stepper("单个应用高占用阈值", value: $gigabytes, in: 1...128)
                .labelsHidden().fixedSize()
                .accessibilityValue("\(gigabytes) GB")
        }.frame(minHeight: 53)
    }

    var body: some View {
        let reminder = memorySwitchRow("持续高占用时提醒我", symbol: "bell.fill", tint: .orange, isOn: $alerts)
        // 阈值也供面板的「高占用」筛选和内存条使用，仅持续时间依赖提醒开关。
        return SettingsSection(scheme == .dark ? nil : "内存占用") {
            if scheme == .dark {
                reminder
                Divider().padding(.leading, 34)
                thresholdRow
            } else {
                thresholdRow
                Divider().padding(.leading, 34)
                reminder
            }
            Divider().padding(.leading, 34)
            MemoryDuration(alerts: alerts, minutes: $minutes)
        }
    }
}

// 连续调整阈值时，保持时长选择器的布局独立。
private struct MemoryDuration: View {
    let alerts: Bool
    @Binding var minutes: Int
    @Environment(\.colorScheme) private var scheme
    private let durations = [1, 3, 5, 10, 15]

    private var durationPicker: some View {
        Picker("持续时间", selection: $minutes) {
            ForEach(durations, id: \.self) { Text("\($0) 分钟").tag($0) }
        }.labelsHidden()
    }

    var body: some View {
        HStack(spacing: 12) {
            SettingsIcon("clock", alerts ? .cyan : .gray)
            Text("持续时间").foregroundStyle(alerts ? Color.primary : Color.settingsSecondary)
            Spacer(minLength: 4)
            if scheme == .dark {
                ViewThatFits(in: .horizontal) {
                    SettingsSegments(label: "持续时间", items: durations, selection: $minutes,
                                     width: 59, height: 22) { "\($0) 分钟" }
                    durationPicker.fixedSize()
                }
            } else {
                durationPicker.frame(width: 100)
            }
        }
        .frame(minHeight: scheme == .dark ? 41 : 36)
        .disabled(!alerts)
    }
}

private struct ProtectedApplications: View {
    let options: MemoryOptions
    let protected: [String]

    var body: some View {
        ToolSettingsDetails(title: "受保护的应用", detail: "\(protected.count) 个应用",
                                   symbol: "shield.lefthalf.filled", tint: .green) {
            if protected.isEmpty {
                Text("暂无受保护的应用").foregroundStyle(Color.settingsSecondary)
                    .padding(.leading, 34).frame(minHeight: 40)
            }
            ForEach(protected, id: \.self) { id in
                if id != protected.first { Divider().padding(.leading, 34) }
                SettingsApplicationRow(id: id) { name in
                    Button("取消保护") { options.toggleProtection(id) }
                        .accessibilityLabel("取消保护 \(name)")
                }.frame(minHeight: 40)
            }
        }
    }
}

// 与菜单栏共用读数和绘制方式，预览本身不启动采样。
struct MonitorMenuPreview: View {
    @ObservedObject private var monitor = MemoryMonitor.shared
    @ObservedObject private var feed = MemoryMonitor.shared.network
    @Environment(\.isEnabled) private var enabled
    let style: MonitorMenuStyle
    let display: MonitorMemoryStyle

    var body: some View {
        let label = MonitorMenuLabel(style: style, display: display, data: monitor.snapshot,
                                     network: feed.history, memoryFailed: monitor.failed, enabled: enabled)
        let ratesReady = style == .memory || feed.history.latest?.download != nil || feed.history.failed
        let memoryReady = style == .rates || monitor.snapshot != nil || monitor.failed
        MonitorPreviewContent(label: label, ready: enabled && ratesReady && memoryReady).equatable()
    }
}

// 关闭后其他功能仍可能采样。占位文字不变时，避免重复排版和生成 NSImage。
private struct MonitorPreviewContent: View, Equatable {
    let label: MonitorMenuLabel
    let ready: Bool
    @Environment(\.colorScheme) private var scheme

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.label == rhs.label && lhs.ready == rhs.ready }

    var body: some View {
        let surface = Color(settingsRGB: scheme == .dark ? 0x394353 : 0xE6E6E8)
        HStack(spacing: 10) {
            Image(nsImage: label.image(reservePreviewWidth: true)).renderingMode(.template)
                .overlay { ReadingReveal(ready: ready, surface: surface).allowsHitTesting(false) }
                .accessibilityLabel(label.description)
            Image(systemName: "wifi").accessibilityHidden(true)
            Image(systemName: "switch.2").accessibilityHidden(true)
        }
        .padding(.horizontal, 10).frame(height: 32)
        .background(surface, in: RoundedRectangle(cornerRadius: 7))
        .help(label.description)
    }
}
