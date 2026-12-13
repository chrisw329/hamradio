// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import SwiftUI

/// Title and on/off switch, the status line with its marker, the meters, and where the person
/// can act, the state's message and its one button (Panel.dc.html, PanelStates.dc.html).
struct PanelHeader: View {
    let model: AppModel
    @Environment(\.openSettings) private var openSettings
    @State private var showingDetails = false

    var body: some View {
        let line = model.statusLine
        let isOn = model.isOn
        // Monitoring puts its detail on the status row; every other state explains itself below.
        let inline = line.marker == .filledCircle
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Radio Monitor")
                    .font(.system(size: 15, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Toggle("Monitoring", isOn: Binding(get: { isOn }, set: { model.setOn($0) }))
                    .toggleStyle(.switch)
                    .labelsHidden()
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                StatusMarkerView(marker: line.marker)
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                Text(line.word).fontWeight(.semibold)
                if inline {
                    Text(line.detail)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(.system(size: 13))
            .accessibilityElement(children: .combine)
            MetersView(input: isOn ? meterFraction(peak: model.levels.input) : 0,
                       output: isOn ? meterFraction(peak: model.levels.output) : 0)
            if isOn && model.inputVolumeLow {
                InputVolumeWarning(model: model)
            }
            if !inline {
                Text(line.detail)
                    .font(.system(size: 13))
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                if let help = line.help {
                    Text(help)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let action = line.action {
                    HStack(spacing: 8) {
                        Button { perform(action) } label: {
                            Text(title(of: action)).fontWeight(.semibold).frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        if let second = line.secondAction {
                            Button { perform(second) } label: {
                                Text(title(of: second)).frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    .controlSize(.large)
                }
                if showingDetails, let details = line.details {
                    Text(details)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .onChange(of: line.details) { showingDetails = false }
    }

    private func title(of action: StatusAction) -> String {
        action == .showDetails && showingDetails ? StatusAction.hideDetailsTitle : action.title
    }

    private func perform(_ action: StatusAction) {
        switch action {
        case .openPrivacySettings:
            NSWorkspace.shared.open(StatusAction.privacySettingsURL)
        case .chooseInput, .chooseOutput:
            model.settingsTab = .devices
            openSettings()
            NSApp.activate()
        case .retry:
            model.retry()
        case .retryNoiseReduction:
            model.retryNoiseReduction()
        case .showDetails:
            showingDetails.toggle()
        }
    }
}

/// Square = off, dashed ring = starting, filled circle = monitoring, triangle = needs
/// attention (README.md; shapes from PanelStates.dc.html, 12 x 12).
struct StatusMarkerView: View {
    let marker: StatusMarker

    var body: some View {
        Canvas { context, _ in
            switch marker {
            case .square:
                context.fill(Path(roundedRect: CGRect(x: 2, y: 2, width: 8, height: 8), cornerRadius: 1),
                             with: .color(PanelStyle.offGrey))
            case .dashedRing:
                context.stroke(Path(ellipseIn: CGRect(x: 2, y: 2, width: 8, height: 8)),
                               with: .color(PanelStyle.ringGrey),
                               style: StrokeStyle(lineWidth: 1.6, dash: [2, 1.6]))
            case .filledCircle:
                context.fill(Path(ellipseIn: CGRect(x: 1.5, y: 1.5, width: 9, height: 9)),
                             with: .color(PanelStyle.good))
            case .triangle:
                var p = Path()
                p.move(to: CGPoint(x: 6, y: 0.8))
                p.addLine(to: CGPoint(x: 11.4, y: 10.8))
                p.addLine(to: CGPoint(x: 0.6, y: 10.8))
                p.closeSubpath()
                context.fill(p, with: .color(PanelStyle.attention))
            }
        }
        .frame(width: 12, height: 12)
        .accessibilityHidden(true)
    }
}

/// The input volume is at or below 5%: the panel says so and offers the fix, instead of showing
/// "Monitoring" over silence.
struct InputVolumeWarning: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                StatusMarkerView(marker: .triangle)
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                Text("Radio interface volume is turned down")
                    .font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 0)
                Button("Set to 60%") { model.fixInputVolume() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
            .accessibilityElement(children: .contain)
            Text("macOS has the input volume of the radio interface turned all the way down (or nearly), so you will hear nothing. " + noAudioHelp)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .background(PanelStyle.attention.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
    }
}
