import AppKit
import SwiftUI

extension Color {
    // 仅供新增面板使用。深浅色来自同一套原型，中性色保留分组层次。
    static func panel(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let value = appearance.bestMatch(from: [.aqua,.darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(value >> 16 & 255) / 255, green: CGFloat(value >> 8 & 255) / 255,
                           blue: CGFloat(value & 255) / 255, alpha: 1)
        })
    }

    static let toolSurface = panel(0xF5F5F7, 0x282829)
    static let toolCard = panel(0xFFFFFF, 0x313133)
    static let toolGroup = panel(0xF2F2F4, 0x353537)
    static let toolField = panel(0xE4E4E7, 0x404043)
    static let toolSelection = panel(0xDBEAFA, 0x29476B)
    static let toolLink = panel(0x005DBF, 0x82C3FF)
    static let toolActive = panel(0x006CE5, 0x006DE3)
    static let toolStatus = panel(0x006E56, 0x50DCBA)

    init(settingsRGB value: UInt32) {
        self.init(.sRGB, red: Double(value >> 16 & 255) / 255,
                  green: Double(value >> 8 & 255) / 255, blue: Double(value & 255) / 255)
    }
}

// 浅色分组统一使用中性灰，图标和实时读数保留各自的强调色。
struct SettingsCardBackground: View {
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        shape.fill(Color(settingsRGB: 0xF4F4F4))
            .overlay(shape.strokeBorder(Color(settingsRGB: 0xEAEAEA), lineWidth: 0.75))
    }
}

struct SettingsArtwork: View {
    private static let cache = NSCache<NSString, NSImage>()
    private let image: NSImage?

    init(_ name: String) {
        if let cached = Self.cache.object(forKey: name as NSString) {
            image = cached
            return
        }
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle.main
        #endif
        image = bundle.url(forResource: name, withExtension: "png", subdirectory: "SettingsArt")
            .flatMap { NSImage(contentsOf: $0) }
        if let image { Self.cache.setObject(image, forKey: name as NSString) }
    }

    var body: some View {
        if let image {
            Image(nsImage: image).resizable().interpolation(.high).accessibilityHidden(true)
        } else {
            Color.clear
        }
    }
}

struct SettingsLandscape: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Color.clear.overlay {
            SettingsArtwork(scheme == .dark ? "wide-d" : "wide-l")
                .aspectRatio(583 / 156, contentMode: .fill)
        }
        .clipped().allowsHitTesting(false)
    }
}

enum SettingsIconStyle {
    case tile, plain, tinted
}

private struct SettingsIconStyleKey: EnvironmentKey {
    static let defaultValue = SettingsIconStyle.tile
}

extension EnvironmentValues {
    var settingsIconStyle: SettingsIconStyle {
        get { self[SettingsIconStyleKey.self] }
        set { self[SettingsIconStyleKey.self] = newValue }
    }
}

struct SettingsIcon: View {
    @Environment(\.settingsIconStyle) private var style
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    private let symbol: String
    private let color: Color

    init(_ symbol: String, _ color: Color) {
        self.symbol = symbol
        self.color = color
    }

    // 左侧两列为浅色图标底色，右侧两列为浅、深背景上的单色符号。
    private var palette: (top: UInt32, bottom: UInt32, ink: UInt32, dark: UInt32) {
        switch enabled ? color : .gray {
        case .blue:   (0x2CB6FF, 0x0065F4, 0x0070E6, 0x62B0FF)
        case .teal:   (0x2BDBCC, 0x00A3B2, 0x008484, 0x52DCC9)
        case .green:  (0x66DE77, 0x14AE4A, 0x108245, 0x5FE086)
        case .orange: (0xFFB659, 0xFF7416, 0xBF5505, 0xFFB156)
        case .red:    (0xFF7364, 0xEE303D, 0xC72940, 0xFF8182)
        case .indigo: (0x9282FF, 0x4D46E5, 0x5543DD, 0xAAA2FF)
        case .purple: (0xDD76FF, 0xA52BDE, 0x963BC5, 0xD891FF)
        case .cyan:   (0x1FD4F3, 0x008BCC, 0x007995, 0x54D6FC)
        case .pink:   (0xFF77BB, 0xF22366, 0xC02763, 0xFF91BD)
        case .yellow: (0xFDD042, 0xFF9F0F, 0x986408, 0xFFE065)
        default:      (0xA4A8B2, 0x727783, 0x525762, 0xC8CAD0)
        }
    }

    var body: some View {
        let colors = palette
        let dark = scheme == .dark
        let tile = !dark && style == .tile
        let ink = Color(settingsRGB: dark ? colors.dark : colors.ink)
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        Image(systemName: symbol)
            .symbolRenderingMode(.monochrome)
            .font(.system(size: tile ? 12 : 15, weight: tile ? .semibold : .medium))
            .foregroundStyle(tile ? .white : ink)
            .frame(width: 22, height: 22)
            .background {
                if tile {
                    shape.fill(LinearGradient(colors: [Color(settingsRGB: colors.top), Color(settingsRGB: colors.bottom)],
                                              startPoint: .top, endPoint: .bottom))
                } else if style == .tinted && !dark {
                    shape.fill(ink.opacity(0.095))
                }
            }
            .accessibilityHidden(true)
    }
}

// 自绘按钮在按下时立即反馈，松手后短暂淡回。点击和键盘操作仍由 Button 处理。
struct SettingsPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.65 : 1)
            .animation(reduceMotion || configuration.isPressed ? nil : .easeOut(duration: 0.10),
                       value: configuration.isPressed)
    }
}

// 同一块选中底色在分段之间滑动，文字随遮罩变色，连续反向时接续当前位置。
struct SettingsSegments<Value: Hashable>: View {
    let label: String
    let items: [Value]
    @Binding var selection: Value
    let width: CGFloat
    var height: CGFloat = 24
    var showsSelection = true
    var neutral = false
    var symbol: ((Value) -> String?)? = nil
    let title: (Value) -> String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled

    private var index: Int { items.firstIndex(of: selection) ?? 0 }

    private func segment(_ item: Value) -> some View {
        HStack(spacing: 6) {
            if let icon = symbol?(item) {
                Image(systemName: icon).foregroundStyle(item == selection ? Color.toolLink : .secondary)
            }
            Text(title(item)).font(.body.weight(.medium)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.85)
        }.frame(width: width, height: height).contentShape(Rectangle())
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items, id: \.self) { item in
                Button { if item != selection { selection = item } } label: { segment(item) }
            }
        }
        .buttonStyle(SettingsPressStyle())
        .overlay {
            HStack(spacing: 0) {
                ForEach(items, id: \.self) { segment($0) }
            }
            .foregroundStyle(neutral ? Color.primary : Color(nsColor: .alternateSelectedControlTextColor))
            .background(neutral ? Color.panel(0xFFFFFF, 0x606063) : (enabled ? Color.accentColor : Color.gray.opacity(0.5)))
            .mask(alignment: .leading) {
                RoundedRectangle(cornerRadius: height / 4, style: .continuous)
                    .frame(width: width, height: height)
                    .offset(x: CGFloat(index) * width)
                    .animation(reduceMotion ? nil : .smooth(duration: 0.17), value: selection)
            }
            .opacity(showsSelection ? 1 : 0)
            .allowsHitTesting(false)
        }
        .padding(2)
        .background {
            let capsule = RoundedRectangle(cornerRadius: height / 4 + 2, style: .continuous)
            if neutral { capsule.fill(Color.toolField) } else { capsule.fill(.quaternary) }
        }
        .onMoveCommand { direction in
            guard enabled, direction == .left || direction == .right else { return }
            let next = index + (direction == .left ? -1 : 1)
            if items.indices.contains(next) { selection = items[next] }
        }
        .accessibilityRepresentation {
            if showsSelection {
                Picker(label, selection: $selection) {
                    ForEach(items, id: \.self) { Text(title($0)).tag($0) }
                }.pickerStyle(.segmented)
            } else {
                Text(label).accessibilityValue("不可用")
            }
        }
    }
}

extension Toggle {
    // 使用系统开关本身的按压、拖动和回弹，外层只负责设置行的尺寸。
    func settingsSwitch() -> some View {
        labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.mini)
            .fixedSize()
            .frame(minHeight: 28)
    }
}
