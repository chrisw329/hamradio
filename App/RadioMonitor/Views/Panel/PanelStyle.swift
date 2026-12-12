import SwiftUI

/// Colours and type from docs/design/Panel.dc.html. Colour always comes with a shape or words.
enum PanelStyle {
    static let accent = Color(red: 0x00 / 255, green: 0x66 / 255, blue: 0xCC / 255)
    static let good = Color(red: 0x1F / 255, green: 0x7A / 255, blue: 0x3D / 255)
    static let attention = Color(red: 0xB2 / 255, green: 0x50 / 255, blue: 0x00 / 255)
    static let offGrey = Color(red: 0x8E / 255, green: 0x8E / 255, blue: 0x93 / 255)
    static let ringGrey = Color(red: 0x48 / 255, green: 0x48 / 255, blue: 0x4A / 255)
    static let track = Color.primary.opacity(0.1)
    static let width: CGFloat = 380
    /// The label column of the Strength, Volume and Output rows.
    static let labelWidth: CGFloat = 58
}

/// "PROFILE": small, semibold, secondary, upper case.
struct SectionLabel: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 11, weight: .semibold))
            .tracking(0.4)
            .foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A row label in the label column ("Strength", "Volume", "Output").
struct RowLabel: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .frame(width: PanelStyle.labelWidth, alignment: .leading)
    }
}
