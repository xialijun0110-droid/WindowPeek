import SwiftUI

struct MemoryQuitPrompt {
    let groups: [MemoryGroup]
    let force: Bool
    var title: String {
        let verb = force ? "强制退出" : "退出"
        if groups.count == 1, let app = groups.first { return "\(verb)“\(app.name)”？" }
        return "退出这 \(groups.count) 个应用？"
    }
}

struct MemoryQuitStatus: Equatable {
    var pending = Set<String>()
    var result: MemoryQuitResult?
    var decrease: UInt64?

    var isBusy: Bool { !pending.isEmpty }
    var exited: Set<String> { result?.exitedIDs ?? [] }
    var message: String? {
        guard let result else { return nil }
        guard let decrease else { return result.message }
        return "\(result.message) · 系统已用内存减少 \(MemoryFormat.bytes(decrease))"
    }
}

/// 退出确认与列表在同一个窗口中。操作按钮没有默认回车快捷键，避免连续按键误退应用。
struct MemoryQuitDialog: View {
    let prompt: MemoryQuitPrompt
    let answer: (Bool) -> Void
    @FocusState private var cancelFocused: Bool

    var body: some View {
        ZStack {
            Color.black.opacity(0.25).contentShape(Rectangle()).onTapGesture { answer(false) }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: prompt.force ? "exclamationmark.triangle.fill" : "rectangle.portrait.and.arrow.right")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(prompt.force ? Color.red : Color.blue)
                        .frame(width: 34, height: 34)
                        .background((prompt.force ? Color.red : Color.blue).opacity(0.10), in: Circle())
                        .accessibilityHidden(true)
                    Text(prompt.title).font(.headline).lineLimit(3).truncationMode(.middle)
                        .accessibilityAddTraits(.isHeader)
                }
                Text(prompt.force ? "未保存的更改将丢失，正在进行的任务会中断。"
                                  : "请确认工作已保存。应用可能会询问是否保存更改。")
                    .foregroundStyle(Color.memoryInk).fixedSize(horizontal: false, vertical: true)
                if prompt.groups.count == 1, let app = prompt.groups.first {
                    HStack {
                        Text("PID \(String(app.root.pid))")
                        Spacer()
                        Text(MemoryFormat.bytes(app.bytes))
                    }.font(.callout).monospacedDigit().foregroundStyle(Color.memoryInk)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(prompt.groups) { app in
                                HStack {
                                    Text(app.name).lineLimit(1).truncationMode(.middle).help(app.name)
                                    Spacer()
                                    Text("PID \(String(app.root.pid))").font(.caption.monospacedDigit())
                                        .foregroundStyle(Color.memoryInk)
                                }.frame(height: 28)
                            }
                        }.padding(.horizontal, 9)
                    }.frame(height: min(140, CGFloat(prompt.groups.count) * 28))
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                }
                Divider()
                HStack {
                    Spacer()
                    Button("取消") { answer(false) }
                        .keyboardShortcut(.cancelAction).focused($cancelFocused)
                    Button(prompt.force ? "强制退出" : "退出应用", role: prompt.force ? .destructive : nil) {
                        answer(true)
                    }.buttonStyle(.borderedProminent).tint(prompt.force ? .red : .accentColor)
                }.controlSize(.large)
            }.padding(18).frame(maxWidth: 340)
                .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 18))
                .shadow(color: .black.opacity(0.18), radius: 18, y: 5)
                .padding(14)
                .accessibilityElement(children: .contain)
        }
        .onAppear { cancelFocused = true }
    }
}

struct MemoryQuitFeedback: View {
    let status: MemoryQuitStatus
    let dismiss: () -> Void

    var body: some View {
        if let message = status.message {
            let ok = !status.exited.isEmpty && status.result?.issues.isEmpty == true
            HStack(spacing: 8) {
                Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(ok ? Color.green : Color.orange).accessibilityHidden(true)
                Text(message).font(.callout).lineLimit(2).truncationMode(.middle).help(message)
                Spacer(minLength: 0)
                Button(action: dismiss) {
                    Image(systemName: "xmark").frame(width: 24, height: 24)
                }.buttonStyle(.borderless).accessibilityLabel("关闭退出结果")
            }.padding(.horizontal, 12).padding(.vertical, 4)
                .background((ok ? Color.green : Color.orange).opacity(0.09))
        }
    }
}

struct MemoryRowHighlight: ViewModifier {
    let selected: Bool
    @PanelState private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var still

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, minHeight: 47)
            .background {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.accentColor.opacity(selected ? (hovering ? 0.20 : 0.13) : (hovering ? 0.075 : 0)))
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .animation(still ? nil : .easeOut(duration: 0.09), value: hovering)
            }
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .onDisappear { hovering = false }
    }
}
