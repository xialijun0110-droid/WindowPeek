import SwiftUI

/// 快捷键示意图。只反映设置中选中的组合，不监听输入设备。
struct SettingsKeyboard: View {
    let shortcut: Shortcut
    let tint: Color
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var dark: Bool { scheme == .dark }
    private var key: String { String(shortcut.label.split(separator: " ", maxSplits: 1).last ?? "") }
    private var light: Color { dark ? Color(white: 0.33) : Color(white: 0.99) }
    private var shade: Color { dark ? Color(white: 0.22) : Color(white: 0.92) }
    private var ink: Color { dark ? .white : Color(white: 0.23) }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            // 底部比顶部多留出 4pt，用来表现铝制底座和投影。
            let unit = max(1, min((size.width - 30) / 15, (size.height - 28) / 4.35))
            let height = unit * 0.87
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    letters("`1234567890-=", unit)
                    cap("⌫", unit * 2, key == "⌫")
                }
                HStack(spacing: 0) {
                    cap("tab", unit * 1.5, key == "Tab")
                    letters("QWERTYUIOP[]", unit)
                    cap("\\", unit * 1.5, key == "\\")
                }
                HStack(spacing: 0) {
                    cap("caps lock", unit * 1.75)
                    letters("ASDFGHJKL;'", unit)
                    cap("return", unit * 2.25, key == "↩")
                }
                HStack(spacing: 0) {
                    cap("⇧", unit * 2.25, shortcut.modifiers.contains(.shift), name: "shift")
                    letters("ZXCVBNM,./", unit)
                    cap("⇧", unit * 2.75, name: "shift")
                }
                HStack(spacing: 0) {
                    cap("fn", unit)
                    cap("⌃", unit, shortcut.modifiers.contains(.control), name: "control")
                    cap("⌥", unit * 1.25, shortcut.modifiers.contains(.option), name: "option")
                    cap("⌘", unit * 1.4, shortcut.modifiers.contains(.command), name: "command")
                    cap("", unit * 4.7, key == "空格")
                    if Self.mainKeys.contains(key) {
                        cap("⌘", unit * 1.4, name: "command")
                        cap("⌥", unit * 1.25, name: "option")
                    } else {
                        // F 键、数字小键盘等不在精简布局内，给它们留一个临时键位。
                        cap(key, unit * 2.65, true)
                    }
                    cap("←", unit, key == "←")
                    VStack(spacing: 0) {
                        cap("↑", unit, key == "↑")
                        cap("↓", unit, key == "↓")
                    }
                    cap("→", unit, key == "→")
                }
            }
            .frame(width: unit * 15, height: height * 5)
            .padding(6)
            .background(chassis)
            .position(x: size.width / 2, y: size.height / 2 - 2)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.17), value: shortcut)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("组合键 \(shortcut.label)")
    }

    private static let mainKeys = Set("`1234567890-=QWERTYUIOP[]\\ASDFGHJKL;'ZXCVBNM,./←↑↓→⌫↩".map(String.init))
        .union(["空格", "Tab"])

    private func letters(_ string: String, _ width: CGFloat) -> some View {
        ForEach(Array(string), id: \.self) { character in
            cap(String(character), width, key == String(character))
        }
    }

    private var chassis: some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        let metal = dark
            ? [0.36, 0.20, 0.15, 0.24, 0.18]
            : [0.94, 0.79, 0.73, 0.86, 0.78]
        return shape.fill(LinearGradient(colors: metal.map { Color(white: $0) },
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay(shape.strokeBorder(.white.opacity(dark ? 0.25 : 0.85)))
            .background(shape.fill(Color(white: dark ? 0.1 : 0.66)).offset(y: 1.5))
            .shadow(color: .black.opacity(0.17), radius: 3, y: 2)
            .shadow(color: .black.opacity(0.10), radius: 5, y: 4)
    }

    private func cap(_ glyph: String, _ width: CGFloat, _ active: Bool = false, name: String? = nil) -> some View {
        let shape = RoundedRectangle(cornerRadius: 4.5, style: .continuous)
        return VStack(spacing: 0) {
            if let name {
                Text(glyph).font(.system(size: 11, weight: .semibold))
                Text(name).font(.system(size: 6.3, weight: .medium))
            } else {
                Text(glyph)
                    .font(.system(size: glyph.count == 1 ? 11 : 8.5, weight: active ? .semibold : .medium))
            }
        }
        .lineLimit(1).minimumScaleFactor(0.75)
        .foregroundStyle(active ? .white : ink)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            shape.fill(LinearGradient(colors: [light, shade], startPoint: .top, endPoint: .bottom))
                .overlay(shape.fill(tint.gradient).opacity(active ? 1 : 0))
                .overlay(shape.strokeBorder(.white.opacity(active || dark ? 0.2 : 0.85), lineWidth: 0.8))
                .background(shape.fill(Color(white: dark ? 0.10 : 0.67)).offset(y: 1.1))
                .shadow(color: .black.opacity(0.23), radius: 0.8, y: 0.8)
                .shadow(color: tint.opacity(active ? 0.62 : 0), radius: 4, y: 0)
        }
        .offset(y: active ? 0.8 : 0)
        .padding(1.9)
        .frame(width: width)
    }
}
