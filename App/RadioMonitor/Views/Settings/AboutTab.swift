// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// Name, version and credits.
struct AboutTab: View {
    var body: some View {
        SettingsPage {
            VStack(alignment: .leading, spacing: 8) {
                Text("Radio Monitor").font(.system(size: 17, weight: .bold))
                Text("Version \(Self.version)").foregroundStyle(.secondary)
                Text("Neural noise reduction from WDSP by Warren Pratt, NR0V (GPL-2.0-or-later), with the macOS port from AetherSDR.")
                Text("Fast Fourier transforms from FFTW by Matteo Frigo and Steven G. Johnson (GPL-2.0-or-later).")
                Text("Radio Monitor is free software under the GNU General Public License v3 or later.")
            }
            .fixedSize(horizontal: false, vertical: true)
            .lineSpacing(2)
        }
    }

    /// "1.0 (1)": the bundle's version and build number.
    static var version: String { versionText(Bundle.main.infoDictionary) }
}

func versionText(_ info: [String: Any]?) -> String {
    let short = info?["CFBundleShortVersionString"] as? String ?? "?"
    let build = info?["CFBundleVersion"] as? String
    return build.map { "\(short) (\($0))" } ?? short
}
