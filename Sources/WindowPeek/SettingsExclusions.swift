import AppKit
import SwiftUI

struct SettingsExclusions: View {
    @ObservedObject var preferences: Preferences
    let onAdd: () -> Void
    @StateObject private var catalog = ExclusionCatalog()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("开启后，窗口总览会隐藏该应用。手动截图仍会包含其可见内容。")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                ApplicationSearchField(query: $catalog.query)
                Button("添加应用…", action: onAdd)
            }
            if let matches = catalog.matches {
                if matches.isEmpty {
                    Text(catalog.apps?.isEmpty == true ? "暂无可选应用，请点按「添加应用…」。" : "没有匹配的应用")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity).padding(.vertical, 24)
                } else {
                    VStack(spacing: 0) {
                        ForEach(matches) { app in
                            if app.id != matches.first?.id { Divider().padding(.leading, 36) }
                            row(app)
                        }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 2)
                    .background(SettingsGroup())
                }
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(.vertical, 24)
            }
        }
        .task(id: preferences.excluded) { await catalog.load(preferences.excluded) }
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
            .frame(width: 26, height: 26).accessibilityHidden(true)
            Text(app.name).lineLimit(1).truncationMode(.middle).help(app.id)
            Spacer(minLength: 4)
            if excluded.wrappedValue {
                Text("已排除").font(.caption).foregroundStyle(.secondary).fixedSize()
            }
            Toggle("排除 \(app.name)", isOn: excluded).labelsHidden().toggleStyle(.switch)
        }
        .frame(minHeight: 42)
    }
}

@MainActor
private final class ExclusionCatalog: ObservableObject {
    struct App: Identifiable {
        let id: String
        let name: String
        let icon: NSImage?
    }

    @Published var query = ""
    @Published private(set) var apps: [App]?

    var matches: [App]? {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return apps }
        return apps?.filter { $0.name.localizedStandardContains(text) || $0.id.localizedStandardContains(text) }
    }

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

    func makeCoordinator() -> Coordinator { Coordinator($query) }

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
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
