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
    case openPrivacySettings, chooseInput, retry
}

struct StatusLine: Equatable {
    var word: String
    var detail: String
    var marker: StatusMarker
    var action: StatusAction?
}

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

/// Pass the state through `effectiveState` first: this does not see the switch.
func iconForm(state: EngineState, nrActive: Bool, bypass: Bool) -> IconForm {
    switch state {
    case .off: .off
    case .starting: .starting
    case .running: nrActive && !bypass ? .monitoringNROn : .monitoringNROff
    case .waitingForInput, .reconnecting, .outputUnavailable, .permissionNeeded, .failed: .attention
    }
}

/// `inputName` is the chosen input's name, or empty when none is chosen.
func statusLine(state: EngineState, isOn: Bool, nrStatus: NRStatus, nrOn: Bool, bypass: Bool,
                latencyMs: Int, inputName: String) -> StatusLine {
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
        return StatusLine(word: "Monitoring",
                          detail: monitoringDetail(nrStatus: nrStatus, nrOn: nrOn, bypass: bypass, latencyMs: latencyMs),
                          marker: .filledCircle, action: nil)
    case .waitingForInput:
        return StatusLine(
            word: "Waiting for radio interface",
            detail: "\(inputAtStart) isn’t connected. Plug in the Digirig and monitoring resumes on its own.",
            marker: .triangle, action: .chooseInput)
    case .reconnecting(let attempt):
        let seconds = Int(retryDelay(attempt: attempt))
        return StatusLine(
            word: "Reconnecting · try \(attempt)",
            detail: "The radio interface stopped sending audio. Trying again in \(seconds) s. Check the USB cable if this keeps happening.",
            marker: .triangle, action: .retry)
    case .outputUnavailable:
        // The design names the output device; the chosen output is not passed in here.
        return StatusLine(
            word: "Output not available",
            detail: "The chosen output isn’t connected. Radio Monitor won’t switch to another output by itself.",
            marker: .triangle, action: nil)
    case .permissionNeeded:
        return StatusLine(
            word: "Permission needed",
            detail: "macOS hasn’t allowed Radio Monitor to use audio input, so it can’t hear the radio interface.",
            marker: .triangle, action: .openPrivacySettings)
    case .failed(let reason):
        return StatusLine(word: "Problem", detail: reason, marker: .triangle, action: .retry)
    }
}

/// While audio flows: comparing wins, then the profile's NR choice, then where NR stands.
private func monitoringDetail(nrStatus: NRStatus, nrOn: Bool, bypass: Bool, latencyMs: Int) -> String {
    if bypass { return "Comparing: unfiltered" }
    let off = "Noise reduction off · \(latencyMs) ms"
    guard nrOn else { return off }
    switch nrStatus {
    case .idle: return "Noise reduction starting · \(latencyMs) ms"
    case .loading(let model): return "\(label(model)) loading…"
    case .ready(let model): return "\(label(model)) · \(latencyMs) ms"
    case .failed(let reason, let active?): return "\(label(active)) · \(reason)"
    case .failed(let reason, nil): return "Noise reduction off · \(reason)"
    }
}

private func label(_ model: NRModel) -> String {
    model.isExperimental ? "\(model.displayName) (Experimental)" : model.displayName
}
