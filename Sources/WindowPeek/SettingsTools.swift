import SwiftUI

private struct ToolGroup<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content()
        }.frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 13).padding(.vertical, 4)
            .background(SettingsGroup())
    }
}

private struct ToolTitle: View {
    let symbol: String
    let tint: Color
    let title: String
    let detail: String
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 14, weight: .medium))
                .frame(width: 28, height: 28).foregroundStyle(.white)
                .background(tint, in: RoundedRectangle(cornerRadius: 7)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).fontWeight(.medium)
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }.padding(.vertical, 9)
    }
}

struct ClipboardSettings<ShortcutView: View>: View {
    @ObservedObject var history: ClipHistory
    let show: () -> Void
    let add: () -> Void
    @ViewBuilder let shortcut: () -> ShortcutView
    private final class Confirmation: ObservableObject {
        @Published var clearing = false
    }
    @StateObject private var confirmation = Confirmation()

    var body: some View {
        ToolGroup {
            HStack {
                ToolTitle(symbol: "doc.on.clipboard", tint: .purple, title: "剪贴板历史",
                          detail: "开启后记录新复制的文本、图片和文件引用")
                Spacer()
                Toggle("剪贴板历史", isOn: Binding(get: { history.enabled }, set: history.setEnabled))
                    .labelsHidden().toggleStyle(.switch)
            }
            Divider()
            shortcut()
            if history.enabled {
                Divider()
                HStack {
                    Button("查看历史", action: show)
                    Text("\(history.entries.count) 条").foregroundStyle(.secondary)
                    Spacer()
                    Button(history.paused ? "继续记录" : "暂停记录") { history.setPaused(!history.paused) }
                        .disabled(!history.loaded)
                }.frame(minHeight: 42)
            }
        }
        if let error = history.error ?? history.accessWarning {
            HStack {
                Label(error, systemImage: "exclamationmark.triangle").fixedSize(horizontal: false, vertical: true)
                Spacer()
                if history.error != nil { Button("重试") { history.retry() } }
            }.font(.callout)
        }
        Label("仅在本机加密保存。暂停后仍可查看历史。关闭会停用快捷键，保留已存记录。", systemImage: "lock.shield")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        ToolGroup {
            HStack {
                Text("普通记录保留时间")
                Spacer()
                Picker("普通记录保留时间", selection: $history.days) {
                    ForEach(ClipPolicy.days, id: \.self) { days in Text("\(days) 天").tag(days) }
                }.labelsHidden().fixedSize()
            }.frame(minHeight: 40)
            Divider()
            HStack {
                Text("最多 200 条或 48 MB，收藏不自动清除")
                    .foregroundStyle(.secondary).font(.callout)
                Spacer()
                Button("清空历史…", role: .destructive) { confirmation.clearing = true }
                    .disabled(history.entries.isEmpty)
            }.frame(minHeight: 40)
        }
        .alert("清空所有剪贴板历史？", isPresented: $confirmation.clearing) {
            Button("取消", role: .cancel) {}
            Button("全部清空", role: .destructive) { history.clear() }
        } message: { Text("将移除林夕保存的记录和收藏，系统剪贴板和原文件会保留。") }
        ToolGroup {
            HStack {
                Text("不记录这些应用").fontWeight(.medium)
                Spacer()
                Button("添加应用…", action: add)
            }.frame(minHeight: 40)
            ForEach(history.excluded, id: \.self) { id in
                Divider()
                HStack {
                    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 23, height: 23)
                        Text(url.deletingPathExtension().lastPathComponent).lineLimit(1).help(id)
                    } else { Text(id).lineLimit(1) }
                    Spacer()
                    Button { history.excluded.removeAll { $0 == id } } label: {
                        Image(systemName: "minus.circle").frame(width: 24, height: 24)
                    }.buttonStyle(.plain).accessibilityLabel("移除 \(id)")
                }.frame(minHeight: 36)
            }
        }
        Text("按复制时的前台应用判断来源。会跳过带保密标记的内容和常见密码管理器。复制敏感信息前建议暂停记录。")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

struct ThermalSettings: View {
    @ObservedObject var monitor: ThermalMonitor
    var body: some View {
        ToolGroup {
            HStack {
                ToolTitle(symbol: "fanblades.fill", tint: .cyan, title: "菜单栏显示风扇与温度",
                          detail: "每 3 秒刷新转速和 CPU 平均温度，关闭后停止采样")
                Spacer()
                Toggle("菜单栏显示风扇与温度", isOn: Binding(get: { monitor.enabled }, set: monitor.setEnabled))
                    .labelsHidden().toggleStyle(.switch)
            }
        }
        if monitor.enabled {
            FanControls(controller: monitor.control, compact: false)
            ThermalDetails(reading: monitor.reading)
            Label("CPU 温区与物理核心并非一一对应。", systemImage: "info.circle")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}
