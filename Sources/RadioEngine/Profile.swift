// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import RadioDSP

public struct Profile: Codable, Equatable, Sendable {
    public var name: String
    public var bandpassOn: Bool
    public var bandpassLowHz: Float
    public var bandpassHighHz: Float
    public var notchOn: Bool
    public var notchHz: Float
    public var crashLimiterOn: Bool
    public var nrOn: Bool
    public var nrStrength: Float

    public init(name: String, bandpassOn: Bool, bandpassLowHz: Float, bandpassHighHz: Float,
                notchOn: Bool = false, notchHz: Float = 1000, crashLimiterOn: Bool,
                nrOn: Bool, nrStrength: Float = 38) {
        self.name = name
        self.bandpassOn = bandpassOn
        self.bandpassLowHz = bandpassLowHz
        self.bandpassHighHz = bandpassHighHz
        self.notchOn = notchOn
        self.notchHz = notchHz
        self.crashLimiterOn = crashLimiterOn
        self.nrOn = nrOn
        self.nrStrength = nrStrength
    }

    public static let builtIn: [Profile] = [
        Profile(name: "Voice", bandpassOn: true, bandpassLowHz: 300, bandpassHighHz: 2700,
                crashLimiterOn: true, nrOn: true, nrStrength: 38),
        Profile(name: "CW", bandpassOn: true, bandpassLowHz: 500, bandpassHighHz: 900,
                crashLimiterOn: true, nrOn: false),
        Profile(name: "AM", bandpassOn: true, bandpassLowHz: 150, bandpassHighHz: 3500,
                crashLimiterOn: true, nrOn: false),
        Profile(name: "Raw", bandpassOn: false, bandpassLowHz: 300, bandpassHighHz: 2700,
                crashLimiterOn: false, nrOn: false),
    ]

    public func params(inputGainDb: Float, outputGainDb: Float, compare: Bool) -> rdsp_params {
        var p = rdsp_params_default()
        p.input_gain_db = inputGainDb
        p.crash_limiter_on = crashLimiterOn ? 1 : 0
        p.bandpass_on = bandpassOn ? 1 : 0
        p.bandpass_low_hz = bandpassLowHz
        p.bandpass_high_hz = bandpassHighHz
        p.notch_on = notchOn ? 1 : 0
        p.notch_hz = notchHz
        p.nr_on = nrOn ? 1 : 0
        p.nr_strength = nrStrength
        p.output_gain_db = outputGainDb
        p.compare = compare ? 1 : 0
        return p
    }
}
