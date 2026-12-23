import AppKit
import HaloUI
import SwiftUI
import Testing

@testable import Halo

/// Throwaway: opens the palette while the main thread is held at different moments, and counts how often its field
/// never gets the keyboard.
@Suite(.serialized) @MainActor struct ZzPaletteProbe {
    /// Keeps the main thread busy.
    private func hold(_ milliseconds: Int) { usleep(UInt32(milliseconds) * 1000) }

    @Test func theFieldGetsTheKeyboard() async throws {
        let model = LibraryWindowModel(
            store: nil, registry: LibraryFixtures.registry, defaults: LibraryTestStore.defaults())
        model.state = LibraryFixtures.state()
        let controller = MainWindowController(model: model)
        defer { controller.window.close() }
        controller.window.setFrameAutosaveName("")
        controller.show()
        try await Task.sleep(for: .milliseconds(500))
        let window = controller.window
        var lost = 0
        var tries = 0
        for stall in [0, 60, 250, 700] {
            for delay in [0, 4, 16, 40, 90, 160] {
                for navigates in [false, true] {
                    tries += 1
                    if navigates {
                        model.state.destination = .section(model.state.destination == .section(.home) ? .dictations : .home)
                    }
                    if !navigates, let list = collectionTable(in: window) { window.makeFirstResponder(list) }
                    controller.showCommandPalette(nil)
                    if stall > 0 {
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(delay))
                            hold(stall)
                        }
                    }
                    let start = ContinuousClock.now
                    while !overlayFieldIsEditing(window), ContinuousClock.now - start < .milliseconds(1500 + stall) {
                        try await Task.sleep(for: .milliseconds(10))
                    }
                    if !overlayFieldIsEditing(window) {
                        lost += 1
                        print("PROBE LOST stall=\(stall) delay=\(delay) navigates=\(navigates) \(responderReport(window))")
                    }
                    model.state.overlay = nil
                    try await Task.sleep(for: .milliseconds(250))
                }
            }
        }
        print("PROBE lost \(lost) of \(tries)")
        #expect(lost == 0)
    }
}
