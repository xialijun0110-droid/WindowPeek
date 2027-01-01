import AppKit
import SwiftUI

struct RemovalView: View {
    @ObservedObject var model: RemovalModel
    @PanelState private var confirmation: RemovalModel.Action?
    @Environment(\.accessibilityReduceMotion) private var still
    @PanelState private var hovered: URL?
    @PanelState private var filter = "全部"
    private var matches: [RemovalApp] {
        let query = model.query.trimmingCharacters(in:.whitespacesAndNewlines)
        return model.apps.filter { app in
            (filter == "全部" || !app.protected) &&
            (query.isEmpty || [app.name,app.bundleID,app.version].contains { $0.localizedStandardContains(query) })
        }
    }
    private var chosen: [RemovalItem] { model.plan?.items.filter { model.selected.contains($0.url) } ?? [] }

    var body: some View {
        VStack(spacing:12) {
            if let app = model.target {
                if !model.moved.isEmpty { receipt(app) }
                else { details(app).transition(still ? .identity : .opacity.combined(with: .offset(x: 9))) }
            } else { catalog }
            if !model.notice.isEmpty {
                HStack {
                    Label(model.notice,systemImage:"info.circle").font(.callout).fixedSize(horizontal:false,vertical:true)
                    Spacer()
                    Button("知道了") { model.notice = "" }
                }
            }
        }
        .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.top)
        .animation(still ? nil : .easeOut(duration: 0.18), value: model.target?.id)
        .animation(still ? nil : .easeOut(duration: 0.14), value: model.loading)
        .animation(still ? nil : .easeOut(duration: 0.16), value: model.moved.isEmpty)
        .disabled(model.changing)
        .sheet(item: $confirmation) { action in
            RemovalReview(model: model, action: action) { confirmation = nil }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in
            model.recheckRunning()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in
            model.recheckRunning()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.recheckRunning()
        }
    }

    private var catalog: some View {
        VStack(spacing:12) {
            HStack(spacing:10) {
                ApplicationSearchField(query:$model.query).frame(minWidth:104)
                SettingsSegments(label:"应用筛选",items:["全部","可检查"],selection:$filter,width:61,title:{ $0 })
                FridayToolButton("arrow.clockwise", "刷新应用列表") { Task { await model.refresh() } }.disabled(model.loading)
            }
            HStack {
                Text(model.loading ? "正在读取应用…" : "\(matches.count) 个应用").font(.callout.weight(.medium))
                Spacer()
                Button("选择其他应用…",systemImage:"folder.badge.plus",action:model.choose).disabled(model.loading)
            }
            if model.loading { progress("正在读取应用…") }
            else if matches.isEmpty {
                ContentUnavailableView("没有匹配的应用",systemImage:"magnifyingglass",description:Text("尝试搜索名称、版本或应用标识。"))
            } else {
                List(matches) { app in
                    Button { model.inspect(app) } label: {
                        HStack(spacing:12) {
                            icon(app,34)
                            VStack(alignment:.leading,spacing:3) {
                                Text(app.name).font(.body.weight(.medium)).lineLimit(1)
                                Text(app.url.path).font(.callout).foregroundStyle(Color.settingsSecondary).lineLimit(1).truncationMode(.middle)
                            }
                            Spacer(minLength:4)
                            Text(app.version).lineLimit(1).foregroundStyle(Color.settingsSecondary).font(.callout.monospacedDigit())
                            Image(systemName:app.protected ? "lock" : "chevron.forward").frame(width:15).foregroundStyle(Color.settingsSecondary)
                        }.frame(minHeight:49).contentShape(Rectangle())
                            .background(hovered == app.url ? Color.toolSelection : .clear, in: RoundedRectangle(cornerRadius: 9))
                    }.buttonStyle(SettingsPressStyle()).disabled(app.protected)
                        .onHover { inside in
                            if inside && !app.protected { hovered = app.url }
                            else if hovered == app.url { hovered = nil }
                        }
                        .help(app.protected ? "受保护的应用" : "检查 \(app.url.path)")
                        .accessibilityHint(app.protected ? "受保护的应用" : "查看应用及关联文件")
                }.listStyle(.plain).scrollContentBackground(.hidden)
                    .fridayGroup().clipShape(RoundedRectangle(cornerRadius: 14))
            }
            Label("仅检查所选应用。默认保留缓存、配置和个人数据。",systemImage:"lock.shield")
                .font(.callout).foregroundStyle(Color.settingsSecondary).frame(maxWidth:.infinity,alignment:.leading)
        }
    }

    private func icon(_ app: RemovalApp,_ edge: CGFloat) -> some View {
        Image(nsImage:NSWorkspace.shared.icon(forFile:app.url.path)).resizable()
            .frame(width:edge,height:edge).accessibilityHidden(true)
    }

    private func progress(_ text: String) -> some View {
        ProgressView(text).controlSize(.small).frame(maxWidth:.infinity,maxHeight:.infinity)
    }

    private func details(_ app: RemovalApp) -> some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                FridayToolButton("chevron.backward", "返回应用列表", action: model.back)
                    .keyboardShortcut(.cancelAction)
                icon(app, 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text(app.name).font(.title3.weight(.semibold)).lineLimit(1)
                    Text(app.bundleID).font(.callout).foregroundStyle(Color.settingsSecondary)
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }
                Spacer(minLength: 4)
                Text(app.version + (app.build.isEmpty || app.build == app.version ? "" : " (\(app.build))"))
                    .font(.callout.monospacedDigit()).foregroundStyle(Color.settingsSecondary).lineLimit(1)
                FridayToolButton("arrow.clockwise", "重新扫描") { model.inspect(app) }.disabled(model.loading)
            }
            if model.loading {
                progress(model.stage)
            } else if let plan = model.plan {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        RemovalSummary(items: plan.items, selected: model.selected)
                        ForEach(RemovalGroup.allCases, id: \.self) { group in
                            let rows = plan.items.filter { $0.group == group }
                            if !rows.isEmpty {
                                VStack(spacing: 0) {
                                    ForEach(rows) { item in
                                        if item.id != rows.first?.id { Divider().padding(.leading, 42) }
                                        RemovalRow(item: item, locked: item.partial || (plan.shared && item.kind != .app),
                                                   selected: $model.selected)
                                    }
                                }.fridayGroup()
                            }
                        }
                        Label(plan.shared ? "检测到同标识的其他版本，共用文件已锁定。" : "只列出应用标识匹配的项目，默认保留配置与个人数据。",
                              systemImage: "lock.shield")
                            .font(.callout).foregroundStyle(Color.settingsSecondary)
                        if plan.skipped > 0 || plan.items.contains(where: \.partial) {
                            Text("无法完整读取的项目已跳过或锁定。").font(.callout).foregroundStyle(Color.settingsSecondary)
                        }
                    }.padding(.vertical, 2)
                }.scrollBounceBehavior(.basedOnSize)
                Divider()
                if model.running { RemovalRunningNote() }
                HStack {
                    if model.changing { ProgressView().controlSize(.small) }
                    Text("已选 \(chosen.count) 项").foregroundStyle(Color.settingsSecondary)
                    Text(removalSize(chosen)).fontWeight(.semibold).monospacedDigit()
                        .contentTransition(.numericText())
                        .animation(still ? nil : .easeOut(duration: 0.18), value: chosen.map(\.id))
                    Spacer()
                    Button("移入废纸篓…", systemImage: "trash", role: .destructive) {
                        model.recheckRunning()
                        if model.canTrash { confirmation = .trash }
                    }.controlSize(.large).foregroundStyle(Color.panel(0xB22323, 0xFF9E94)).disabled(!model.canTrash)
                }
            } else { Spacer() }
        }
    }

    private func receipt(_ app: RemovalApp) -> some View {
        let items = model.moved.map(\.original)
        return VStack(spacing: 14) {
            Image(systemName: "trash.circle.fill").font(.system(size: 42)).foregroundStyle(Color.toolStatus)
            Text("已移入废纸篓").font(.title2.weight(.semibold))
            Text("\(app.name)  ·  \(items.count) 项  ·  \(removalSize(items))")
                .font(.headline).lineLimit(1).truncationMode(.middle)
            RemovalManifest(items: items)
            Text("选择「完成」后，仍可在废纸篓手动恢复。彻底删除只处理本次移入的项目。")
                .foregroundStyle(Color.settingsSecondary).font(.callout).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("彻底删除…", role: .destructive) { confirmation = .erase }.foregroundStyle(.red)
                Spacer()
                if model.changing { ProgressView().controlSize(.small) }
                Button("恢复原位") { model.perform(nil) }
                Button("完成") { model.back(); Task { await model.refresh() } }.buttonStyle(.borderedProminent)
            }
        }.padding(.top, 10)
    }
}

private func removalSize(_ items: [RemovalItem]) -> String {
    let prefix = items.contains(where: \.partial) ? "≥ " : ""
    return prefix + ByteCountFormatter.string(fromByteCount: items.reduce(0) { $0 + $1.bytes }, countStyle: .file)
}

private struct RemovalRunningNote: View {
    var body: some View {
        Label("应用正在运行。退出后即可移入废纸篓。", systemImage: "exclamationmark.circle")
            .font(.callout.weight(.medium)).foregroundStyle(Color.panel(0x914A00, 0xFFBF64))
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct RemovalRow: View {
    let item: RemovalItem
    let locked: Bool
    @Binding var selected: Set<URL>
    @PanelState private var inside = false
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        HStack(spacing: 8) {
            Toggle(isOn: Binding(get: { selected.contains(item.id) }, set: { on in
                if on { selected.insert(item.id) } else { selected.remove(item.id) }
            })) {
                Text(item.kind.rawValue)
            }
            .toggleStyle(.checkbox).labelsHidden().disabled(locked)
            .accessibilityLabel(item.kind.rawValue + " " + item.displayPath + " " + item.size)
            Button {
                if selected.contains(item.id) { selected.remove(item.id) } else { selected.insert(item.id) }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: item.kind.symbol).frame(width: 22)
                        .foregroundStyle(item.kind.personal ? Color.panel(0x8042AB, 0xD8A4FF) : Color.toolLink)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(item.kind.rawValue).fontWeight(.medium)
                            if locked { Image(systemName: "lock").accessibilityLabel("已锁定") }
                            else if item.kind.personal {
                                Text("个人数据").foregroundStyle(Color.settingsSecondary).font(.caption)
                            }
                        }
                        Text(item.displayPath).font(.callout).foregroundStyle(Color.settingsSecondary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 2)
                    Text(item.size).monospacedDigit().fixedSize()
                }.frame(maxWidth: .infinity, minHeight: 55).contentShape(Rectangle())
            }
            .buttonStyle(SettingsPressStyle()).disabled(locked).accessibilityHidden(true)
            .help(item.url.path)
            FridayToolButton("magnifyingglass", "在访达中显示\(item.kind.rawValue)") {
                NSWorkspace.shared.activateFileViewerSelecting([item.url])
            }
        }
        .padding(.leading, 13).padding(.trailing, 8)
        .background(inside && !locked ? Color.toolSelection : .clear, in: RoundedRectangle(cornerRadius: 12))
        .onHover { inside = $0 }
        .animation(still ? nil : .easeOut(duration: 0.10), value: inside)
    }
}

private extension RemovalGroup {
    var tint: Color {
        switch self {
        case .application: Color.toolActive
        case .temporary: Color.toolStatus
        case .personal: Color.panel(0x8042AB, 0xD8A4FF)
        }
    }
}

private struct RemovalSummary: View {
    let items: [RemovalItem]
    let selected: Set<URL>
    @PanelState private var appeared = false
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        let groups = RemovalGroup.allCases.filter { group in items.contains { $0.group == group } }
        let total = max(1, items.reduce(Int64(0)) { $0 + $1.bytes })
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("扫描结果").font(.headline)
                Text("\(items.count) 项").foregroundStyle(Color.settingsSecondary).font(.callout)
                Spacer()
                Text("共 \(removalSize(items))").font(.headline.monospacedDigit())
            }
            GeometryReader { bounds in
                HStack(spacing: 0) {
                    ForEach(groups, id: \.self) { group in
                        let bytes = items.filter { $0.group == group && selected.contains($0.id) }.reduce(Int64(0)) { $0 + $1.bytes }
                        group.tint.frame(width: bounds.size.width * CGFloat(bytes) / CGFloat(total))
                    }
                }
                .frame(width: bounds.size.width, alignment: .leading)
                .background(Color.toolField).clipShape(Capsule())
                .scaleEffect(x: appeared || still ? 1 : 0, y: 1, anchor: .leading)
                .animation(still ? nil : .smooth(duration: 0.24), value: selected)
                .animation(still ? nil : .smooth(duration: 0.32), value: appeared)
            }.frame(height: 8).accessibilityHidden(true).onAppear { appeared = true }
            HStack(spacing: 3) {
                ForEach(groups, id: \.self) { group in
                    HStack(spacing: 5) {
                        Circle().fill(group.tint).frame(width: 7, height: 7)
                        Text(group == .application ? "应用" : group.rawValue).foregroundStyle(Color.settingsSecondary)
                        Text(removalSize(items.filter { $0.group == group })).monospacedDigit()
                    }.font(.callout).lineLimit(1).minimumScaleFactor(0.88)
                    if group != groups.last { Spacer(minLength: 0) }
                }
            }
        }.padding(14).fridayGroup()
    }
}

struct RemovalManifest: View {
    let items: [RemovalItem]
    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(items) { item in
                    if item.id != items.first?.id { Divider() }
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Label(item.kind.rawValue, systemImage: item.kind.symbol).fontWeight(.medium)
                            Spacer()
                            Text(item.size).monospacedDigit()
                        }
                        Text(item.displayPath).font(.callout).foregroundStyle(Color.settingsSecondary)
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }.padding(.vertical, 9)
                }
            }.padding(.horizontal, 14)
        }.scrollBounceBehavior(.basedOnSize).fridayGroup()
    }
}

struct RemovalReview: View {
    @ObservedObject var model: RemovalModel
    let action: RemovalModel.Action
    let dismiss: () -> Void
    var body: some View {
        let erase = action == .erase
        let items = erase ? model.moved.map(\.original) : model.plan?.items.filter { model.selected.contains($0.id) } ?? []
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: erase ? "exclamationmark.triangle.fill" : "trash")
                    .font(.title).foregroundStyle(erase ? Color.red : Color.toolLink)
                VStack(alignment: .leading, spacing: 4) {
                    Text(erase ? "彻底删除这 \(items.count) 项？" : "将这 \(items.count) 项移入废纸篓？").font(.title3.bold())
                    Text((model.target?.name ?? "") + "  ·  " + removalSize(items))
                        .font(.callout).foregroundStyle(Color.settingsSecondary).lineLimit(1).truncationMode(.middle)
                }
            }
            RemovalManifest(items: items).frame(height: min(206, CGFloat(items.count) * 61 + 12))
            if !erase && model.running { RemovalRunningNote() }
            if items.contains(where: { $0.kind.personal }) {
                Label("包含配置或个人数据，请确认所选目录。", systemImage: "exclamationmark.circle")
                    .font(.callout.weight(.medium)).foregroundStyle(Color.panel(0x914A00, 0xFFBF64))
            }
            Text(erase ? "删除后无法恢复。废纸篓中的其他项目不受影响。" : "可以在结果页恢复原位，或稍后在废纸篓中找回。")
                .font(.callout).foregroundStyle(Color.settingsSecondary)
            HStack {
                Spacer()
                Button("取消", action: dismiss).keyboardShortcut(.cancelAction)
                Button(role: .destructive) {
                    dismiss()
                    model.perform(action)
                } label: {
                    Text(action.rawValue).font(.body.weight(.medium))
                        .foregroundStyle(.white).padding(.horizontal, 13).frame(height: 27)
                        .background(Color.panel(0xBC3030, 0xB63131), in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(SettingsPressStyle())
                .disabled(erase ? items.isEmpty || model.changing : !model.canTrash)
            }
        }
        .padding(20).frame(width: 432)
    }
}
