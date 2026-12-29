import ServiceManagement
import SwiftUI

private enum FanMode: String, CaseIterable {
    case system = "系统自动", maximum = "最大", manual = "手动"
}

// 两个面板各自保留尚未提交的数值。状态和实时转速始终来自控制器。
private final class FanDraft: ObservableObject {
    @Published var mode: FanMode?
    @Published var targets = [Int: Int]()
    @Published var recoveryMask: Int32?
    @Published var confirmingRefresh = false

    func reset() {
        if mode != nil { mode = nil }
        if !targets.isEmpty { targets.removeAll() }
    }
}

struct FanControls: View {
    @ObservedObject var controller: FanController
    let compact: Bool
    var inactive = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @StateObject private var draft = FanDraft()

    private var authorized: Bool { controller.availability == .enabled }
    private var pending: Bool { controller.availability == .requiresApproval }
    private var manualMask: Int32 { FanControlCore.manualMask(controller.samples) ?? 0 }
    private var occupied: Bool { !controller.active && manualMask != 0 }
    private var canRecover: Bool {
        !inactive && occupied && controller.supported && authorized && !controller.legacyHelper && !controller.busy
    }

    private func fanName(_ mask: Int32) -> String {
        switch mask {
        case 1: return "左风扇"
        case 2: return "右风扇"
        default: return "双风扇"
        }
    }

    private var ready: Bool {
        !inactive && controller.supported && !controller.samples.isEmpty && controller.samples.allSatisfy {
            $0.minimum.isFinite && $0.maximum.isFinite && $0.current.isFinite && $0.target.isFinite &&
            $0.minimum > 0 && $0.minimum.rounded(.up) < $0.maximum.rounded(.down) &&
            $0.maximum < Double(Int.max)
        }
    }

    private var currentMode: FanMode {
        guard controller.active else { return .system }
        return ready && controller.samples.allSatisfy { $0.target >= $0.maximum.rounded(.down) } ? .maximum : .manual
    }

    private var mode: FanMode { inactive ? .system : draft.mode ?? currentMode }

    private func selectMode(_ selection: FanMode) {
        guard !inactive, !controller.busy else { return }
        guard selection != mode else { return }
        // 仅用户切换模式时给布局加过渡，传感器刷新、拖动和调速请求不参与动画。
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.19)) {
            if selection == .system { draft.reset() }
            else { draft.mode = selection }
        }
        if selection == .system {
            if controller.active { controller.restore() }
            else if canRecover { draft.recoveryMask = manualMask }
        }
    }

    private func target(_ fan: FanSample) -> Int {
        let limit = fan.maximum.rounded(.down)
        if mode == .maximum { return Int(limit) }
        let initial = controller.active ? fan.target.rounded() : max(fan.current, fan.target).rounded(.up)
        let proposed = draft.targets[fan.index].map(Double.init) ?? initial
        return Int(min(limit, max(fan.minimum.rounded(.up), proposed)))
    }

    private var status: String {
        if occupied { return "\(fanName(manualMask))手动 · 来源未确认" }
        if controller.active { return "已授权 · \(currentMode.rawValue)调速" }
        if controller.probeFailed { return "调速服务未响应" }
        if controller.legacyHelper { return "调速服务待更新" }
        if authorized { return "已授权 · 系统自动" }
        if pending { return "等待系统批准" }
        if !controller.hasHelper { return "调速服务不可用" }
        return "未授权 · 系统自动"
    }

    // 选中模式和滑块是待提交的目标，当前模式始终以控制器和风扇读数为准。
    private var previewing: Bool {
        ready && mode != .system && (!controller.active || mode != currentMode ||
            controller.samples.contains { Double(target($0)) != $0.target.rounded() })
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            if compact {
                HStack {
                    Label("风扇调速", systemImage: "dial.medium").fontWeight(.medium)
                    Spacer()
                    if controller.busy { ProgressView().controlSize(.small) }
                    Text(status).font(.callout).foregroundStyle(.secondary)
                }
            }
            if controller.legacyHelper {
                if compact { hint("请点下方齿轮，在设置中更新调速服务。") }
            } else if occupied {
                hint("可以先预览「最大」或调整「手动」转速。请退出其他调速工具，恢复系统自动后再应用。")
            }
            if !inactive && !controller.supported {
                hint(compact ? "当前设备或系统暂不支持手动调速。" : "手动调速暂不可用，仍可查看设备提供的读数。")
            } else if !inactive && !ready {
                hint("暂时无法读取完整的风扇转速范围。")
            } else {
                // 让裁剪区域跟随展开高度，收起时避免即将移除的文字与下方按钮相叠。
                VStack(spacing: 10) {
                    let selection = Binding(get: { mode }, set: selectMode)
                    if compact {
                        SettingsSegments(label: "调速模式", items: FanMode.allCases,
                                         selection: selection, width: 76, height: 26) { $0.rawValue }
                            .frame(maxWidth: .infinity)
                    } else {
                        HStack(spacing: 12) {
                            SettingsIcon("dial.medium", .indigo)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(occupied ? status : "当前模式")
                                    .fixedSize(horizontal: false, vertical: true)
                                if !occupied && previewing {
                                    Text(currentMode.rawValue).font(.callout).foregroundStyle(Color.settingsSecondary)
                                }
                            }
                            Spacer(minLength: 0)
                            SettingsSegments(label: "调速模式", items: FanMode.allCases,
                                             selection: selection, width: 74, showsSelection: !inactive) { $0.rawValue }
                        }.frame(minHeight: 28)
                    }
                    if mode != .system {
                        VStack(spacing: 10) {
                            if !compact && previewing {
                                Text("以下转速尚未应用").font(.callout.weight(.medium))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            ForEach(controller.samples, id: \.index) { fan in
                                speedRow(fan)
                            }
                            if authorized && !occupied && !controller.legacyHelper {
                                hint(controller.active ? "点「应用」后生效。温度过高时恢复系统自动调速。"
                                     : "首次调速请勿低于当前转速，点「应用」后生效。")
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }.transition(.opacity)
                    }
                }.clipped()
            }
            if compact && !authorized && controller.supported && !controller.legacyHelper {
                if !controller.hasHelper {
                    hint("未找到调速服务，当前仅可预览。")
                } else {
                    hint("当前仅预览。点下方齿轮，在设置中授权调速服务。")
                }
            }
            if let message = controller.message, !message.isEmpty {
                Text(message).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            if controller.active || occupied || (ready && mode != .system) {
                HStack {
                    if controller.active {
                        Button("恢复系统自动") { selectMode(.system) }
                    }
                    Spacer(minLength: 4)
                    if occupied {
                        Button("恢复系统自动…") {
                            guard canRecover else { return }
                            // 只允许恢复用户看到并确认的风扇，避免弹窗期间采样变化扩大范围。
                            draft.recoveryMask = manualMask
                        }.disabled(!canRecover)
                    }
                    if ready && mode != .system {
                        Button("应用") {
                            guard ready, !occupied, authorized, !controller.busy, !controller.legacyHelper, mode != .system else { return }
                            controller.apply(controller.samples.map(target))
                        }.buttonStyle(.borderedProminent).disabled(!authorized || occupied || controller.legacyHelper)
                            .transition(.opacity)
                    }
                }
            }
        }
    }

    private var serviceStatus: String {
        if inactive { return "—" }
        if controller.probeFailed { return "未响应" }
        if controller.legacyHelper { return "待更新" }
        if authorized { return "已授权" }
        if pending { return "等待系统批准" }
        return controller.hasHelper ? "未授权，仍可查看温度和转速" : "不可用"
    }

    @ViewBuilder private var service: some View {
        HStack(spacing: 12) {
            SettingsIcon("lock.shield", .green)
            VStack(alignment: .leading, spacing: 3) {
                Text("调速服务").fontWeight(.medium)
                Text(serviceStatus).font(.callout).foregroundStyle(Color.settingsSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            if controller.busy {
                ProgressView().controlSize(.small)
            } else if authorized && !controller.active {
                Button("检查调速服务", systemImage: "arrow.clockwise") {
                    controller.checkHelper()
                }.labelStyle(.iconOnly).buttonStyle(.borderless).help("检查调速服务")
            }
            if !controller.active && (inactive ? !authorized && !pending : canRegister) {
                Button("授权调速服务…") { controller.register() }
                    .help("应用调速设置需要管理员批准。")
            } else if !controller.active && !occupied && !controller.legacyHelper && (authorized || pending) {
                Button("取消调速服务") {
                    guard !occupied, !controller.active else { return }
                    controller.unregister()
                }
            }
        }.frame(minHeight: scheme == .dark ? 55 : 50)
        if !inactive && !authorized && controller.supported && !controller.legacyHelper {
            if !controller.hasHelper {
                hint("未找到调速服务，当前仅可预览。").padding(.bottom, 7)
            } else if pending {
                Button("在系统设置中批准…") { controller.openApproval() }.padding(.bottom, 7)
            }
        }
        if controller.canRefreshHelper {
            Divider()
            HStack {
                if controller.legacyHelper { hint("当前调速服务版本过旧，请先更新。") }
                Spacer(minLength: 4)
                if controller.probeFailed {
                    Button("打开登录项…") { controller.openApproval() }
                }
                Button("更新调速服务…") { draft.confirmingRefresh = true }
                    .disabled(controller.active)
            }.frame(minHeight: 40)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 16 : 11) {
            if compact {
                controls.padding(12).background(SettingsGroup()).clipped()
            } else {
                SettingsSection("风扇调速") {
                    controls.frame(maxWidth: .infinity, minHeight: scheme == .dark ? 35 : 30, alignment: .leading)
                        .padding(.vertical, 6)
                    if inactive || controller.supported || authorized || pending || controller.canRefreshHelper {
                        Divider().padding(.leading, 34)
                        service
                    }
                }
            }
        }
        .disabled(inactive || controller.busy)
        .alert("恢复系统自动调速？", isPresented: Binding(
            get: { draft.recoveryMask != nil },
            set: { if !$0 { draft.recoveryMask = nil } }
        ), presenting: draft.recoveryMask) { mask in
            Button("取消", role: .cancel) {}
            Button("恢复系统自动") {
                guard canRecover, manualMask == mask else { return }
                controller.recover(mask: mask)
            }
        } message: { mask in
            Text("检测到\(fanName(mask))处于手动模式，来源未确认。请先退出其他调速工具。确认后，仅将\(fanName(mask))交还给 macOS 自动调速。")
        }
        .alert("更新调速服务？", isPresented: $draft.confirmingRefresh) {
            Button("取消", role: .cancel) {}
            Button("更新调速服务") {
                guard !inactive, !compact, controller.canRefreshHelper, !controller.busy, !controller.active else { return }
                controller.refreshHelper()
            }
        } message: {
            Text("请先退出其他调速工具。「\(AppBrand.name)」将重新注册调速服务，可能需要你在系统设置中重新批准。")
        }
        .onChange(of: inactive) { _, inactive in
            guard inactive else { return }
            draft.reset()
            if draft.recoveryMask != nil { draft.recoveryMask = nil }
            if draft.confirmingRefresh { draft.confirmingRefresh = false }
        }
        .onChange(of: controller.active) { _, _ in draft.reset() }
        .onChange(of: controller.samples.map(\.target)) { _, _ in if controller.active { draft.reset() } }
        .onChange(of: authorized) { _, enabled in if !enabled { draft.reset() } }
        .onChange(of: occupied) { _, occupied in if occupied { draft.reset() } }
        .onChange(of: controller.samples.map(\.index)) { _, _ in draft.reset() }
    }

    private var canRegister: Bool {
        controller.supported && (controller.availability == .notRegistered || controller.availability == .notFound)
            && controller.hasHelper
    }

    private func speedRow(_ fan: FanSample) -> some View {
        let title = fan.index == 0 ? "左风扇" : "右风扇"
        let rpm = target(fan)
        return VStack(spacing: 4) {
            HStack {
                Text(title).font(.callout)
                Spacer()
                Text("目标 \(String(rpm)) RPM").monospacedDigit().fontWeight(.medium)
                    .contentTransition(.identity)
            }
            if mode == .manual {
                // 原生分段滑块为每个 step 绘制刻度；在绑定里取整，避免数千条刻度叠成黑线。
                Slider(value: Binding(get: { Double(target(fan)) }, set: { draft.targets[fan.index] = Int($0.rounded()) }),
                       in: fan.minimum.rounded(.up)...fan.maximum.rounded(.down))
                    .transition(.opacity)
                    .accessibilityLabel("\(title)目标转速").accessibilityValue("\(String(rpm)) RPM")
            }
        }.clipped()
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(compact ? Color.secondary : Color.settingsSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
