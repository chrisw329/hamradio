// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit

/// When `AppModel` writes its settings. Tests and previews save at once; the app waits for a
/// quiet moment, so dragging a slider is not a UserDefaults write per tick.
@MainActor
protocol SaveScheduling: AnyObject {
    /// Runs `work` later. A call while one is waiting replaces it, so only the latest runs.
    func schedule(_ work: @escaping @MainActor () -> Void)
    /// Runs the waiting work now, if any.
    func flush()
}

/// Saves at once: nothing ever waits.
@MainActor
final class ImmediateSave: SaveScheduling {
    init() {}
    func schedule(_ work: @escaping @MainActor () -> Void) { work() }
    func flush() {}
}

/// Runs the latest work once `delay` has passed with no new call, and at once when the app is
/// about to quit (`NSApplication.willTerminateNotification`), so no change is lost.
@MainActor
final class DebouncedSave: SaveScheduling {
    private let delay: Duration
    private var pending: (@MainActor () -> Void)?
    private var timer: Task<Void, Never>?
    private var terminateObserver: NSObjectProtocol?
    private let notificationCenter: NotificationCenter

    /// `notificationCenter` is where the quit notice arrives; tests pass their own.
    init(delay: Duration, notificationCenter: NotificationCenter = .default) {
        self.delay = delay
        self.notificationCenter = notificationCenter
        // Posted on the main thread; with no queue the block runs right there, before the app goes.
        terminateObserver = notificationCenter.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.flush() }
        }
    }

    isolated deinit {
        timer?.cancel()
        if let terminateObserver { notificationCenter.removeObserver(terminateObserver) }
    }

    func schedule(_ work: @escaping @MainActor () -> Void) {
        pending = work
        timer?.cancel()
        let delay = delay
        timer = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    func flush() {
        timer?.cancel()
        timer = nil
        let work = pending
        pending = nil
        work?()
    }
}
