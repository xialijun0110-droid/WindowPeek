import ServiceManagement
import SwiftUI

private enum FanMode: String, CaseIterable {
    case system = "系统自动", maximum = "最大", manual = "手动"
}

// 两个面板各自保留尚未提交的数值。状态和实时转速始终来自控制器。
private final class FanDraft: ObservableObject {
    @Published var mode: FanMode?
    @Published var targets = [Int: Int]()

    func reset() {
        mode = nil
        targets.removeAll()
    }
}

struct FanControls: View {
    @ObservedObject var controller: FanController
    let compact: Bool
    @StateObject private var draft = FanDraft()

    private var authorized: Bool { controller.availability == .enabled }
    private var pending: Bool { controller.availability == .requiresApproval }
    private var occupied: Bool { !controller.active && controller.samples.contains { $0.mode != 0 } }
    private var ready: Bool {
        controller.supported && !occupied && !controller.samples.isEmpty && controller.samples.allSatisfy {
            $0.minimum.isFinite && $0.maximum.isFinite && $0.current.isFinite && $0.target.isFinite &&
            $0.minimum > 0 && $0.minimum.rounded(.up) < $0.maximum.rounded(.down) &&
            $0.maximum < Double(Int.max)
        }
    }

    private var currentMode: FanMode {
        guard controller.active else { return .system }
        return ready && controller.samples.allSatisfy { $0.target >= $0.maximum.rounded(.down) } ? .maximum : .manual
    }

    private var mode: FanMode { draft.mode ?? currentMode }

    private func target(_ fan: FanSample) -> Int {
        let limit = fan.maximum.rounded(.down)
        if mode == .maximum { return Int(limit) }
        let initial = controller.active ? fan.target.rounded() : max(fan.current, fan.target).rounded(.up)
        let proposed = draft.targets[fan.index].map(Double.init) ?? initial
        return Int(min(limit, max(fan.minimum.rounded(.up), proposed)))
    }

    private var status: String {
        if occupied { return "其他应用正在调速" }
        if controller.active { return "已授权 · \(currentMode.rawValue)调速" }
        if authorized { return "已授权 · 系统自动" }
        if pending { return "等待系统批准" }
        if !controller.hasHelper { return "调速服务不可用" }
        return "未授权 · 系统自动"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("风扇调速", systemImage: "dial.medium").fontWeight(.medium)
                Spacer()
                if controller.busy { ProgressView().controlSize(.small) }
                Text(status).font(.callout).foregroundStyle(.secondary)
            }
            if occupied {
                hint("请先将其他调速工具切回系统自动，再使用林夕调速。")
            } else if !controller.supported {
                hint("当前设备或系统暂不支持手动调速。")
            } else if !ready {
                hint("暂时无法读取完整的风扇转速范围。")
            } else {
                Picker("调速模式", selection: Binding(get: { mode }, set: { draft.mode = $0 })) {
                    ForEach(FanMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: .infinity)
                if mode != .system {
                    ForEach(controller.samples, id: \.index) { fan in
                        speedRow(fan)
                    }
                    if authorized {
                        hint(controller.active ? "点「应用」后生效。温度过高时恢复系统自动调速。"
                             : "首次调速请勿低于当前转速，点「应用」后生效。")
                    }
                }
            }
            if !authorized && controller.supported && !occupied {
                if !controller.hasHelper {
                    hint("未找到调速服务，当前仅可预览。")
                } else if compact {
                    hint("当前仅预览。点下方齿轮，在设置中授权调速服务。")
                } else if pending {
                    Button("在系统设置中批准…") { controller.openApproval() }
                } else {
                    hint("当前仅预览。调速需要管理员批准，查看温度和转速无需授权。")
                }
            }
            if let message = controller.message, !message.isEmpty {
                Text(message).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            if controller.active || (ready && mode != .system) || (!compact && (authorized || pending || canRegister)) {
                HStack {
                    if controller.active {
                        Button("恢复系统自动") {
                            draft.reset()
                            controller.restore()
                        }
                    } else if !compact && canRegister {
                        Button("授权调速服务…") { controller.register() }
                    } else if !compact && (authorized || pending) {
                        Button("取消调速服务") { controller.unregister() }.disabled(occupied)
                    }
                    Spacer(minLength: 4)
                    if ready && mode != .system {
                        Button("应用") {
                            guard ready, authorized, !controller.busy, mode != .system else { return }
                            controller.apply(controller.samples.map(target))
                        }.buttonStyle(.borderedProminent).disabled(!authorized)
                    }
                }
            }
        }
        .disabled(controller.busy)
        .padding(12).background(SettingsGroup())
        .onChange(of: controller.active) { _, _ in draft.reset() }
        .onChange(of: controller.samples.map(\.target)) { _, _ in if controller.active { draft.reset() } }
        .onChange(of: authorized) { _, enabled in if !enabled { draft.reset() } }
        .onChange(of: occupied) { _, _ in draft.reset() }
        .onChange(of: controller.samples.map(\.index)) { _, _ in draft.reset() }
    }

    private var canRegister: Bool {
        controller.supported && !occupied && controller.hasHelper &&
            (controller.availability == .notRegistered || controller.availability == .notFound)
    }

    private func speedRow(_ fan: FanSample) -> some View {
        let title = fan.index == 0 ? "左风扇" : "右风扇"
        let rpm = target(fan)
        return VStack(spacing: 4) {
            HStack {
                Text(title).font(.callout)
                Spacer()
                Text("目标 \(String(rpm)) RPM").monospacedDigit().fontWeight(.medium)
            }
            if mode == .manual {
                // 原生分段滑块为每个 step 绘制刻度；在绑定里取整，避免数千条刻度叠成黑线。
                Slider(value: Binding(get: { Double(target(fan)) }, set: { draft.targets[fan.index] = Int($0.rounded()) }),
                       in: fan.minimum.rounded(.up)...fan.maximum.rounded(.down))
                    .accessibilityLabel("\(title)目标转速").accessibilityValue("\(String(rpm)) RPM")
            }
        }
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
