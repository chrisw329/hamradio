import SwiftUI

/// "Hold to compare": unfiltered audio while pressed, back to what it was on release. It
/// shares `AppModel.bypass` with the global shortcut.
struct CompareButton: View {
    let model: AppModel

    var body: some View {
        let holding = model.isHoldingCompare
        let shape = RoundedRectangle(cornerRadius: 8)
        Text(holding ? "Hearing unfiltered audio — release to return" : "Hold to compare")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(holding ? Color.white : Color.primary)
            .frame(maxWidth: .infinity, minHeight: 40)
            .background(shape.fill(holding ? Color(white: 0.11) : Color(nsColor: .controlBackgroundColor)))
            .overlay(shape.strokeBorder(holding ? Color.clear : PanelStyle.offGrey,
                                        style: StrokeStyle(lineWidth: 1, dash: [3, 2])))
            .contentShape(shape)
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in model.beginHoldToCompare() }
                .onEnded { _ in model.endHoldToCompare() })
            .opacity(model.isOn ? 1 : 0.45)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Hold to compare")
            .accessibilityValue(holding ? "Hearing unfiltered audio" : "")
            .accessibilityHint("Plays the unfiltered audio while held.")
            .accessibilityAddTraits(.isButton)
    }
}
