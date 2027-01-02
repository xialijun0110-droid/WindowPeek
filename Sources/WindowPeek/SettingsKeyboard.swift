import SwiftUI

/// 快捷键示意图。只反映设置中选中的组合，不监听输入设备。
struct SettingsKeyboard: View {
    let shortcut: Shortcut
    let tint: Color
    @Environment(\.colorScheme) private var scheme

    private let key: String

    init(shortcut: Shortcut, tint: Color) {
        self.shortcut = shortcut
        self.tint = tint
        key = String(shortcut.label.split(separator: " ", maxSplits: 1).last ?? "")
    }

    private static let mainKeys = Set("`1234567890-=QWERTYUIOP[]\\ASDFGHJKL;'ZXCVBNM,./←↑↓→⌫↩".map(String.init))
        .union(["空格", "Tab"])

    var body: some View {
        let dark = scheme == .dark
        let background = Color(settingsRGB: dark ? 0x41444C : 0xD1D4DB)
        let capColor = Color(settingsRGB: dark ? 0x22242A : 0xFFFFFF)
        let outline = Color(nsColor: .separatorColor)
        // 示意图没有独立可交互的按键，整块绘制可以省去六十多个视图的排版和阴影图层。
        Canvas(rendersAsynchronously: true) { context, size in
            let unit = max(1, min((size.width - 30) / 15, (size.height - 28) / 4.45))
            let height = unit * 0.89
            let panel = CGRect(x: (size.width - unit * 15) / 2, y: (size.height - height * 5) / 2,
                               width: unit * 15, height: height * 5)
            let shell = Path(roundedRect: panel.insetBy(dx: -6, dy: -6), cornerRadius: 11)
            context.fill(shell, with: .color(background))
            context.stroke(shell, with: .color(outline), lineWidth: 0.7)
            var x = panel.minX
            var y = panel.minY
            func nextRow() { x = panel.minX; y += height }
            func cap(_ glyph: String, _ units: CGFloat = 1, active: Bool = false) {
                let rect = CGRect(x: x, y: y, width: unit * units, height: height).insetBy(dx: 1.5, dy: 1.5)
                x += unit * units
                let shape = Path(roundedRect: rect, cornerRadius: 4.5)
                context.fill(shape, with: .color(active ? tint : capColor))
                context.stroke(shape, with: .color(outline), lineWidth: 0.5)
                let label = Text(verbatim: glyph)
                    .font(.system(size: glyph.count > 3 ? 9 : 11, weight: active ? .semibold : .medium))
                    .foregroundColor(active ? .white : .primary)
                context.draw(label, at: CGPoint(x: rect.midX, y: rect.midY))
            }
            func letters(_ keys: String) {
                for letter in keys { cap(String(letter), active: key == String(letter)) }
            }
            letters("`1234567890-=")
            cap("⌫", 2, active: key == "⌫")
            nextRow()
            cap("tab", 1.5, active: key == "Tab")
            letters("QWERTYUIOP[]")
            cap("\\", 1.5, active: key == "\\")
            nextRow()
            cap("⇪", 1.75)
            letters("ASDFGHJKL;'")
            cap("↩", 2.25, active: key == "↩")
            nextRow()
            cap("⇧", 2.25, active: shortcut.modifiers.contains(.shift))
            letters("ZXCVBNM,./")
            cap("⇧", 2.75)
            nextRow()
            cap("fn")
            cap("⌃", active: shortcut.modifiers.contains(.control))
            cap("⌥", 1.25, active: shortcut.modifiers.contains(.option))
            cap("⌘", 1.4, active: shortcut.modifiers.contains(.command))
            cap("", 3.7, active: key == "空格")
            if Self.mainKeys.contains(key) {
                cap("⌘", 1.4)
                cap("⌥", 1.25)
            } else {
                cap(key, 2.65, active: true)
            }
            letters("←↑↓→")
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("组合键 \(shortcut.label)")
    }
}
