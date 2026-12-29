import SwiftUI

/// 快捷键示意图。只反映设置中选中的组合，不监听输入设备。
struct SettingsKeyboard: View {
    let shortcut: Shortcut
    let tint: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    private let key: String

    init(shortcut: Shortcut, tint: Color) {
        self.shortcut = shortcut
        self.tint = tint
        key = String(shortcut.label.split(separator: " ", maxSplits: 1).last ?? "")
    }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let unit = max(1, min((size.width - 30) / 15, (size.height - 28) / 4.45))
            let height = unit * 0.89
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
                    cap("⇪", unit * 1.75)
                    letters("ASDFGHJKL;'", unit)
                    cap("↩", unit * 2.25, key == "↩")
                }
                HStack(spacing: 0) {
                    cap("⇧", unit * 2.25, shortcut.modifiers.contains(.shift))
                    letters("ZXCVBNM,./", unit)
                    cap("⇧", unit * 2.75)
                }
                HStack(spacing: 0) {
                    cap("fn", unit)
                    cap("⌃", unit, shortcut.modifiers.contains(.control))
                    cap("⌥", unit * 1.25, shortcut.modifiers.contains(.option))
                    cap("⌘", unit * 1.4, shortcut.modifiers.contains(.command))
                    cap("", unit * 3.7, key == "空格")
                    if Self.mainKeys.contains(key) {
                        cap("⌘", unit * 1.4)
                        cap("⌥", unit * 1.25)
                    } else {
                        // F 键、数字小键盘等不在精简布局内，给它们留一个临时键位。
                        cap(key, unit * 2.65, true)
                    }
                    cap("←", unit, key == "←")
                    cap("↑", unit, key == "↑")
                    cap("↓", unit, key == "↓")
                    cap("→", unit, key == "→")
                }
            }
            .frame(width: unit * 15, height: height * 5)
            .padding(6)
            .background(chassis)
            .position(x: size.width / 2, y: size.height / 2)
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
        return shape.fill(Color(settingsRGB: scheme == .dark ? 0x41444C : 0xD1D4DB))
            .overlay(shape.strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.7))
            .shadow(color: .black.opacity(0.15), radius: 2.5, y: 1)
    }

    private func cap(_ glyph: String, _ width: CGFloat, _ active: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: 4.5, style: .continuous)
        let base = Color(settingsRGB: scheme == .dark ? 0x22242A : 0xFFFFFF)
        return Text(glyph)
            .font(.system(size: glyph.count > 3 ? 9 : 11, weight: active ? .semibold : .medium))
            .lineLimit(1).minimumScaleFactor(0.75)
            .foregroundStyle(active ? Color.white : .primary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                shape.fill(active ? tint : base)
                    .overlay(shape.strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.15), radius: 0.5, y: 0.5)
            }
            .padding(1.5)
            .frame(width: width)
    }
}
