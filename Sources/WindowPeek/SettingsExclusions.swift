import AppKit
import SwiftUI

struct SettingsExclusions: View {
    @ObservedObject var preferences: Preferences
    @Environment(\.colorScheme) private var scheme
    @StateObject private var catalog = ExclusionCatalog()

    var body: some View {
        let excluded = Set(preferences.excluded)
        VStack(alignment: .leading, spacing: 10) {
            summary(excluded)
            HStack(spacing: 12) {
                ApplicationSearchField(query: $catalog.query)
                SettingsSegments(label: "显示应用", items: [false, true],
                                 selection: $catalog.excludedOnly, width: 88) { only in
                    only ? "已排除 (\(excluded.count))" : (catalog.apps.map { "全部 (\($0.count))" } ?? "全部")
                }
            }
            .frame(minHeight: 28)
            if let apps = catalog.apps {
                // 两个筛选结果各自保留列表和滚动位置，直接切换可见层，避免两组文字重叠。
                ZStack {
                    results(apps, excludedOnly: false)
                    results(apps, excludedOnly: true)
                }
                // 搜索框已在表单边距内，列表的滚动区域延伸到两侧，与其他页面共用边距。
                .padding(.horizontal, -SettingsLayout.sideInset)
                .overlay(alignment: .top) { if scheme == .dark { Divider() } }
                .overlay(alignment: .bottom) { if scheme == .dark { Divider() } }
            } else {
                ProgressView("正在读取应用…").controlSize(.small)
                    .frame(maxWidth: .infinity).padding(.vertical, 24)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: preferences.excluded) { await catalog.load(preferences.excluded) }
    }

    private func results(_ apps: [ExclusionCatalog.App], excludedOnly: Bool) -> some View {
        let active = catalog.excludedOnly == excludedOnly
        return ExclusionList(preferences: preferences, apps: apps, query: catalog.query, excludedOnly: excludedOnly)
            .opacity(active ? 1 : 0)
            .allowsHitTesting(active)
            .accessibilityHidden(!active)
    }

    private func summary(_ excluded: Set<String>) -> some View {
        let dark = scheme == .dark
        let icons = Array((catalog.apps ?? []).lazy.filter { excluded.contains($0.id) }.compactMap(\.icon).prefix(2))
        return HStack(spacing: 10) {
            HStack(spacing: -8) {
                if icons.isEmpty {
                    Image(systemName: "eye.slash").font(.system(size: 18, weight: .medium)).foregroundStyle(.orange)
                } else {
                    ForEach(icons.indices, id: \.self) { index in
                        Image(nsImage: icons[index]).resizable().frame(width: 24, height: 24)
                    }
                }
            }
            .frame(width: 40).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(excluded.isEmpty ? "尚未排除应用" : "已排除 \(excluded.count) 个应用")
                    .font(.body.weight(.semibold))
                Text("只影响窗口总览，手动截图仍会包含可见内容。")
                    .font(.callout).foregroundStyle(Color.settingsSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        .background {
            if dark {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(LinearGradient(colors: [Color(settingsRGB: 0x25342F), Color(settingsRGB: 0x233935)],
                                         startPoint: .leading, endPoint: .trailing))
            } else {
                SettingsCardBackground()
            }
        }
        .help("开启后，窗口总览会隐藏该应用。手动截图仍会包含其可见内容，剪贴板记录规则不变。")
    }
}

// 列表只依赖搜索结果和排除设置，切换筛选时不重新构造行。
private struct ExclusionList: View {
    @ObservedObject var preferences: Preferences
    let apps: [ExclusionCatalog.App]
    let query: String
    let excludedOnly: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let matches = matchingApps
        SettingsScrollView {
            if matches.isEmpty {
                emptyState
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(matches) { app in
                        row(app).overlay(alignment: .top) {
                            if app.id != matches.first?.id { Divider().padding(.leading, 42) }
                        }
                    }
                }
                .padding(.horizontal, scheme == .dark ? 4 : 14)
                .padding(.vertical, scheme == .dark ? 0 : 4)
                .background {
                    if scheme == .light { SettingsCardBackground() }
                }
            }
        }
    }

    private var matchingApps: [ExclusionCatalog.App] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !excludedOnly && text.isEmpty { return apps }
        let ids = excludedOnly ? Set(preferences.excluded) : nil
        return apps.filter { app in
            if let ids, !ids.contains(app.id) { return false }
            return text.isEmpty || app.name.localizedStandardContains(text) || app.id.localizedStandardContains(text)
        }
    }

    private var emptyState: some View {
        let noneSelected = excludedOnly && preferences.excluded.isEmpty
        return VStack(spacing: 6) {
            Text(noneSelected ? "尚未排除应用" : (apps.isEmpty ? "暂无可选应用" : "没有匹配的应用"))
                .fontWeight(.medium)
            Group {
                if noneSelected {
                    Text("在「全部」中打开应用旁的开关，或点按「添加应用…」。")
                } else if excludedOnly {
                    Text("请尝试其他名称，或切换到「全部」查找应用。")
                } else {
                    Text("列表包含已运行和已排除的应用。其他应用可通过「添加应用…」选择。")
                }
            }.font(.callout).foregroundStyle(Color.settingsSecondary)
        }
        .multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.vertical, 32)
    }

    private func row(_ app: ExclusionCatalog.App) -> some View {
        let excluded = Binding(
            get: { preferences.excluded.contains(app.id) },
            set: { enabled in
                if enabled {
                    if !preferences.excluded.contains(app.id) { preferences.excluded.append(app.id) }
                } else {
                    preferences.excluded.removeAll { $0 == app.id }
                }
            }
        )
        return HStack(spacing: 10) {
            Group {
                if let icon = app.icon {
                    Image(nsImage: icon).resizable()
                } else {
                    Image(systemName: "app.dashed").font(.title2).foregroundStyle(.secondary)
                }
            }
            .frame(width: 32, height: 32).accessibilityHidden(true)
            Text(app.name).lineLimit(1).truncationMode(.middle).help(app.id)
            Spacer(minLength: 4)
            Text("已排除").font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Color(settingsRGB: scheme == .dark ? 0x6FE4D2 : 0xB94D00))
                .opacity(excluded.wrappedValue ? 1 : 0)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: excluded.wrappedValue)
                .accessibilityHidden(!excluded.wrappedValue)
            Toggle("排除 \(app.name)", isOn: excluded).settingsSwitch()
        }
        .frame(minHeight: 46)
    }
}

@MainActor
private final class ExclusionCatalog: ObservableObject {
    struct App: Identifiable {
        let id: String
        let name: String
        let icon: NSImage?
    }

    @Published var excludedOnly = false
    @Published var query = ""
    @Published private(set) var apps: [App]?

    func load(_ excluded: [String]) async {
        // 只取一次运行列表，之后仅补充文件选择器新增的应用。切换时保留原位，方便撤回。
        let known = apps ?? []
        let missing = Set(excluded).subtracting(known.map(\.id))
        guard apps == nil || !missing.isEmpty else { return }
        let additions = await Self.resolve(missing, includeRunning: apps == nil)
        guard !Task.isCancelled else { return }
        apps = (known + additions).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    // 仅按已保存的标识查找未运行的应用，路径与图标查询离开主线程执行。
    nonisolated private static func resolve(_ ids: Set<String>, includeRunning: Bool) async -> [App] {
        let workspace = NSWorkspace.shared
        let own = Bundle.main.bundleIdentifier
        var entries: [String: App] = [:]
        if includeRunning {
            for app in workspace.runningApplications {
                if Task.isCancelled { return [] }
                guard app.activationPolicy == .regular, !app.isTerminated,
                      app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
                      let id = app.bundleIdentifier, !id.isEmpty, id != own, entries[id] == nil else { continue }
                entries[id] = App(id: id, name: app.localizedName ?? id, icon: app.icon)
            }
        }
        for id in ids where !id.isEmpty && id != own && entries[id] == nil {
            if Task.isCancelled { return [] }
            let url = workspace.urlForApplication(withBundleIdentifier: id)
            entries[id] = App(id: id, name: url?.deletingPathExtension().lastPathComponent ?? id,
                              icon: url.map { workspace.icon(forFile: $0.path) })
        }
        return Array(entries.values)
    }
}

private struct ApplicationSearchField: NSViewRepresentable {
    @Binding var query: String

    // 保留原生搜索框与输入法，只在控件边界内画一条细焦点线。
    private final class SearchField: NSSearchField {
        override func draw(_ dirtyRect: NSRect) {
            super.draw(dirtyRect)
            guard currentEditor() != nil, window?.isKeyWindow == true else { return }
            let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
            let path = NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2)
            path.lineWidth = 1
            NSColor.controlAccentColor.withAlphaComponent(0.75).setStroke()
            path.stroke()
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator($query) }

    func makeNSView(context: Context) -> NSSearchField {
        let field = SearchField()
        field.focusRingType = .none
        field.cell?.focusRingType = .none
        field.placeholderString = "搜索应用"
        field.setAccessibilityLabel("搜索应用")
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        // 刷新列表时不替换正在输入的中文候选文本和光标。
        if field.currentEditor() == nil && field.stringValue != query { field.stringValue = query }
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        private let query: Binding<String>
        init(_ query: Binding<String>) { self.query = query }

        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSSearchField { query.wrappedValue = field.stringValue }
        }
    }
}
