import AppKit
import HaloUI
import SwiftUI
import Testing

@testable import Halo

/// Throwaway: opens the palette while the main thread is held, then presses Escape every 100 ms and counts the presses.
@Suite(.serialized) @MainActor struct ZzPaletteProbe {
    private func hold(_ milliseconds: Int) { usleep(UInt32(milliseconds) * 1000) }

    @Test func escapeClosesIt() async throws {
        let model = LibraryWindowModel(
            store: nil, registry: LibraryFixtures.registry, defaults: LibraryTestStore.defaults())
        model.state = LibraryFixtures.state()
        let controller = MainWindowController(model: model)
        defer { controller.window.close() }
        controller.window.setFrameAutosaveName("")
        controller.show()
        try await Task.sleep(for: .milliseconds(500))
        let window = controller.window
        for wait in [0, 200] {
            for stall in [0, 250] {
                for delay in [4, 40, 90] {
                    for navigates in [false, true] {
                        if navigates {
                            model.state.destination = .section(
                                model.state.destination == .section(.home) ? .dictations : .home)
                        } else if let list = collectionTable(in: window) {
                            window.makeFirstResponder(list)
                        }
                        controller.showCommandPalette(nil)
                        if stall > 0 {
                            Task { @MainActor in
                                try? await Task.sleep(for: .milliseconds(delay))
                                hold(stall)
                            }
                        }
                        let start = ContinuousClock.now
                        while !overlayFieldIsEditing(window), ContinuousClock.now - start < .milliseconds(2000) {
                            try await Task.sleep(for: .milliseconds(10))
                        }
                        let editing = overlayFieldIsEditing(window)
                        let took = ContinuousClock.now - start
                        try await Task.sleep(for: .milliseconds(wait))
                        var presses = 0
                        while editing, model.state.overlay != nil, presses < 20 {
                            presses += 1
                            window.sendEvent(Key.escape.event(in: window))
                            try await Task.sleep(for: .milliseconds(100))
                        }
                        let result = !editing ? "NOKEYBOARD" : model.state.overlay == nil ? "closed" : "DEAD"
                        print(
                            "PROBE2 \(result) presses=\(presses) wait=\(wait) stall=\(stall) delay=\(delay) navigates=\(navigates) editingAfter=\(took / .milliseconds(1)) \(responderReport(window))"
                        )
                        model.state.overlay = nil
                        try await Task.sleep(for: .milliseconds(250))
                    }
                }
            }
        }
    }
}
