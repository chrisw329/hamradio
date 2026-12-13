// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import RadioEngine

// What the menu-bar icon and the top of the panel show for each state. Words and messages
// are from docs/design/PanelStates.dc.html; icon forms from docs/design/Main.dc.html. State is
// never shown by colour alone: every state has a marker shape and words.

/// The menu-bar icon's drawings (Main.dc.html).
enum IconForm: CaseIterable {
    case off, starting, monitoringNROn, monitoringNROff, attention
}

/// The panel's status marker: square = off, dashed ring = starting, filled circle =
/// monitoring, triangle = needs attention (docs/design/README.md).
enum StatusMarker {
    case square, dashedRing, filledCircle, triangle
}

/// The one button the panel offers in a state, where the person can act.
enum StatusAction {
    case openPrivacySettings, chooseInput, chooseOutput, retry, retryNoiseReduction, showDetails

    /// The button's words (PanelStates.dc.html).
    var title: String {
        switch self {
        case .openPrivacySettings: "Open System Settings"
        case .chooseInput: "Choose an input…"
        case .chooseOutput: "Choose output…"
        case .retry: "Try now"
        case .retryNoiseReduction: "Try again"
        case .showDetails: "Show details"
        }
    }

    /// The "Show details" button once the details are showing.
    static let hideDetailsTitle = "Hide details"

    /// System Settings → Privacy & Security → Microphone.
    static let privacySettingsURL =
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!
}

struct StatusLine: Equatable {
    var word: String
    var detail: String
    var marker: StatusMarker
    var action: StatusAction?
    /// What "Show details" reveals.
    var details: String? = nil
    /// A hint shown under the message (the no-audio help in the Waiting state).
    var help: String? = nil
    /// A second, less prominent button beside `action` (the noise-reduction card's details).
    var secondAction: StatusAction? = nil
}

/// Help for a radio that is connected but silent (shown while waiting, and on the volume warning).
let noAudioHelp = "No audio? On the G90, use U-D or L-D mode so receive audio reaches the Digirig, and turn AF volume up."

/// The state to show, given the switch. The switch leads while the engine catches up: on with
/// the engine still off shows Starting, and off shows Off whatever the engine still reports,
/// except Permission needed, which waits on the person and is shown with the switch off too.
func effectiveState(_ state: EngineState, isOn: Bool) -> EngineState {
    if isOn { return state == .off ? .starting : state }
    return state == .permissionNeeded ? .permissionNeeded : .off
}

/// True when the profile wants noise reduction and a model is installed and audible.
func nrActive(nrStatus: NRStatus, nrOn: Bool) -> Bool {
    guard nrOn else { return false }
    switch nrStatus {
    case .ready, .failed(_, .some): return true
    case .idle, .loading, .failed(_, .none): return false
    }
}

/// True when the profile wants noise reduction and no model could be installed: audio flows
/// without it, and the panel shows the design's "Problem" card.
func nrFailedWithoutModel(nrStatus: NRStatus, nrOn: Bool) -> Bool {
    guard nrOn, case .failed(_, nil) = nrStatus else { return false }
    return true
}

/// Pass the state through `effectiveState` first: this does not see the switch.
func iconForm(state: EngineState, nrStatus: NRStatus, nrOn: Bool, bypass: Bool) -> IconForm {
    switch state {
    case .off: .off
    case .starting: .starting
    case .running:
        if nrFailedWithoutModel(nrStatus: nrStatus, nrOn: nrOn) {
            .attention
        } else {
            nrActive(nrStatus: nrStatus, nrOn: nrOn) && !bypass ? .monitoringNROn : .monitoringNROff
        }
    case .waitingForInput, .reconnecting, .outputUnavailable, .permissionNeeded, .failed: .attention
    }
}

/// `inputName` is the chosen input's name, or empty when none is chosen. `outputName` is the
/// chosen output device's name, or empty when following the Mac's sound output. `outputIsRadio`:
/// following the Mac, whose sound output is the radio interface (which the engine refuses).
/// `canRetry` false: a hung worker poisoned the engine, so "Try now" is not offered.
func statusLine(state: EngineState, isOn: Bool, nrStatus: NRStatus, nrOn: Bool, bypass: Bool,
                latencyMs: Int, inputName: String, outputName: String, outputIsRadio: Bool = false,
                canRetry: Bool = true) -> StatusLine {
    let input = inputName.isEmpty ? "the radio interface" : inputName
    let inputAtStart = inputName.isEmpty ? "The radio interface" : inputName
    switch effectiveState(state, isOn: isOn) {
    case .off:
        return StatusLine(
            word: "Off",
            detail: "Not monitoring. Turn the switch on to hear the radio. Nothing starts by itself unless you choose that in Settings.",
            marker: .square, action: nil)
    case .starting:
        let loading = nrOn ? " and loading the noise-reduction model" : ""
        return StatusLine(word: "Starting…", detail: "Opening \(input)\(loading). Usually under a second.",
                          marker: .dashedRing, action: nil)
    case .running:
        // A failure outlasts a compare, so it wins over "Comparing".
        if nrFailedWithoutModel(nrStatus: nrStatus, nrOn: nrOn), case .failed(let reason, _) = nrStatus {
            return StatusLine(
                word: "Noise reduction unavailable",
                detail: "The noise-reduction model failed to load. Audio is still playing with noise reduction off.",
                marker: .triangle, action: .retryNoiseReduction, details: reason, secondAction: .showDetails)
        }
        return StatusLine(word: "Monitoring",
                          detail: monitoringDetail(nrStatus: nrStatus, nrOn: nrOn, bypass: bypass, latencyMs: latencyMs),
                          marker: .filledCircle, action: nil)
    case .waitingForInput:
        return StatusLine(
            word: "Waiting for radio interface",
            detail: "\(inputAtStart) isn’t connected. Plug in the Digirig and monitoring resumes on its own.",
            marker: .triangle, action: .chooseInput, help: noAudioHelp)
    case .reconnecting(let attempt):
        let seconds = Int(retryDelay(attempt: attempt))
        return StatusLine(
            word: "Reconnecting · try \(attempt)",
            detail: "The radio interface stopped sending audio. Trying again in \(seconds) s. Check the USB cable if this keeps happening.",
            marker: .triangle, action: .retry)
    case .outputUnavailable:
        if outputName.isEmpty && outputIsRadio {
            return StatusLine(
                word: "Output not available",
                detail: "The Mac's sound output is set to the radio interface, whose outputs carry the radio's transmit audio. Choose another output in System Settings → Sound, or pin one here.",
                marker: .triangle, action: .chooseOutput)
        }
        let output = outputName.isEmpty ? "The chosen output" : outputName
        return StatusLine(
            word: "Output not available",
            detail: "\(output) isn’t connected. Radio Monitor won’t switch to another output by itself.",
            marker: .triangle, action: .chooseOutput)
    case .permissionNeeded:
        return StatusLine(
            word: "Permission needed",
            detail: "macOS hasn’t allowed Radio Monitor to use audio input, so it can’t hear the radio interface.",
            marker: .triangle, action: .openPrivacySettings)
    case .failed(let reason):
        return StatusLine(word: "Problem", detail: reason, marker: .triangle, action: canRetry ? .retry : nil)
    }
}

/// While audio flows: comparing wins, then the profile's NR choice, then where NR stands.
private func monitoringDetail(nrStatus: NRStatus, nrOn: Bool, bypass: Bool, latencyMs: Int) -> String {
    if bypass { return "Comparing: unfiltered" }
    let off = "Noise reduction off · \(latencyMs) ms"
    guard nrOn else { return off }
    switch nrStatus {
    case .idle: return "Noise reduction starting · \(latencyMs) ms"
    case .loading(let model): return "\(nrModelLabel(model)) loading…"
    case .ready(let model): return "\(nrModelLabel(model)) · \(latencyMs) ms"
    case .failed(let reason, let active?): return "\(nrModelLabel(active)) · \(reason)"
    case .failed(let reason, nil): return "Noise reduction off · \(reason)"     // shown as a problem instead
    }
}

/// The model's name, marked when experimental.
func nrModelLabel(_ model: NRModel) -> String {
    model.isExperimental ? "\(model.displayName) (Experimental)" : model.displayName
}
