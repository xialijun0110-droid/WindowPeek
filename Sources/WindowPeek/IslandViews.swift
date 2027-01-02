import AppKit
import SwiftUI

private extension AgentSession.Phase {
    var tint: Color {
        switch self {
        case .working: Color.toolLink
        case .waiting: Color.panel(0x9C5000,0xFFBF64)
        case .completed: Color.toolStatus
        case .failed: Color.panel(0xBC3030,0xFF9E94)
        case .stopped,.quiet: .secondary
        }
    }
}

struct IslandActivity: View {
    let phase: AgentSession.Phase
    @Environment(\.accessibilityReduceMotion) private var still
    @PanelState private var glowing = false

    var body: some View {
        Group {
            if phase == .working {
                Image(systemName: "waveform")
                    .symbolEffect(.variableColor.iterative, options: .repeating.speed(1.4), isActive: !still)
            } else {
                Image(systemName: phase.symbol)
                    .scaleEffect(glowing && !still ? 1.12 : 1)
                    .background {
                        if phase == .waiting {
                            Circle().fill(Color.orange.opacity(glowing ? 0.30 : 0.09)).frame(width: 21, height: 21)
                        }
                    }
            }
        }
        .font(.system(size: 15, weight: .semibold))
        .foregroundStyle(phase == .waiting ? Color.yellow : .white)
        .task(id: phase) {
            glowing = false
            guard !still, phase == .waiting else { return }
            for _ in 0..<4 {
                withAnimation(.easeInOut(duration: 0.44)) { glowing.toggle() }
                do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
            }
        }
    }
}

struct IslandHeader: View {
    @ObservedObject var island: TaskIsland

    // 顶部状态属于首个任务，另一来源仅在有活跃会话时显示。每个来源最多显示一次。
    static func sources(headline: AgentSource?, active: [AgentSession]) -> [AgentSource] {
        guard let headline else { return [] }
        guard let other = active.first(where: { $0.source != headline }) else { return [headline] }
        return [headline, other.source]
    }

    var body: some View {
        let headline = island.headline
        let active = island.active
        let sources = Self.sources(headline: headline?.source, active: active)
        let names = sources.map(\.rawValue).joined(separator: "、")
        Button {
            if island.pinned { island.collapse() } else { island.reveal() }
        } label: {
            if island.recording {
                RecordingCap(studio:.shared,meter:VoiceStudio.shared.meter,gap:island.geometry.gap)
            } else {
                IslandCap(sources: sources, phase: headline?.phase, count: active.count,
                          gap: island.geometry.gap, pinned: island.pinned)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(island.recording ? "录音控制，展开或收起" : "AI 任务，\(names)，\(active.count) 个活跃，\(headline?.phase.rawValue ?? "无任务")，\(island.pinned ? "收起" : "固定展开")")
    }
}

private struct IslandCap: View {
    let sources: [AgentSource]
    let phase: AgentSession.Phase?
    let count: Int
    let gap: CGFloat
    let pinned: Bool

    var body: some View {
        let side: CGFloat = gap > 0 ? 40 : 36
        let pairSize: CGFloat = gap > 0 ? 23 : 21
        HStack(spacing: 0) {
            HStack(spacing: -7) {
                if let first = sources.first {
                    AgentIcon(source: first, size: sources.count > 1 ? pairSize : 27).zIndex(1)
                    if sources.count > 1 { AgentIcon(source: sources[1], size: pairSize) }
                } else {
                    Image(systemName: "sparkles")
                }
            }
            .environment(\.colorScheme, .dark)
            .frame(width: side)
            if gap > 0 {
                Color.clear.frame(width: gap)
            } else {
                Text(sources.count == 1 ? sources[0].rawValue : "AI 任务")
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.92).frame(width: 76)
            }
            HStack(spacing: 3) {
                if pinned {
                    Image(systemName: "chevron.up")
                } else {
                    if let phase { IslandActivity(phase: phase) }
                    if count > 0 {
                        Text("\(count)").font(.callout.bold()).monospacedDigit().lineLimit(1).minimumScaleFactor(0.9)
                    }
                }
            }.frame(width: side)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black).contentShape(Rectangle())
    }
}

struct IslandBody: View {
    @ObservedObject var island: TaskIsland
    var body: some View {
        if island.recording {
            RecordingIsland(island:island,studio:.shared)
        } else {
            IslandContents(rows: island.snapshot.rows, notice: island.notice, action: island.open,
                       settings: { island.collapse(); island.settings?() }, pause: island.pause,
                       pinned: island.pinned, pin: island.togglePin, close: island.collapse, copy: island.copyCommand)
        }
    }
}

struct IslandContents: View {
    let rows: [AgentSession]
    let notice: String
    let action: (AgentSession) -> Void
    let settings: () -> Void
    let pause: () -> Void
    let pinned: Bool
    let pin: () -> Void
    let close: () -> Void
    let copy: (AgentSession) -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                Text("AI 任务").font(.system(size: 15, weight: .semibold))
                Text("\(rows.filter { $0.phase.active }.count) 个活跃")
                    .font(.callout).foregroundStyle(Color.settingsSecondary)
                Spacer()
                FridayToolButton("pause", "暂停监控", action: pause)
                FridayToolButton(pinned ? "pin.fill" : "pin", pinned ? "取消固定" : "固定展开", selected: pinned, action: pin)
                FridayToolButton("gearshape", "灵动岛设置", action: settings)
                FridayToolButton("xmark", "收起灵动岛", action: close)
            }.padding(.leading, 15).padding(.trailing, 9).frame(height: 42)
            Divider()
            if rows.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "waveform").font(.title2).foregroundStyle(Color.toolLink)
                    Text("暂无任务").font(.headline)
                    Text("开启的 AI 工具产生新活动后，会显示在这里。")
                        .font(.callout).foregroundStyle(Color.settingsSecondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    SessionRows(rows: rows, open: action, copy: copy).padding(6)
                }.scrollBounceBehavior(.basedOnSize)
            }
            Divider()
            HStack {
                Text(notice.isEmpty ? "最近 24 小时 · 本机" : notice)
                    .font(.callout).foregroundStyle(Color.settingsSecondary).lineLimit(1)
                Spacer()
                Button("查看全部", action: settings).buttonStyle(.link)
            }.padding(.horizontal, 16).frame(height: 37)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.toolSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .padding([.bottom, .horizontal], 3)
    }
}

struct SessionRows: View {
    let rows: [AgentSession]
    let open: (AgentSession) -> Void
    let copy: (AgentSession) -> Void
    @PanelState private var order: [String]?

    // 悬停时保持目标位置不动，状态仍实时变化；新会话追加到末尾。
    static func ordered(_ rows: [AgentSession], by order: [String]?) -> [AgentSession] {
        guard let order else { return rows }
        let current = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { a,_ in a })
        let ids = Set(order)
        return order.compactMap { current[$0] } + rows.filter { !ids.contains($0.id) }
    }

    // 同一个智能体在同名项目里并行运行时才补充短编号，正常任务不显示内部标识。
    static func repeatedProjects(_ rows: [AgentSession]) -> [AgentSource: Set<String>] {
        var seen = [AgentSource: Set<String>]()
        var repeated = [AgentSource: Set<String>]()
        for row in rows {
            if !seen[row.source, default: []].insert(row.project).inserted {
                repeated[row.source, default: []].insert(row.project)
            }
        }
        return repeated
    }

    var body: some View {
        let repeated = Self.repeatedProjects(rows)
        LazyVStack(spacing: 2) {
            ForEach(Self.ordered(rows, by: order)) { session in
                SessionLine(session: session,
                            distinguish: repeated[session.source]?.contains(session.project) == true,
                            action: open, copy: copy)
            }
        }
        .onHover { inside in order = inside ? rows.map(\.id) : nil }
        .onChange(of: rows.map(\.id)) { _, ids in
            if let order { self.order = order.filter(ids.contains) + ids.filter { !order.contains($0) } }
        }
        .onDisappear { order = nil }
    }
}

private struct SessionIdentity: View {
    let source: AgentSource
    let project: String
    var suffix: String? = nil
    var updated: Date? = nil

    var body: some View {
        HStack(spacing: 8) {
            AgentIcon(source: source, size: 40)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(source.rawValue).font(.body.weight(.semibold)).layoutPriority(1)
                    if let suffix {
                        Text(suffix).font(.system(.caption, design: .monospaced)).foregroundStyle(Color.settingsSecondary)
                    }
                }
                HStack(spacing: 4) {
                    Text(project).truncationMode(.middle)
                    if let updated {
                        Text("·")
                        Text(updated, style: .relative).fixedSize()
                    }
                }
                .font(.callout).foregroundStyle(Color.settingsSecondary)
            }
            .lineLimit(1)
        }
    }
}

private struct SessionLine: View {
    let session: AgentSession
    let distinguish: Bool
    let action: (AgentSession) -> Void
    let copy: (AgentSession) -> Void
    @PanelState private var inside = false
    private static let codexAvailable = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.codex") != nil
    private var canOpen: Bool { session.link != nil && Self.codexAvailable }

    private var summary: some View {
        HStack(spacing: 8) {
            SessionIdentity(source: session.source, project: session.project,
                            suffix: distinguish ? session.shortID : nil,
                            updated: session.phase.active ? nil : session.updated)
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 3) {
                Label(session.phase.rawValue, systemImage: session.phase.symbol)
                    .font(.callout.weight(.semibold)).foregroundStyle(session.phase.tint)
                Text(session.detail).font(.caption).foregroundStyle(Color.settingsSecondary)
            }.lineLimit(1).fixedSize()
        }
        .frame(maxWidth: .infinity, minHeight: 55)
        .accessibilityElement(children: .combine)
    }

    var body: some View {
        HStack(spacing: 5) {
            if canOpen {
                Button { action(session) } label: {
                    HStack(spacing: 5) {
                        summary
                        Image(systemName: "arrow.up.right")
                            .font(.callout.weight(.medium)).foregroundStyle(Color.settingsSecondary)
                            .frame(width: 28, height: 28).accessibilityHidden(true)
                    }.contentShape(Rectangle())
                }
                .buttonStyle(SettingsPressStyle()).accessibilityHint("打开 Codex 会话")
                .help("打开 Codex · \(session.project) · \(session.shortID)")
            } else {
                summary.help("\(session.source.rawValue) · \(session.project) · \(session.shortID)")
                FridayToolButton("doc.on.doc", "复制终端继续命令") { copy(session) }
                    .accessibilityLabel("复制 \(session.source.rawValue) · \(session.project) 的继续命令")
            }
        }
        .padding(.horizontal, 8).frame(height: 55)
        .background(inside ? Color.toolSelection : .clear, in: RoundedRectangle(cornerRadius: 10))
        .onHover { inside = $0 }
        .contextMenu { Button("复制继续命令") { copy(session) } }
    }
}

struct IslandSettings: View {
    @ObservedObject var island: TaskIsland
    let previewActive: Bool
    @PanelState private var onlyActive = false
    @PanelState private var sample: AgentSession.Phase = .working
    @PanelState private var previewOpen = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let enabledSources = island.sources
        let previewSources = AgentSource.allCases.filter { enabledSources.contains($0) }
        VStack(alignment:.leading,spacing:14) {
            VStack(spacing:0) {
                HStack(spacing:12) {
                    Image(systemName:"capsule.tophalf.filled").font(.system(size:22)).foregroundStyle(Color.toolLink)
                        .frame(width:42,height:42).background(Color.toolCard,in:RoundedRectangle(cornerRadius:12))
                    VStack(alignment:.leading,spacing:4) {
                        Text("在屏幕顶部显示任务").font(.headline)
                        Text("处理任务时显示，结束后自动收起。").font(.callout).foregroundStyle(Color.settingsSecondary)
                    }
                    Spacer()
                    Toggle("启用 AI 任务灵动岛",isOn:$island.enabled).settingsSwitch()
                }.padding(14)
                Divider().padding(.horizontal,14)
                HStack(spacing:12) {
                    ForEach(AgentSource.allCases,id:\.self) { source in
                        Toggle(isOn: source == .codex ? $island.codex : $island.claude) {
                            HStack(spacing: 4) {
                                AgentIcon(source: source, size: 24)
                                Text(source.rawValue).font(.body.weight(.medium))
                            }
                            .contentShape(Rectangle())
                        }
                        .toggleStyle(.checkbox)
                        .disabled(enabledSources == [source])
                    }
                    Spacer()
                    HStack(spacing:7) {
                        Text("悬停展开")
                        Toggle("悬停展开",isOn:$island.hover).settingsSwitch()
                    }
                }.padding(14)
            }.fridayGroup()
            Label("仅在开启后读取本机会话日志。显示项目目录名、阶段和时间，不保存对话，不代替你批准操作。",
                  systemImage:"lock.shield").font(.callout).foregroundStyle(Color.settingsSecondary)
                .fixedSize(horizontal:false,vertical:true)
            if island.enabled {
                HStack {
                    Text("最近 24 小时").font(.headline)
                    if island.reading { ProgressView().controlSize(.small) }
                    Spacer()
                    if !island.paused {
                        FridayToolButton("arrow.clockwise", "刷新任务", action: island.restart)
                    }
                    Button(island.paused ? "继续监控" : "暂停监控",action:island.pause)
                    Button("显示灵动岛",action:island.reveal).buttonStyle(.borderedProminent).disabled(island.paused)
                }
                if island.paused {
                    ContentUnavailableView("已暂停监控",systemImage:"pause.circle",description:Text("继续后会重新读取所选工具的状态。"))
                } else {
                    ForEach(AgentSource.allCases,id:\.self) { source in
                        if let note = island.snapshot.notes[source] {
                            HStack(spacing: 5) {
                                AgentIcon(source: source, size: 20)
                                Text(source.rawValue + " · " + note)
                                    .font(.callout).foregroundStyle(Color.settingsSecondary)
                            }
                        }
                    }
                    if !island.notice.isEmpty { Text(island.notice).font(.callout) }
                    if !island.snapshot.rows.isEmpty {
                        HStack {
                            Text("\(island.active.count) 个活跃 · \(island.snapshot.rows.count) 个会话").font(.callout).foregroundStyle(Color.settingsSecondary)
                            Spacer()
                            Toggle("只看活跃",isOn:$onlyActive).toggleStyle(.checkbox)
                        }
                        if onlyActive && island.active.isEmpty {
                            Text("当前没有活跃任务。").foregroundStyle(Color.settingsSecondary)
                        }
                        SessionRows(rows: onlyActive ? island.active : island.snapshot.rows, open: island.open, copy: island.copyCommand)
                            .padding(6).fridayGroup()
                        Text("点带箭头的任务返回 Codex，或复制命令继续会话。等待状态取决于工具写入的事件。")
                            .font(.callout).foregroundStyle(Color.settingsSecondary).fixedSize(horizontal:false,vertical:true)
                    }
                }
            } else {
                VStack(alignment:.leading,spacing:12) {
                    HStack {
                        Text("灵动岛预览").font(.headline)
                        Spacer()
                        Text("点击胶囊展开或收起").font(.callout).foregroundStyle(Color.settingsSecondary)
                    }
                    VStack(spacing:12) {
                        Button { previewOpen.toggle() } label: {
                            VStack(spacing: 0) {
                                IslandCap(sources: previewSources, phase: previewActive ? sample : nil,
                                          count: sample.active ? previewSources.count : 0,
                                          gap: 106, pinned: previewOpen)
                                    .frame(height: 34)
                                if previewOpen {
                                    VStack(spacing: 0) {
                                        ForEach(previewSources, id: \.self) { source in
                                            HStack(spacing: 10) {
                                                SessionIdentity(source: source, project: "WindowPeek")
                                                Spacer()
                                                Label(sample.rawValue, systemImage: sample.symbol).foregroundStyle(sample.tint)
                                            }
                                            .padding(.horizontal, 12).frame(height: 52)
                                        }
                                    }
                                    .background(Color.toolSurface, in: RoundedRectangle(cornerRadius: 15))
                                    .padding(.horizontal, 3).transition(.opacity)
                                }
                            }
                            .frame(width: previewOpen ? 322 : 190, height: previewOpen ? 38 + 52 * CGFloat(previewSources.count) : 34, alignment: .top)
                            .background(.black, in: RoundedRectangle(cornerRadius: previewOpen ? 22 : 17))
                            .clipShape(RoundedRectangle(cornerRadius: previewOpen ? 22 : 17))
                            .animation(reduceMotion ? nil : .smooth(duration: 0.28), value: previewOpen)
                        }.buttonStyle(.plain).accessibilityLabel(previewOpen ? "收起预览" : "展开预览")
                        SettingsSegments(label:"预览任务状态",items:[AgentSession.Phase.working,.waiting,.completed],
                                         selection:$sample,width:89,title:{ $0.rawValue })
                        Text(sample == .working ? "有任务时在顶部显示，点击可查看各项目。" :
                             (sample == .waiting ? "任务需要确认时，点击返回原会话。" : "短暂显示完成标记，随后自动收起。"))
                            .foregroundStyle(Color.settingsSecondary).font(.callout).multilineTextAlignment(.center)
                            .fixedSize(horizontal:false,vertical:true)
                    }.frame(maxWidth:.infinity)
                        .animation(reduceMotion ? nil : .easeOut(duration:0.16),value:sample)
                }.padding(16).frame(maxWidth:.infinity,alignment:.leading)
                    .fridayGroup()
            }
        }
    }
}
