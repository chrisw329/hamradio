// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// "Hold to compare": unfiltered audio while pressed, back to what it was on release. It
/// shares `AppModel.bypass` with the global shortcut. VoiceOver cannot press and hold, so its
/// action toggles bypass instead.
struct CompareButton: View {
    let model: AppModel

    /// True while pressed. Gesture state resets by itself when the gesture ends or is
    /// cancelled, so a lost mouse-up cannot leave the audio unfiltered.
    @GestureState private var pressing = false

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
            .gesture(DragGesture(minimumDistance: 0).updating($pressing) { _, state, _ in state = true })
            .onChange(of: pressing) { _, pressed in
                if pressed { model.beginHoldToCompare() } else { model.endHoldToCompare() }
            }
            .disabled(!model.isOn)
            .opacity(model.isOn ? 1 : 0.45)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Compare with unfiltered audio")
            .accessibilityValue(model.bypass ? "Unfiltered" : "Filtered")
            .accessibilityHint("Hold to hear the unfiltered audio. With VoiceOver, activate to switch.")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { model.toggleBypass() }
    }
}
