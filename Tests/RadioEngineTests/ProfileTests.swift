// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
import RadioDSP
@testable import RadioEngine

struct ProfileTests {
    @Test func builtInNames() {
        #expect(Profile.builtIn.map(\.name) == ["Voice", "CW", "AM", "Raw"])
    }

    @Test func voiceValues() {
        let p = Profile.builtIn[0]
        #expect(p.bandpassOn)
        #expect(p.bandpassLowHz == 300)
        #expect(p.bandpassHighHz == 2700)
        #expect(p.nrOn)
        #expect(p.nrStrength == 38)
        #expect(p.crashLimiterOn)
        #expect(!p.notchOn)
        #expect(p.notchHz == 1000)
    }

    @Test func cwValues() {
        let p = Profile.builtIn[1]
        #expect(p.bandpassLowHz == 500)
        #expect(p.bandpassHighHz == 900)
        #expect(!p.nrOn)
        #expect(p.crashLimiterOn)
    }

    @Test func rawTurnsEverythingOff() {
        let r = Profile.builtIn[3].params(inputGainDb: 3, outputGainDb: -2, compare: true)
        #expect(r.bandpass_on == 0)
        #expect(r.notch_on == 0)
        #expect(r.crash_limiter_on == 0)
        #expect(r.nr_on == 0)
        #expect(r.input_gain_db == 3)
        #expect(r.output_gain_db == -2)
        #expect(r.compare == 1)
    }

    @Test func roundTripsThroughJSON() throws {
        let data = try JSONEncoder().encode(Profile.builtIn)
        let back = try JSONDecoder().decode([Profile].self, from: data)
        #expect(back == Profile.builtIn)
    }
}
