// Copyright (C) 2026 the Radio Monitor authors.
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import SwiftUI

extension View {
    /// Calls `action` with whether the hosting window is on screen, when the view joins a
    /// window and whenever the window's occlusion state changes (it is ordered in or out).
    func onWindowVisibilityChange(_ action: @escaping @MainActor (Bool) -> Void) -> some View {
        background(WindowVisibilityReader(action: action).frame(width: 0, height: 0).accessibilityHidden(true))
    }
}

private struct WindowVisibilityReader: NSViewRepresentable {
    let action: @MainActor (Bool) -> Void

    func makeNSView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.action = action
        return view
    }

    func updateNSView(_ view: ReaderView, context: Context) {
        view.action = action
    }

    final class ReaderView: NSView {
        var action: (@MainActor (Bool) -> Void)?
        /// Removed when the view leaves its window (which happens before it is released).
        private var observer: NSObjectProtocol?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            guard let window else {
                action?(false)
                return
            }
            observer = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.report() }
            }
            report()
        }

        private func report() {
            guard let window else { return }
            action?(window.occlusionState.contains(.visible))
        }
    }
}
