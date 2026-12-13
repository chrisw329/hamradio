// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import Testing
import RadioAudioIO

/// The worker's playback backlog rule: above 1024 frames it discards produced blocks until
/// the playback ring is back to the 512-frame pre-fill target.
@Suite struct PlaybackBacklogTests {
    @Test func keepsBlocksUpToTheLimit() {
        #expect(raio_playback_discard(0, 0) == 0)
        #expect(raio_playback_discard(768, 0) == 0)
        #expect(raio_playback_discard(1024, 0) == 0)
    }

    @Test func startsDiscardingAboveTheLimit() {
        #expect(raio_playback_discard(1025, 0) != 0)
        #expect(raio_playback_discard(4096, 0) != 0)
    }

    @Test func keepsDiscardingUntilBackAtThePrefill() {
        #expect(raio_playback_discard(1000, 1) != 0)
        #expect(raio_playback_discard(513, 1) != 0)
        #expect(raio_playback_discard(512, 1) == 0)
        #expect(raio_playback_discard(0, 1) == 0)
    }

    /// After a hiccup leaves 2048 frames queued, the worker re-centres near 512 instead of
    /// staying at the limit: one 256-frame block produced and one consumed per step.
    @Test func reCentresAfterABacklog() {
        var fill: Int32 = 2048
        var discarding: Int32 = 0
        var discarded = 0
        for _ in 0..<20 {
            discarding = raio_playback_discard(fill, discarding)
            if discarding != 0 { discarded += 1 } else { fill += 256 }
            fill -= 256
        }
        #expect(discarded == 6)
        #expect(fill == 512)
    }
}
