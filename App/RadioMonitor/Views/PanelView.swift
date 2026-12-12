import SwiftUI

/// The menu-bar panel (docs/design/Panel.dc.html): header and status, profile and filters,
/// then volume, output and the footer. Views talk only to `AppModel`.
struct PanelView: View {
    let model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(model: model)
                .padding(EdgeInsets(top: 14, leading: 16, bottom: 12, trailing: 16))
            Divider()
            VStack(alignment: .leading, spacing: 14) {
                ProfilePicker(model: model)
                NoiseReductionSection(model: model)
                BandPassSection(model: model)
                FilterCards(model: model)
                CompareButton(model: model)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            Divider()
            VStack(spacing: 12) {
                VolumeRow(model: model)
                OutputPicker(model: model)
                PanelFooter()
            }
            .padding(EdgeInsets(top: 12, leading: 16, bottom: 14, trailing: 16))
        }
        .frame(width: PanelStyle.width)
        .tint(PanelStyle.accent)
        // Meters every 100 ms, only while the panel is on screen: the task ends when it closes.
        .task {
            while !Task.isCancelled {
                if model.isOn { model.refreshMeters() }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        .onAppear { model.refreshDevices() }
        .onChange(of: model.state) { model.refreshDevices() }
        // A release the panel never saw (it closed mid-hold) must not leave the audio unfiltered.
        .onDisappear { model.endHoldToCompare() }
    }
}
