import SwiftUI

/// CPU 以单个逻辑核心为单位，内存以整份快照或详情组内的最高值为参照。
struct MemoryMeter: View {
    let label: String
    let fraction: Double?
    let tint: Color
    let width: CGFloat
    let hint: String
    var isHigh = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var spokenLabel: String { isHigh ? "内存 \(label)，高占用" : label }

    var body: some View {
        VStack(alignment: .trailing, spacing: 5) {
            HStack(spacing: 3) {
                if isHigh {
                    Image(systemName: "flame.fill").font(.system(size: 11))
                        .foregroundStyle(tint).fixedSize().accessibilityHidden(true)
                }
                Text(label).fontWeight(.medium).minimumScaleFactor(0.72)
                    .accessibilityLabel(spokenLabel)
            }
            ZStack(alignment: .leading) {
                Capsule().fill(tint.opacity(0.15))
                if let fraction, fraction > 0 {
                    Capsule().fill(tint.gradient)
                        .frame(width: max(2, width * min(1, fraction)))
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: fraction)
                }
            }.frame(width: width, height: 4).accessibilityHidden(true)
        }.monospacedDigit().lineLimit(1).help(hint)
    }

    static func cpu(_ cpu: Double?) -> Self {
        Self(label: MemoryFormat.cpu(cpu), fraction: cpu.map { $0 / 100 },
             tint: .teal, width: 47, hint: "100% 代表一个逻辑核心，超过时显示满格")
    }

    static func memory(_ bytes: UInt64, peak: UInt64, threshold: UInt64) -> Self {
        let isHigh = bytes >= threshold
        let scale = peak == 0 ? "暂无内存占用" : "以最高占用 \(MemoryFormat.bytes(peak)) 为满格"
        let hint = isHigh ? "高占用，已达到 \(MemoryFormat.bytes(threshold)) 阈值。\(scale)" : scale
        return Self(label: MemoryFormat.bytes(bytes), fraction: Double(bytes) / Double(max(peak, 1)),
                    tint: isHigh ? .orange : .blue, width: 68, hint: hint, isHigh: isHigh)
    }
}

extension MemoryScope {
    var icon: String {
        switch self {
        case .all: "square.grid.2x2.fill"
        case .large: "flame.fill"
        case .background: "moon.fill"
        case .protected: "shield.fill"
        case .suggested: "lightbulb.fill"
        }
    }

    var tint: Color {
        switch self {
        case .all: .blue
        case .large: .orange
        case .background: .indigo
        case .protected: .green
        case .suggested: .purple
        }
    }
}

struct MemoryFilters: View {
    @Binding var scope: MemoryScope
    @PanelState private var pressed: MemoryScope?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @Environment(\.layoutDirection) private var direction

    var body: some View {
        let scopes = MemoryScope.allCases
        let highlighted = pressed ?? scope
        HStack(spacing: 0) {
            ForEach(scopes, id: \.self) { item in
                let active = scope == item
                Button { if !active { scope = item } } label: {
                    HStack(spacing: 4) {
                        Image(systemName: item.icon).foregroundStyle(item.tint)
                            .font(.system(size: 12)).accessibilityHidden(true)
                        Text(item.rawValue).font(.callout.weight(active ? .semibold : .regular))
                            .lineLimit(1).fixedSize()
                    }
                    .frame(minWidth: 0, maxWidth: .infinity, minHeight: 28)
                    .contentShape(Rectangle())
                }
                .buttonStyle(FilterPress(item: item, pressed: $pressed))
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .background {
            // 只移动同一个选中底色，快速反向时从当前位置接续。
            GeometryReader { geo in
                let width = geo.size.width / CGFloat(scopes.count)
                let index = scopes.firstIndex(of: highlighted) ?? 0
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(.white.opacity(scheme == .dark ? 0.15 : 0.94))
                    .shadow(color: .black.opacity(0.09), radius: 1.5, y: 1)
                    .frame(width: width)
                    .offset(x: CGFloat(index) * width * (direction == .rightToLeft ? -1 : 1))
                    .animation(reduceMotion ? nil : .smooth(duration: 0.17), value: highlighted)
            }
        }
        .padding(3)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .contain).accessibilityLabel("筛选应用")
    }

    // 按下时只移动底色。松开确认、拖出取消和键盘操作仍由 Button 处理。
    private struct FilterPress: ButtonStyle {
        let item: MemoryScope
        @Binding var pressed: MemoryScope?

        func makeBody(configuration: Configuration) -> some View {
            configuration.label.onChange(of: configuration.isPressed) { _, down in
                if down { pressed = item }
                else if pressed == item { pressed = nil }
            }
        }
    }
}

/// 子进程分布使用真实内存占比。最多展示前四项，其余合并，避免许多细条难以辨认。
struct ProcessDistribution: View {
    let group: MemoryGroup
    static let palette: [Color] = [.blue, .indigo, .teal, .orange, .secondary]
    static func color(at index: Int) -> Color { palette[min(index, palette.count - 1)] }

    var body: some View {
        let top = group.processes.prefix(4).map(\.bytes)
        let shares = top + [group.bytes - top.reduce(0, +)]
        GeometryReader { geo in
            HStack(spacing: 0) {
                ForEach(shares.indices, id: \.self) { index in
                    let width = geo.size.width * CGFloat(shares[index]) / CGFloat(max(group.bytes, 1))
                    Rectangle().fill(Self.color(at: index).gradient)
                        .frame(width: width)
                        .overlay(alignment: .trailing) {
                            if width > 3 && index < shares.count - 1 {
                                Rectangle().fill(.background).frame(width: 1)
                            }
                        }
                }
            }
        }.frame(height: 7)
            .background(.quaternary).clipShape(Capsule())
            .accessibilityHidden(true)
    }
}
