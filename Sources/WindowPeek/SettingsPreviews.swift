import SwiftUI

/// 只展示选区及工具栏的外观，预览不触发屏幕录制，也不拦截点击。
struct SnippingPreview: View {
    @Environment(\.colorScheme) private var scheme
    private let tools = ["square", "circle", "arrow.up.right", "pencil.tip", "textformat",
                         "eraser", "pin.fill", "square.and.arrow.down", "checkmark"]

    var body: some View {
        let dark = scheme == .dark
        SettingsLandscape()
            .frame(height: 146)
            .overlay {
                Canvas { context, size in
                    let bounds = CGRect(origin: .zero, size: size)
                    let selection = bounds.insetBy(dx: size.width * 0.1, dy: 10)
                    var mask = Path(bounds)
                    mask.addRect(selection)
                    context.fill(mask, with: .color(.black.opacity(0.32)), style: FillStyle(eoFill: true))
                    context.stroke(Path(selection), with: .color(.white), lineWidth: 1.25)
                    for x in [selection.minX, selection.midX, selection.maxX] {
                        for y in [selection.minY, selection.midY, selection.maxY] {
                            guard x != selection.midX || y != selection.midY else { continue }
                            let dot = Path(ellipseIn: CGRect(x: x - 3, y: y - 3, width: 6, height: 6))
                            context.fill(dot, with: .color(.white))
                            context.stroke(dot, with: .color(.black.opacity(0.12)), lineWidth: 0.5)
                        }
                    }
                }
            }
            .overlay(alignment: .bottomLeading) {
                GeometryReader { geometry in
                    HStack(spacing: 0) {
                        ForEach(tools, id: \.self) { tool in
                            let tinted = tool == "pencil.tip" || tool == "checkmark"
                            Group {
                                if tool == "textformat" { Text(verbatim: "Aa") }
                                else { Image(systemName: tool) }
                            }
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(tinted ? Color.blue : Color.primary)
                            .frame(width: 27, height: 30)
                        }
                    }
                    .padding(.horizontal, 3)
                    .background(Color(settingsRGB: dark ? 0x393B41 : 0xFFFFFF), in: RoundedRectangle(cornerRadius: 8))
                    .shadow(color: .black.opacity(0.22), radius: 4, y: 1)
                    .position(x: geometry.size.width * 0.12 + 124, y: geometry.size.height - 22)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 11))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// 使用归一化坐标绘制轻量示意窗口，实际尺寸及位置由窗口总览的 Grid 决定。
struct PreviewWindow: View {
    let index: Int
    @Environment(\.colorScheme) private var scheme
    private static let colors: [Color] = [.blue, .green, .purple, .orange, .teal, .pink, .indigo, .cyan]

    var body: some View {
        let dark = scheme == .dark
        let photo = dark && (index == 0 || index == 5)
        let color = Self.colors[index % Self.colors.count]
        ZStack {
            if photo { SettingsLandscape() }
            Canvas { context, size in
                context.scaleBy(x: size.width / 54, y: size.height / 35)
                if !photo {
                    let bottom = dark ? Color(settingsRGB: 0x373A41) : color
                    let top = dark ? Color(settingsRGB: 0x484C53) : color.opacity(0.65)
                    context.fill(Path(CGRect(x: 0, y: 0, width: 54, height: 35)),
                                 with: .linearGradient(Gradient(colors: [top, bottom]), startPoint: .zero,
                                                       endPoint: CGPoint(x: 52, y: 35)))
                    drawContents(in: context, dark: dark, color: color)
                }
                context.fill(Path(CGRect(x: 0, y: 0, width: 54, height: 8)),
                             with: .color(dark ? Color(white: 0.29) : .white))
                for (i, dot) in [Color.red, .orange, .green].enumerated() {
                    context.fill(Path(ellipseIn: CGRect(x: 3 + CGFloat(i) * 5, y: 2.5, width: 3, height: 3)),
                                 with: .color(dot))
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay {
            if index == 0 && !dark || index == 1 && dark {
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(dark ? Color.cyan : Color.blue, lineWidth: 1.6).padding(dark ? -2 : -1)
            }
        }
        .shadow(color: .black.opacity(0.13), radius: 1.2, y: 1)
    }

    private func drawContents(in context: GraphicsContext, dark: Bool, color: Color) {
        func block(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ color: Color) {
            let rect = CGRect(x: x, y: y, width: w, height: h)
            context.fill(Path(roundedRect: rect, cornerRadius: min(2, h / 2)), with: .color(color))
        }

        if !dark {
            block(6, 13, 13, 16, .white.opacity(0.30))
            block(24, 13, 23, 16, .white.opacity(0.75))
            block(27, 17, 11, 1, color)
            block(27, 21, 16, 1, color)
            block(27, 25, 9, 1, color.opacity(0.55))
        } else if index == 4 || index == 6 {
            var chart = Path()
            chart.move(to: CGPoint(x: 5, y: 29))
            for (i, value) in [23, 24, 17, 14, 22, 19, 10, 21, 16, 19, 11].enumerated() {
                chart.addLine(to: CGPoint(x: 9 + i * 4, y: value))
            }
            context.stroke(chart, with: .color(index == 4 ? .cyan : .pink), lineWidth: 1.3)
        } else if index == 3 {
            for (i, width) in [28, 36, 19, 42].enumerated() {
                block(6, 11 + CGFloat(i) * 5.5, CGFloat(width), 2, .purple.opacity(i == 0 ? 1 : 0.45))
            }
        } else {
            let accent: Color = index == 2 ? .orange : (index == 1 ? .green : .indigo)
            block(0, 8, 13, 27, .white.opacity(0.06))
            for i in 0..<3 {
                let y = 11 + CGFloat(i) * 8
                block(3, y + 1, 7, 2, accent.opacity(0.65))
                if index == 2 {
                    block(16 + CGFloat(i) * 12, 14, 10, 8, .blue)
                    block(16 + CGFloat(i) * 12, 25, 10, 1, .white.opacity(0.30))
                } else {
                    block(16, y, 5, 5, accent)
                    block(24, y + 0.5, 18, 1, accent)
                    block(24, y + 3, 21, 1, .white.opacity(0.55))
                }
            }
        }
    }
}
