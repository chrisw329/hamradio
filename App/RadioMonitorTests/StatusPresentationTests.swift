// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Foundation
import Testing
import RadioEngine
@testable import RadioMonitor

struct StatusPresentationTests {
    private let input = "USB PnP Sound Device"
    private let output = "External Headphones"

    private func line(_ state: EngineState, isOn: Bool = true, nr: NRStatus = .ready(.standard),
                      nrOn: Bool = true, bypass: Bool = false, latency: Int = 78) -> StatusLine {
        statusLine(state: state, isOn: isOn, nrStatus: nr, nrOn: nrOn, bypass: bypass,
                   latencyMs: latency, inputName: input, outputName: output)
    }

    /// Every `EngineState` case. The switch has no `default`, so a new case breaks this build.
    private static let allStates: [EngineState] = {
        let states: [EngineState] = [.off, .starting, .running, .waitingForInput, .reconnecting(attempt: 3),
                                     .outputUnavailable, .permissionNeeded, .failed(reason: "Device busy")]
        for s in states {
            switch s {
            case .off, .starting, .running, .waitingForInput, .reconnecting, .outputUnavailable,
                 .permissionNeeded, .failed: break
            }
        }
        return states
    }()

    @Test func everyStateHasAShapeAndWords() {
        var words = Set<String>()
        for state in Self.allStates {
            let l = line(state, isOn: state != .off)
            #expect(!l.word.isEmpty, "\(state)")
            #expect(!l.detail.isEmpty, "\(state)")
            words.insert(l.word)
            let expected: StatusMarker = switch state {
            case .off: .square
            case .starting: .dashedRing
            case .running: .filledCircle
            default: .triangle
            }
            #expect(l.marker == expected, "\(state)")
        }
        #expect(words.count == Self.allStates.count)     // each state reads differently
    }

    @Test func wordsAndMessagesFollowTheDesign() {
        #expect(line(.off, isOn: false) == StatusLine(
            word: "Off",
            detail: "Not monitoring. Turn the switch on to hear the radio. Nothing starts by itself unless you choose that in Settings.",
            marker: .square, action: nil))
        #expect(line(.starting) == StatusLine(
            word: "Starting…",
            detail: "Opening USB PnP Sound Device and loading the noise-reduction model. Usually under a second.",
            marker: .dashedRing, action: nil))
        #expect(line(.starting, nrOn: false).detail == "Opening USB PnP Sound Device. Usually under a second.")
        #expect(line(.reconnecting(attempt: 3)) == StatusLine(
            word: "Reconnecting · try 3",
            detail: "The radio interface stopped sending audio. Trying again in 8 s. Check the USB cable if this keeps happening.",
            marker: .triangle, action: .retry))
        #expect(line(.reconnecting(attempt: 1)).detail.contains("Trying again in 2 s."))
        #expect(line(.outputUnavailable) == StatusLine(
            word: "Output not available",
            detail: "External Headphones isn’t connected. Radio Monitor won’t switch to another output by itself.",
            marker: .triangle, action: .chooseOutput))
        // Following the Mac's output: no device name to give.
        #expect(statusLine(state: .outputUnavailable, isOn: true, nrStatus: .idle, nrOn: true, bypass: false,
                           latencyMs: 0, inputName: input, outputName: "").detail
                == "The chosen output isn’t connected. Radio Monitor won’t switch to another output by itself.")
        #expect(line(.failed(reason: "The audio device is busy.")) == StatusLine(
            word: "Problem", detail: "The audio device is busy.", marker: .triangle, action: .retry))
    }

    @Test func monitoringDetailShowsModelAndDelay() {
        #expect(line(.running) == StatusLine(word: "Monitoring", detail: "NNR Standard · 78 ms",
                                             marker: .filledCircle, action: nil))
        #expect(line(.running, nrOn: false).detail == "Noise reduction off · 78 ms")
        #expect(line(.running, nr: .idle, nrOn: false, latency: 40).detail == "Noise reduction off · 40 ms")
        #expect(line(.running, nr: .loading(.standard)).detail == "NNR Standard loading…")
        #expect(line(.running, nr: .idle).detail == "Noise reduction starting · 78 ms")
    }

    @Test func premiumIsMarkedExperimental() {
        #expect(line(.running, nr: .ready(.premium)).detail == "NNR Premium (Experimental) · 78 ms")
        #expect(line(.running, nr: .loading(.premium)).detail == "NNR Premium (Experimental) loading…")
    }

    @Test func bypassShowsComparing() {
        #expect(line(.running, bypass: true) == StatusLine(word: "Monitoring", detail: "Comparing: unfiltered",
                                                           marker: .filledCircle, action: nil))
        #expect(line(.running, nrOn: false, bypass: true).detail == "Comparing: unfiltered")
    }

    @Test func noiseReductionFailureKeepsAudioAndGivesTheReason() {
        let reason = "Noise reduction could not start"
        // The design's "Problem" card: audio still flows, NR is off, the reason is one click away.
        #expect(line(.running, nr: .failed(reason: reason, active: nil)) == StatusLine(
            word: "Noise reduction unavailable",
            detail: "The noise-reduction model failed to load. Audio is still playing with noise reduction off.",
            marker: .triangle, action: .retryNoiseReduction, details: reason, secondAction: .showDetails))
        // Comparing does not hide it: the failure outlasts the compare.
        #expect(line(.running, nr: .failed(reason: reason, active: nil), bypass: true).word
                == "Noise reduction unavailable")
        // A failed model change with the previous model still playing: monitoring as usual.
        #expect(line(.running, nr: .failed(reason: reason, active: .standard)).detail
                == "NNR Standard · Noise reduction could not start")
        #expect(line(.running, nr: .failed(reason: reason, active: .premium)).detail
                == "NNR Premium (Experimental) · Noise reduction could not start")
        // The profile has NR off: the failure does not matter to what is heard.
        #expect(line(.running, nr: .failed(reason: reason, active: nil), nrOn: false).detail
                == "Noise reduction off · 78 ms")
    }

    @Test func permissionDeniedOffersSettings() {
        let l = line(.permissionNeeded)
        #expect(l.word == "Permission needed")
        #expect(l.detail == "macOS hasn’t allowed Radio Monitor to use audio input, so it can’t hear the radio interface.")
        #expect(l.marker == .triangle)
        #expect(l.action == .openPrivacySettings)
        // The design shows it with the switch off as well.
        #expect(line(.permissionNeeded, isOn: false) == l)
    }

    @Test func waitingNamesTheInput() {
        let l = statusLine(state: .waitingForInput, isOn: true, nrStatus: .idle, nrOn: true, bypass: false,
                           latencyMs: 0, inputName: "Some Interface", outputName: "")
        #expect(l.word == "Waiting for radio interface")
        #expect(l.detail == "Some Interface isn’t connected. Plug in the Digirig and monitoring resumes on its own.")
        #expect(l.marker == .triangle)
        #expect(l.action == .chooseInput)
        // No input chosen.
        #expect(statusLine(state: .waitingForInput, isOn: true, nrStatus: .idle, nrOn: true, bypass: false,
                           latencyMs: 0, inputName: "", outputName: "").detail.hasPrefix("The radio interface isn’t connected."))
        #expect(statusLine(state: .starting, isOn: true, nrStatus: .idle, nrOn: false, bypass: false,
                           latencyMs: 0, inputName: "", outputName: "").detail == "Opening the radio interface. Usually under a second.")
    }

    @Test func switchAndEngineDisagree() {
        // Turned on, the engine has not reported yet: show the start, not Off.
        #expect(line(.off, isOn: true).word == "Starting…")
        #expect(line(.off, isOn: true).marker == .dashedRing)
        #expect(effectiveState(.off, isOn: true) == .starting)
        // Turned off, the engine has not reported its stop yet: show Off.
        for state: EngineState in [.starting, .running, .waitingForInput, .reconnecting(attempt: 2),
                                   .outputUnavailable, .failed(reason: "x")] {
            #expect(line(state, isOn: false).word == "Off", "\(state)")
            #expect(effectiveState(state, isOn: false) == .off, "\(state)")
        }
        // Except permission: it still needs the person to act.
        #expect(effectiveState(.permissionNeeded, isOn: false) == .permissionNeeded)
        // On and the engine failed: show the problem, with retry.
        #expect(line(.failed(reason: "x"), isOn: true).action == .retry)
    }

    /// A hung worker poisoned the I/O: nothing can restart it, so "Try now" is not offered.
    @Test func hungFailureOffersNoRetry() {
        let hung = statusLine(state: .failed(reason: "Audio processing stopped responding. Quit and reopen Radio Monitor."),
                              isOn: true, nrStatus: .idle, nrOn: true, bypass: false, latencyMs: 0,
                              inputName: input, outputName: output, canRetry: false)
        #expect(hung.word == "Problem")
        #expect(hung.action == nil)
        #expect(hung.secondAction == nil)
    }

    /// Following the Mac, whose sound output is the radio interface: say so and how to fix it,
    /// instead of "The chosen output isn't connected".
    @Test func outputUnavailableExplainsRadioAsMacOutputText() {
        let l = statusLine(state: .outputUnavailable, isOn: true, nrStatus: .idle, nrOn: true, bypass: false,
                           latencyMs: 0, inputName: input, outputName: "", outputIsRadio: true)
        #expect(l == StatusLine(
            word: "Output not available",
            detail: "The Mac's sound output is set to the radio interface, whose outputs carry the radio's transmit audio. Choose another output in System Settings → Sound, or pin one here.",
            marker: .triangle, action: .chooseOutput))
    }

    @Test func iconFormsMatchStates() {
        // (state, NR on in the profile with a ready model, bypass, form)
        let table: [(EngineState, Bool, Bool, IconForm)] = [
            (.off, false, false, .off),
            (.off, true, false, .off),
            (.starting, true, false, .starting),
            (.running, true, false, .monitoringNROn),
            (.running, false, false, .monitoringNROff),
            (.running, true, true, .monitoringNROff),     // comparing: unfiltered audio
            (.waitingForInput, true, false, .attention),
            (.reconnecting(attempt: 1), true, false, .attention),
            (.outputUnavailable, true, false, .attention),
            (.permissionNeeded, false, false, .attention),
            (.failed(reason: "x"), false, false, .attention),
        ]
        for (state, nrOn, bypass, form) in table {
            #expect(iconForm(state: state, nrStatus: .ready(.standard), nrOn: nrOn, bypass: bypass) == form,
                    "\(state) \(nrOn) \(bypass)")
        }
    }

    @Test func noiseReductionOnlyFailureNeedsAttention() {
        let failed = NRStatus.failed(reason: "x", active: nil)
        #expect(iconForm(state: .running, nrStatus: failed, nrOn: true, bypass: false) == .attention)
        #expect(iconForm(state: .running, nrStatus: failed, nrOn: true, bypass: true) == .attention)
        // NR off in the profile: the failure is not heard.
        #expect(iconForm(state: .running, nrStatus: failed, nrOn: false, bypass: false) == .monitoringNROff)
        // The previous model still plays.
        #expect(iconForm(state: .running, nrStatus: .failed(reason: "x", active: .standard), nrOn: true,
                         bypass: false) == .monitoringNROn)
        // Still loading is not a failure.
        #expect(iconForm(state: .running, nrStatus: .loading(.standard), nrOn: true, bypass: false) == .monitoringNROff)
        #expect(iconForm(state: .starting, nrStatus: failed, nrOn: true, bypass: false) == .starting)
    }

    @Test func actionTitlesFollowTheDesign() {
        #expect(StatusAction.retry.title == "Try now")
        #expect(StatusAction.chooseOutput.title == "Choose output…")
        #expect(StatusAction.openPrivacySettings.title == "Open System Settings")
        #expect(StatusAction.showDetails.title == "Show details")
        #expect(StatusAction.hideDetailsTitle == "Hide details")
        #expect(StatusAction.chooseInput.title == "Choose an input…")
        #expect(StatusAction.retryNoiseReduction.title == "Try again")
        #expect(StatusAction.privacySettingsURL.absoluteString
                == "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
    }

    /// The badges carry knockout marks (Main.dc.html): a dash through the NR badge and a "!"
    /// in the warning triangle, cut out of the template so the menu bar shows through.
    @MainActor @Test func badgesHaveKnockoutMarks() throws {
        func alpha(_ form: IconForm, _ x: CGFloat, _ y: CGFloat) throws -> CGFloat {
            let scale: CGFloat = 8
            let side = Int(18 * scale)
            let rep = try #require(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            MenuBarIcon.image(for: form).draw(in: NSRect(x: 0, y: 0, width: side, height: side))
            NSGraphicsContext.restoreGraphicsState()
            // Bitmap pixels are addressed from the top left, as the SVG is.
            return try #require(rep.colorAt(x: Int(x * scale), y: Int(y * scale))).alphaComponent
        }
        // NR badge: the dash M13.4 14.6 H15.8 is clear, the badge around it is solid.
        #expect(try alpha(.monitoringNROn, 14.6, 14.6) == 0)
        #expect(try alpha(.monitoringNROn, 14.6, 16.6) > 0.9)
        #expect(try alpha(.monitoringNROn, 14.6, 12.6) > 0.9)
        // Warning badge: the stroke of the "!" (M14.6 12.7 V14.6) and its dot (15.8) are clear.
        #expect(try alpha(.attention, 14.6, 13.6) == 0)
        #expect(try alpha(.attention, 14.6, 15.85) == 0)
        #expect(try alpha(.attention, 12.6, 16.2) > 0.9)
    }

    @Test func nrIsActiveOnlyWithAnInstalledModel() {
        #expect(nrActive(nrStatus: .ready(.standard), nrOn: true))
        #expect(nrActive(nrStatus: .failed(reason: "x", active: .standard), nrOn: true))
        #expect(!nrActive(nrStatus: .ready(.standard), nrOn: false))
        #expect(!nrActive(nrStatus: .failed(reason: "x", active: nil), nrOn: true))
        #expect(!nrActive(nrStatus: .loading(.premium), nrOn: true))
        #expect(!nrActive(nrStatus: .idle, nrOn: true))
    }

    @MainActor @Test func iconsAreTemplateImagesThatDiffer() throws {
        var seen: [Data] = []
        for form in IconForm.allCases {
            let image = MenuBarIcon.image(for: form)
            #expect(image.isTemplate, "\(form)")
            #expect(image.size == NSSize(width: 18, height: 18), "\(form)")
            let data = try #require(image.tiffRepresentation)
            #expect(!seen.contains(data), "\(form) looks like another form")
            seen.append(data)
        }
    }

    /// Writes each form over light and dark menu-bar backgrounds when ICON_RENDER_DIR is set
    /// (pass TEST_RUNNER_ICON_RENDER_DIR to xcodebuild). For looking at, not asserting.
    @MainActor @Test func renderIconsForInspection() throws {
        guard let dir = ProcessInfo.processInfo.environment["ICON_RENDER_DIR"] else { return }
        let url = URL(fileURLWithPath: dir)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let backgrounds: [(String, NSColor, NSColor)] = [
            ("light", NSColor(srgbRed: 0xEC / 255, green: 0xEC / 255, blue: 0xEE / 255, alpha: 1), .black),
            ("dark", NSColor(srgbRed: 0x2A / 255, green: 0x2A / 255, blue: 0x2D / 255, alpha: 1), .white),
        ]
        for form in IconForm.allCases {
            let icon = MenuBarIcon.image(for: form)
            for (name, bg, fg) in backgrounds {
                for scale in [2, 8] {
                    let side = 18 * scale
                    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
                                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                    NSGraphicsContext.saveGraphicsState()
                    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                    let rect = NSRect(x: 0, y: 0, width: side, height: side)
                    bg.setFill()
                    rect.fill()
                    // Tint the template as the menu bar would: draw it in an offscreen image,
                    // colour it with sourceIn, then composite over the background.
                    let tinted = NSImage(size: rect.size, flipped: false) { r in
                        icon.draw(in: r)
                        fg.setFill()
                        r.fill(using: .sourceIn)
                        return true
                    }
                    tinted.draw(in: rect)
                    NSGraphicsContext.restoreGraphicsState()
                    let png = try #require(rep.representation(using: .png, properties: [:]))
                    try png.write(to: url.appending(path: "\(form)-\(name)-\(scale)x.png"))
                }
            }
        }
    }
}
