import SwiftUI

struct FridayToolButton: View {
    let symbol: String
    let label: String
    let action: () -> Void
    var selected = false
    init(_ symbol: String, _ label: String, selected: Bool = false, action: @escaping () -> Void) {
        self.symbol = symbol
        self.label = label
        self.selected = selected
        self.action = action
    }
    @PanelState private var inside = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(selected ? Color.toolLink : Color.settingsSecondary)
                .frame(width: 28, height: 28)
                .background(inside || selected ? Color.toolSelection : .clear, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }
        .buttonStyle(SettingsPressStyle()).onHover { inside = $0 }
        .help(label).accessibilityLabel(label)
    }
}

extension View {
    func fridayGroup() -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return background(Color.toolGroup, in: shape)
            .overlay(shape.strokeBorder(Color.primary.opacity(0.065), lineWidth: 0.75).allowsHitTesting(false))
    }
}
