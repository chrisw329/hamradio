// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import RadioAudioIO
import RadioDSP

/// The live audio path as the engine sees it. `CoreAudioIO` is the real one; tests use a fake.
/// All members are called from the engine's main actor.
protocol AudioIO: AnyObject {
    /// A full restart on the two devices. Returns 0, `RAIO_ERR_RATE` (-1), `RAIO_ERR_HUNG` (-2:
    /// an earlier stop gave up on a hung worker; nothing can start again) or an OSStatus.
    func start(inputID: UInt32, outputID: UInt32) -> Int32
    func stop()
    func stopInput()
    /// Successful input callbacks so far; only ever grows.
    var inputCallbackCount: UInt64 { get }
    /// Output render callbacks so far (silent ones included); only ever grows.
    var outputCallbackCount: UInt64 { get }
    /// Blocks the worker has run through the filter chain so far; only ever grows.
    var blocksProcessed: UInt64 { get }
    func setParams(_ p: rdsp_params)
    /// Peaks since the previous call.
    func levels() -> (input: Float, output: Float)
    /// Leaves `blockMaxUs` and `blockMeanUs` at 0 (see `takeBlockTimes`); reads nothing destructively.
    func stats() -> EngineStats
    /// The worker's longest and mean time in the filter chain per block since the previous call,
    /// in microseconds (0 when no block ran). Reads and resets.
    func takeBlockTimes() -> (maxUs: Int, meanUs: Int)
    /// True once a stop gave up on a hung worker; nothing can start again.
    var isPoisoned: Bool { get }
    /// Hands `e` to the chain, which owns it from now on (only ever offer freshly created
    /// engines). Returns an engine the offer displaced, never installed, for the caller to free.
    func offerNREngine(_ e: EngineBox) -> EngineBox?
    /// An engine the worker has swapped out, for the caller to free; nil if none.
    func takeRetiredNREngine() -> EngineBox?
}

public protocol PermissionProviding: Sendable { func request() async -> Bool }

public struct EngineStats: Equatable, Sendable {
    public var captureFill: Int, playbackFill: Int
    public var overruns: UInt64, underruns: UInt64
    public var latencyMs: Int
    /// The worker's time in the filter chain per block, in microseconds: the longest block and
    /// the mean (0 when no block ran), since the previous `Engine.stats()` call.
    public var blockMaxUs: Int, blockMeanUs: Int

    public init(captureFill: Int, playbackFill: Int, overruns: UInt64, underruns: UInt64, latencyMs: Int,
                blockMaxUs: Int = 0, blockMeanUs: Int = 0) {
        self.captureFill = captureFill
        self.playbackFill = playbackFill
        self.overruns = overruns
        self.underruns = underruns
        self.latencyMs = latencyMs
        self.blockMaxUs = blockMaxUs
        self.blockMeanUs = blockMeanUs
    }
}

/// Wraps `radio_audio_io.c`. Owns the two rings and the filter chain for its whole lifetime,
/// so filter settings and the chain's state survive restarts. Not thread-safe: the engine
/// calls it from the main actor only; the C side runs its own callbacks and worker thread.
final class CoreAudioIO: AudioIO {
    private static let ringFrames: Int32 = 8192   // well above the 2048/1024-frame backlog limits plus a large callback

    private let capture: OpaquePointer
    private let playback: OpaquePointer
    private let chain: OpaquePointer
    private let io: OpaquePointer

    init() {
        guard let capture = rdsp_ring_create(Self.ringFrames),
              let playback = rdsp_ring_create(Self.ringFrames),
              let chain = rdsp_chain_create(),
              let io = raio_create(capture, playback, chain)
        else { fatalError("CoreAudioIO: out of memory") }
        self.capture = capture
        self.playback = playback
        self.chain = chain
        self.io = io
    }

    deinit {
        raio_stop(io)
        // A worker hung inside the chain may still touch the io, the chain and both rings:
        // leak them all rather than free memory under it.
        guard raio_is_poisoned(io) == 0 else { return }
        raio_destroy(io)
        rdsp_chain_destroy(chain)
        rdsp_ring_destroy(capture)
        rdsp_ring_destroy(playback)
    }

    func start(inputID: UInt32, outputID: UInt32) -> Int32 {
        raio_start(io, inputID, outputID)
    }

    func stop() { raio_stop(io) }
    func stopInput() { raio_stop_input(io) }
    var inputCallbackCount: UInt64 { UInt64(raio_input_callback_count(io)) }
    var outputCallbackCount: UInt64 { UInt64(raio_output_callback_count(io)) }
    var blocksProcessed: UInt64 { UInt64(raio_blocks_processed(io)) }

    func setParams(_ p: rdsp_params) {
        var p = p
        rdsp_chain_set_params(chain, &p)
    }

    func levels() -> (input: Float, output: Float) {
        (raio_input_peak(io), raio_output_peak(io))
    }

    var isPoisoned: Bool { raio_is_poisoned(io) != 0 }

    func offerNREngine(_ e: EngineBox) -> EngineBox? {
        rdsp_chain_offer_nr_engine(chain, e.pointer).map(EngineBox.init)
    }

    func takeRetiredNREngine() -> EngineBox? {
        rdsp_chain_take_retired_nr_engine(chain).map(EngineBox.init)
    }

    func stats() -> EngineStats {
        let captureFill = Int(rdsp_ring_fill(capture))
        let playbackFill = Int(rdsp_ring_fill(playback))
        let frames = captureFill + playbackFill + Int(rdsp_chain_latency_frames(chain))
            + Int(raio_device_latency_frames(io))
        return EngineStats(captureFill: captureFill, playbackFill: playbackFill,
                           overruns: UInt64(raio_capture_overruns(io)),
                           underruns: UInt64(raio_playback_underruns(io)),
                           latencyMs: Int((Double(frames) * 1000 / Double(RDSP_RATE)).rounded()))
    }

    func takeBlockTimes() -> (maxUs: Int, meanUs: Int) {
        var maxUs: Int32 = 0, meanUs: Int32 = 0
        raio_block_time_us(io, &maxUs, &meanUs)
        return (Int(maxUs), Int(meanUs))
    }
}
