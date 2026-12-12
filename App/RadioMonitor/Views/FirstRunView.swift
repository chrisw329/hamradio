import SwiftUI

/// "Let Radio Monitor hear your radio": shown in the panel the first time monitoring is turned
/// on, before macOS asks for microphone access (FirstRun.dc.html, "1 · Before macOS asks").
struct FirstRunView: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: "antenna.radiowaves.left.and.right")
                .font(.system(size: 30, weight: .regular))
                .foregroundStyle(.primary)
                .accessibilityHidden(true)
            Text("Let Radio Monitor hear your radio")
                .font(.system(size: 17, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            Text("Your radio’s audio arrives through the Digirig as a sound input, so macOS will ask to allow “microphone” access. Radio Monitor only listens to the radio interface you choose and plays it on this Mac. Nothing is recorded or sent anywhere.")
                .font(.system(size: 13))
                .lineSpacing(3)
                .foregroundStyle(Color(red: 0x3A / 255, green: 0x3A / 255, blue: 0x3C / 255))
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Spacer()
                Button("Not now") { model.declineFirstRun() }
                    .controlSize(.large)
                    .keyboardShortcut(.cancelAction)
                Button("Continue") { model.continueFirstRun() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 4)
        }
        .padding(20)
        .frame(width: PanelStyle.width, alignment: .leading)
    }
}
