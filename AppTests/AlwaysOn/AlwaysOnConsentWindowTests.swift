import AppKit
import HaloCore
import HaloUI
import Testing

@testable import Halo

/// The consent sheet's window (add-always-on D7, D10, task 5.3): nothing but its button turns Always-on on.
@MainActor @Suite struct AlwaysOnConsentWindowTests {
    @MainActor private final class Rig {
        let controller = AlwaysOnConsentWindowController()
        var detector = AlwaysOnConsentState.Detector.installed
        private(set) var accepted = 0
        private(set) var downloads = 0
        private var held: CheckedContinuation<Bool, Never>?

        func show() {
            controller.show(
                text: AlwaysOnConsentText(), detector: { self.detector },
                download: {
                    self.downloads += 1
                    return await withCheckedContinuation { self.held = $0 }
                }, accepted: { self.accepted += 1 })
        }

        var isDownloading: Bool { held != nil }

        func finishDownload(_ ready: Bool) {
            if ready { detector = .installed }
            held?.resume(returning: ready)
            held = nil
        }

        /// The model the sheet draws.
        func model() -> AlwaysOnConsentModel { controller.model! }

        func press(_ characters: String, code: UInt16) throws {
            let window = try #require(controller.window)
            window.contentView?.layoutSubtreeIfNeeded()
            let event = try #require(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, characters: characters,
                    charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
            _ = window.performKeyEquivalent(with: event)
        }
    }

    @Test func returnDoesNothingAndEscapeCloses() async throws {
        let rig = Rig()
        rig.show()
        try rig.press("\r", code: 36)
        #expect(rig.controller.window != nil)
        try rig.press("\u{1b}", code: 53)
        #expect(await eventually { rig.controller.window == nil })
        #expect(rig.accepted == 0)
    }

    @Test func turnOnAgreesOnceAndClosesTheWindow() {
        let rig = Rig()
        rig.show()
        let window = rig.controller.window
        rig.show()
        #expect(rig.controller.window === window, "A second ask opened a second sheet")
        rig.model().accept()
        #expect(rig.accepted == 1)
        #expect(rig.controller.window == nil)
        #expect(rig.downloads == 0)
    }

    @Test func aMissingDetectorDownloadsFirst() async {
        let rig = Rig()
        rig.detector = .missing
        rig.show()
        let model = rig.model()
        model.accept()
        #expect(await eventually { rig.isDownloading })
        #expect(model.state.detector == .downloading(fraction: nil))
        #expect(rig.accepted == 0)
        rig.detector = .downloading(fraction: 0.5)
        #expect(model.state.detector == .downloading(fraction: 0.5))
        model.accept()
        #expect(rig.downloads == 1, "A second press started a second download")
        rig.finishDownload(true)
        #expect(await eventually { rig.accepted == 1 })
        #expect(rig.controller.window == nil)
    }

    @Test func aFailedDownloadCanBeTriedAgain() async {
        let rig = Rig()
        rig.detector = .missing
        rig.show()
        let model = rig.model()
        model.accept()
        #expect(await eventually { rig.isDownloading })
        rig.finishDownload(false)
        #expect(await eventually { model.state.detector == .failed })
        #expect(rig.accepted == 0)
        model.accept()
        #expect(await eventually { rig.isDownloading })
        rig.finishDownload(true)
        #expect(await eventually { rig.accepted == 1 })
    }

    /// Closed with the red button while the voice detector downloads: the download that ends later turns nothing on.
    @Test func closingDuringTheDownloadNeverTurnsAnythingOn() async {
        let rig = Rig()
        rig.detector = .missing
        rig.show()
        rig.model().accept()
        #expect(await eventually { rig.isDownloading })
        rig.controller.window?.performClose(nil)
        rig.controller.window?.close()
        #expect(rig.controller.window == nil)
        rig.finishDownload(true)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(rig.accepted == 0)
    }

    @Test func offlineItCannotBeTurnedOn() {
        let rig = Rig()
        rig.detector = .offline
        rig.show()
        let model = rig.model()
        model.accept()
        #expect(rig.downloads == 0)
        #expect(rig.accepted == 0)
        #expect(!model.state.canAccept)
        rig.controller.window?.close()
    }
}
