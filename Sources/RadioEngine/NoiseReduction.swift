// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import RadioDSP
import RadioNNR

/// The neural noise-reduction models the app offers.
public enum NRModel: String, Codable, Sendable, CaseIterable {
    case standard, premium

    public static let defaultModel = NRModel.standard

    public var displayName: String {
        switch self {
        case .standard: "NNR Standard"
        case .premium: "NNR Premium"
        }
    }

    /// Premium is offered but labelled experimental (owner decision 2026-12-11).
    public var isExperimental: Bool { self == .premium }

    /// The NNR model slot (`RDSP_NNR_STANDARD` / `RDSP_NNR_PREMIUM`).
    public var slot: Int32 {
        switch self {
        case .standard: RDSP_NNR_STANDARD
        case .premium: RDSP_NNR_PREMIUM
        }
    }
}

/// Where the engine's noise reduction stands. Audio flows whatever the status: the chain
/// treats noise reduction without an engine as off.
public enum NRStatus: Equatable, Sendable {
    /// Before the first `start()`: nothing has been asked for yet.
    case idle
    case loading(NRModel), ready(NRModel)
    /// The latest creation failed. `active` is the model whose engine is still installed and
    /// audible (the previous one, after a failed model change), or nil if none.
    case failed(reason: String, active: NRModel?)
}

/// A malloc'd noise-reduction engine handed between threads. Whoever holds it owns it until
/// it is offered to a chain or freed.
struct EngineBox: @unchecked Sendable {
    let pointer: UnsafeMutablePointer<rdsp_nr_engine>

    init(_ pointer: UnsafeMutablePointer<rdsp_nr_engine>) { self.pointer = pointer }

    /// Never on the worker, and not on the main actor either: NNR's destroy takes a
    /// process-wide lock that a creation may hold for tens of milliseconds.
    func free() { rdsp_nr_engine_free(pointer) }
}

/// Creates noise-reduction engines. Slow, so the engine calls it on its own serial queue.
protocol NREngineFactory: Sendable {
    func make(_ model: NRModel) -> EngineBox?
}

/// The real factory: WDSP's NNR.
struct NNRFactory: NREngineFactory {
    func make(_ model: NRModel) -> EngineBox? {
        rdsp_nnr_create(model.slot).map(EngineBox.init)
    }
}
