import AppKit
import ImageIO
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

    static let settingsGroup = panel(0xF5F5F6, 0x38383A)
    static let settingsHighlight = panel(0xE6F1FF, 0x284F7C)
    static let settingsLine = panel(0xE4E4E7, 0x48484B)

    init(settingsRGB value: UInt32) {
        self.init(.sRGB, red: Double(value >> 16 & 255) / 255,
                  green: Double(value >> 8 & 255) / 255, blue: Double(value & 255) / 255)
    }
}

// 浅色分组统一使用中性灰，图标和实时读数保留各自的强调色。
struct SettingsCardBackground: View {
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        shape.fill(Color.settingsGroup)
            .overlay(shape.strokeBorder(Color.settingsLine, lineWidth: 0.6))
    }
}

// 隔离图片解码。背景图按名称只解码一次，不占用切换页面时的主线程。
private actor SettingsImages {
    static let shared = SettingsImages()
    private let cache = NSCache<NSString, CGImage>()

    func load(_ name: String) -> CGImage? {
        if let image = cache.object(forKey: name as NSString) { return image }
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle.main
        #endif
        guard let url = bundle.url(forResource: name, withExtension: "png", subdirectory: "SettingsArt"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0,
                  [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { return nil }
        cache.setObject(image, forKey: name as NSString)
        return image
    }
}

struct SettingsArtwork: View {
    private let name: String
    @PanelState private var image: CGImage?

    init(_ name: String) { self.name = name }

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 2).resizable().interpolation(.high)
            } else {
                Color.clear
            }
        }
        .accessibilityHidden(true)
        .task(id: name) {
            let loaded = await SettingsImages.shared.load(name)
            if !Task.isCancelled { image = loaded }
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
    case tile, plain, tinted, navigation, detail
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
        let navigation = style == .navigation
        let tile = navigation || (!dark && style == .tile)
        let ink = Color(settingsRGB: dark ? colors.dark : colors.ink)
        let shape = RoundedRectangle(cornerRadius: navigation ? 5 : 6, style: .continuous)
        Image(systemName: symbol)
            .symbolRenderingMode(.monochrome)
            .font(.system(size: navigation ? 11 : (tile ? 12 : style == .detail ? 14 : 15),
                          weight: tile ? .semibold : .medium))
            .foregroundStyle(tile ? .white : ink.opacity(style == .detail ? 0.88 : 1))
            .frame(width: navigation ? 19 : 22, height: navigation ? 19 : 22)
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
    var symbolColor: ((Value) -> Color)? = nil
    var onPoint: ((Value) -> Void)? = nil
    let title: (Value) -> String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled

    @PanelState private var pointing: Value?
    @Environment(\.colorSchemeContrast) private var contrast
    private var index: Int { items.firstIndex(of: selection) ?? 0 }

    private func segment(_ item: Value) -> some View {
        HStack(spacing: 6) {
            if let icon = symbol?(item) {
                if let symbolColor {
                    SettingsIcon(icon, symbolColor(item)).environment(\.settingsIconStyle, .plain)
                } else {
                    Image(systemName: icon).foregroundStyle(item == selection ? Color.toolLink : .secondary)
                }
            }
            Text(title(item)).font(.body.weight(symbolColor != nil && item == selection ? .semibold : .medium)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.85)
        }.frame(width: width, height: height).contentShape(Rectangle())
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items, id: \.self) { item in
                Button { if item != selection { selection = item } } label: {
                    if symbolColor != nil {
                        segment(item)
                            .foregroundStyle(item == selection ? Color.panel(0x003D88, 0xFFFFFF) : Color.primary)
                            .background {
                                if item == pointing && item != selection {
                                    RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.055))
                                }
                            }
                            .onHover { inside in
                                if inside {
                                    pointing = item
                                    if item != selection { onPoint?(item) }
                                } else if pointing == item { pointing = nil }
                            }
                    } else {
                        segment(item)
                    }
                }
                .accessibilityAddTraits(item == selection ? .isSelected : [])
            }
        }
        .buttonStyle(SettingsPressStyle())
        .background(alignment: .leading) {
            // 设置导航只移动底色，彩色图标不用跟着遮罩再绘制一遍。
            if symbolColor != nil && showsSelection {
                RoundedRectangle(cornerRadius: height / 4, style: .continuous)
                    .fill(Color.panel(0xFFFFFF, 0x63636A))
                    .overlay {
                        RoundedRectangle(cornerRadius: height / 4, style: .continuous)
                            .strokeBorder(Color.primary.opacity(contrast == .increased ? 0.55 : 0.14), lineWidth: 0.7)
                    }
                    .frame(width: width, height: height)
                    .offset(x: CGFloat(index) * width)
                    .animation(reduceMotion ? nil : .smooth(duration: 0.17), value: selection)
            }
        }
        .overlay {
            if symbolColor == nil {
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
        }
        .padding(2)
        .background {
            let capsule = RoundedRectangle(cornerRadius: height / 4 + 2, style: .continuous)
            if symbolColor != nil {
                capsule.fill(Color.panel(0xE6E6E8, 0x404043))
            } else if neutral {
                capsule.fill(Color.toolField)
            } else {
                capsule.fill(.quaternary)
            }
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
    func settingsSwitch(_ size: ControlSize = .mini) -> some View {
        labelsHidden()
            .toggleStyle(.switch)
            .controlSize(size)
            .fixedSize()
            .frame(minHeight: 28)
    }
}

// 保留原生菜单的勾选、键盘导航和关闭行为，收起时与分段控件对齐。
struct SettingsMenu<Value: Hashable>: View {
    let label: String
    let items: [Value]
    @Binding var selection: Value
    let width: CGFloat
    let title: (Value) -> String

    var body: some View {
        Menu {
            Picker(label, selection: $selection) {
                ForEach(items, id: \.self) { Text(title($0)).tag($0) }
            }.pickerStyle(.inline)
        } label: {
            HStack(spacing: 4) {
                Text(title(selection)).lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.settingsSecondary)
            }
            .font(.system(size: 12.5))
            .padding(.horizontal, 10).frame(width: width, height: 25)
            .background(Color.panel(0xFFFFFF, 0x4B4B4E), in: RoundedRectangle(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.primary.opacity(0.13), lineWidth: 0.7) }
            .contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(SettingsPressStyle()).menuIndicator(.hidden)
        .accessibilityLabel(label).accessibilityValue(title(selection))
    }
}

// 设置窗口内的紧凑分组。浮窗仍使用各工具原来的样式和尺寸。
struct CompactSettingsGroup<Content: View>: View {
    let title: String?
    let inset: CGFloat
    @ViewBuilder let content: () -> Content

    init(_ title: String? = nil, inset: CGFloat = 15, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.inset = inset
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title {
                Text(title).font(.system(size: 13.5, weight: .semibold)).accessibilityAddTraits(.isHeader)
            }
            VStack(alignment: .leading, spacing: 0, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, inset)
                .background(SettingsCardBackground())
        }
    }
}
