import AppKit
import HaloCore
import SwiftUI
import Testing

@testable import HaloUI

/// The consent sheet (add-always-on D10, task 5.3): the versioned text, the detector line, and keys that never
/// start recording by accident.
@MainActor @Suite struct AlwaysOnConsentSheetTests {
    @Test func anInstalledDetectorAddsNoLine() {
        let state = AlwaysOnConsentState(text: AlwaysOnConsentText(), detector: .installed)
        #expect(state.detectorLine == nil)
        #expect(state.canAccept)
        #expect(state.progress == nil)
    }

    @Test func aMissingDetectorSaysWhatDownloadsAndFromWhere() {
        let missing = AlwaysOnConsentState(text: AlwaysOnConsentText(), detector: .missing)
        #expect(missing.detectorLine == "Downloads the voice detector (1 MB) from huggingface.co.")
        #expect(missing.canAccept)
        let failed = AlwaysOnConsentState(text: AlwaysOnConsentText(), detector: .failed)
        #expect(failed.detectorLine == "The voice detector didn't download. Turn On tries again.")
        #expect(failed.canAccept)
    }

    @Test func turnOnWaitsForTheDownloadAndCannotRunOffline() {
        let downloading = AlwaysOnConsentState(text: AlwaysOnConsentText(), detector: .downloading(fraction: 0.4))
        #expect(!downloading.canAccept)
        #expect(downloading.progress == 0.4)
        #expect(downloading.detectorLine == "Downloading the voice detector…")
        let offline = AlwaysOnConsentState(text: AlwaysOnConsentText(), detector: .offline)
        #expect(!offline.canAccept)
        #expect(offline.detectorLine == ModelDownloadCopy.offlineLine)
    }

    /// Escape cancels; Return does nothing, so a stray key never turns Always-on on.
    @Test func escapeCancelsAndReturnDoesNothing() throws {
        var cancels = 0
        var accepts = 0
        let sheet = AlwaysOnConsentSheet(
            state: AlwaysOnConsentState(text: AlwaysOnConsentText(), detector: .installed),
            cancel: { cancels += 1 }, accept: { accepts += 1 })
        let hosting = NSHostingView(rootView: sheet)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 480), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        let returnKey = try #require(Self.key("\r", code: 36, in: window))
        _ = window.performKeyEquivalent(with: returnKey)
        #expect(accepts == 0)
        let escape = try #require(Self.key("\u{1b}", code: 53, in: window))
        _ = window.performKeyEquivalent(with: escape)
        #expect(cancels == 1)
        #expect(accepts == 0)
    }

    static func key(_ characters: String, code: UInt16, in window: NSWindow) -> NSEvent? {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
            keyCode: code)
    }
}
