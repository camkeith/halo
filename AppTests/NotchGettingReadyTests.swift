import Foundation
import HaloUI
import Testing

@testable import Halo

/// Writing says why after a macOS update, on the notch (add-model-self-test D16, D19).
@Suite @MainActor struct NotchGettingReadyTests {
    @MainActor final class Engine {
        var recompiling = true
    }

    private func write(_ rig: NotchRig) {
        let session = UUID()
        rig.update { $0.state = .listening(.pushToTalk, sessionID: session) }
        rig.update { $0.state = .finalizing(sessionID: session) }
    }

    @Test func slowWritingSaysWhyAndAnnouncesItOnce() throws {
        let rig = NotchRig(gettingReady: { true })
        write(rig)
        #expect(rig.canvas.commits.last?.content.accessibilityValue == "Writing")
        rig.host.writingIsSlow()
        #expect(
            rig.canvas.commits.last?.content.accessibilityValue == "Writing, getting ready after the macOS update")
        #expect(rig.announcements.texts == ["Getting ready after the macOS update"])

        // The words end with that dictation.
        rig.update { $0.state = .inserted(.verified, appName: "Notes") }
        #expect(rig.canvas.commits.last?.content.accessibilityValue != "Writing, getting ready after the macOS update")
    }

    @Test func nothingIsSaidOnceTheEngineIsReady() {
        let engine = Engine()
        let rig = NotchRig(gettingReady: { engine.recompiling })
        write(rig)
        engine.recompiling = false
        rig.host.writingIsSlow()
        #expect(rig.canvas.commits.last?.content.accessibilityValue == "Writing")
        #expect(rig.announcements.texts.isEmpty)
    }

    /// The bar is the surface: it says the words, so the notch renderer stays quiet.
    @Test func theBarAnnouncesWhenItIsTheSurface() {
        let rig = NotchRig(gettingReady: { true })
        rig.update { $0.surface = .floatingBar }
        write(rig)
        rig.host.writingIsSlow()
        #expect(rig.announcements.texts.isEmpty)
    }

    /// A voice command, also when Control joined late: the word replaces the destination and the timer
    /// (add-voice-commands D14).
    @Test func aCommandIsNamedOnTheNotch() {
        let rig = NotchRig(gettingReady: { false })
        let session = UUID()
        rig.update { $0.state = .listening(.pushToTalk, sessionID: session) }
        #expect(rig.canvas.commits.last?.content.trailing != .text("Command"))
        rig.update { $0.isCommand = true }
        #expect(rig.canvas.commits.last?.content.trailing == .text("Command"))
        #expect(rig.canvas.commits.last?.content.accessibilityValue == "Listening for a command")
        rig.update { $0.state = .finalizing(sessionID: session) }
        #expect(rig.canvas.commits.last?.content.trailing == .text("Command"))
        #expect(rig.canvas.commits.last?.content.accessibilityValue == "Recognizing your command")
        rig.update {
            $0.state = .idle
            $0.isCommand = false
        }
        #expect(rig.canvas.commits.last?.content.trailing == nil)
    }
}
