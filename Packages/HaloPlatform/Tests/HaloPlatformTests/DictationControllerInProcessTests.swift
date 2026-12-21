import Foundation
import HaloCore
import Testing

@testable import HaloPlatform

/// Dictation into Halo's own field, the Ask composer (add-ask D13), through `DictationController` with fakes for every
/// seam: the provider is consulted before every target read, and an in-process session never touches the clipboard,
/// never calls the insertion engine, and reads AX only for the password field check once the focus left the field.
@MainActor
struct DictationControllerInProcessTests {
    /// The composer's focus flag and the words its field received.
    @MainActor final class FakeComposer {
        static let halo = FrontmostApp(pid: 900, bundleID: "io.github.camkeith.halo", name: "Halo", bundleURL: nil)
        let id = UUID()
        var focused = true
        var acceptsInsertion = true
        private(set) var words: [String] = []
        private(set) var origins: [[AskInputSpan]] = []

        var provider: @MainActor () -> InProcessTarget? {
            { [weak self] in
                guard let self, focused else { return nil }
                return InProcessTarget(id: id, app: Self.halo) { [weak self] text, marks in
                    guard let self, acceptsInsertion else { return false }
                    words.append(text)
                    origins.append(marks)
                    return true
                }
            }
        }
    }

    private let history = HistoryRecorder()
    private let rig: DictationRig
    private let composer = FakeComposer()

    private var controller: DictationController { rig.controller }

    init() {
        rig = DictationRig(history: history.sink)
        history.world = rig.world
        rig.controller.inProcessTarget = composer.provider
    }

    /// Holds Fn for 300 ms. A composer session schedules the cap and the 250 ms check, and no clipboard snapshot.
    private func dictate(sleepers: Int = 2) async {
        rig.fnDown()
        #expect(await rig.waitForListening())
        #expect(await eventually { rig.clock.sleepers == sleepers })
        rig.advance(.milliseconds(300))
        rig.fnUp()
    }

    /// Nothing went through another app: no AX read, no context read, no snapshot, no clipboard write, no key post
    /// and no AX write.
    private func expectNoSystemInsertion(targetReads: Int = 0, value: String = "Hi ") {
        #expect(rig.ax.targetReads == targetReads)
        #expect(rig.ax.contextReads.isEmpty)
        #expect(rig.snapshotter.startCount == 0)
        let world = rig.world.snapshot
        #expect(world.value.value == value)
        #expect(world.axWrites == 0)
        #expect(world.clip == .user)
        #expect(world.changeCount == 10)
        #expect(world.events.isEmpty)
    }

    private func expectFocusLossKeepingHistory(rawText: String) throws {
        let outcome = DictationOutcome.failed(.notInserted(.focusChanged, appName: "Halo"))
        let id = try #require(history.starts.first?.id)
        #expect(controller.lastOutcome == outcome)
        #expect(controller.lastTranscript?.rawText == rawText)
        #expect(controller.insertionTiming.insertedText.isEmpty)
        #expect(history.events.contains(.transcribed(id, text: rawText, inserterUntouched: true)))
        #expect(history.terminals == [.settled(id, outcome)])
    }

    @Test func composerSessionGoesToTheFieldThroughCleanup() async {
        rig.speech.setDefaultText("um hello there")
        rig.cleanup.answer(.text("Hello there."))
        controller.startListening()
        await dictate()
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Halo") })
        #expect(composer.words == ["Hello there."])
        let id = history.starts.first?.id.uuidString.lowercased()
        #expect(composer.origins == [[AskInputSpan(0..<12, .dictated, dictationID: id)]])
        #expect(rig.cleanup.requests.map(\.text) == ["hello there"])
        #expect(controller.insertionTiming.insertedText == "Hello there.")
        #expect(controller.lastTranscript?.text == "Hello there.")
        #expect(controller.lastOutcome == .inserted(.verified))
        expectNoSystemInsertion()
    }

    @Test func pasteLastWithTheComposerFocusedInsertsThere() async {
        composer.focused = false
        controller.startListening()
        await dictate(sleepers: 3)
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Notes") })
        #expect(rig.world.snapshot.value.value == "Hi hello there")
        let reads = rig.ax.targetReads
        let clip = rig.world.snapshot.clip
        let events = rig.world.snapshot.events.count

        composer.focused = true
        controller.pasteLast()
        #expect(await eventually { composer.words == ["hello there"] })
        controller.pasteLast(asSpoken: true)
        #expect(await eventually { composer.words == ["hello there", "hello there"] })
        #expect(composer.origins == [[], []], "nobody knows whose words are pasted")
        #expect(rig.ax.targetReads == reads)
        #expect(rig.world.snapshot.value.value == "Hi hello there")
        #expect(rig.world.snapshot.clip == clip)
        #expect(rig.world.snapshot.events.count == events)
    }

    @Test func presenterIsComposerFromKeyDownUntilIdle() async {
        var atPaint: [DictationPresenter] = []
        controller.beforeCapturePaint = { [weak controller] in
            if let controller { atPaint.append(controller.presenter) }
        }
        controller.startListening()
        #expect(controller.presenter == .system)
        await dictate()
        #expect(atPaint == [.composer])
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Halo") })
        #expect(controller.presenter == .composer)
        #expect(await eventually { rig.clock.sleepers == 1 })
        rig.advance(DictationController.outcomeDisplay)
        #expect(await rig.waitForIdle())
        #expect(controller.presenter == .system)

        // The next session, with focus in another app, is the system's.
        composer.focused = false
        rig.fnDown()
        #expect(await rig.waitForListening())
        #expect(atPaint == [.composer, .system])
        #expect(controller.presenter == .system)
    }

    /// The panel lies over another app, whose focused field may be a password field: the words go to the composer, so
    /// that app is not read and nothing is refused (add-ask D44).
    @Test func aPasswordFieldUnderThePanelIsNotReadAndRefusesNothing() async {
        rig.ax.setFocus(focus(.native, secure: true), pid: DictationRig.notes.pid)
        controller.startListening()
        await dictate()
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Halo") })
        #expect(composer.words == ["hello there"])
        expectNoSystemInsertion()
    }

    /// Once the focus has left the composer for a password field, the dictation is refused and nothing is kept, like
    /// any other (fix-secure-field-history D1): at release, or while cleanup runs.
    @Test(arguments: [false, true])
    func leavingTheComposerForAPasswordFieldKeepsNothing(duringCleanup: Bool) async throws {
        rig.speech.setDefaultText("um hello there")
        if duringCleanup { rig.cleanup.answer(.hang) }
        defer { rig.cleanup.releaseHung() }
        controller.startListening()
        rig.fnDown()
        #expect(await rig.waitForListening())
        rig.advance(.milliseconds(300))
        func moveToThePasswordField() {
            rig.ax.setFocus(focus(.native, token: 2, secure: true), pid: DictationRig.notes.pid)
            composer.focused = false
        }
        if !duringCleanup { moveToThePasswordField() }
        rig.fnUp()
        if duringCleanup {
            #expect(await eventually { !rig.cleanup.requests.isEmpty })
            moveToThePasswordField()
            rig.cleanup.releaseHung()
        }
        #expect(await rig.waitFor { $0 == .failed(.notInserted(.secureField, appName: "Notes")) })
        #expect(composer.words.isEmpty)
        #expect(controller.lastTranscript == nil)
        let id = try #require(history.starts.first?.id)
        #expect(history.terminals == [.discarded(id)])
        #expect(!history.events.contains { if case .transcribed = $0 { true } else { false } })
    }

    @Test(arguments: [false, true])
    func focusMovingDuringCleanupDoesNotInsertIntoEitherField(replacementFocused: Bool) async throws {
        rig.speech.setDefaultText("um hello there")
        rig.cleanup.answer(.hang)
        defer { rig.cleanup.releaseHung() }
        controller.startListening()
        await dictate()
        try #require(await eventually { rig.cleanup.hungCount == 1 })

        let replacement = FakeComposer()
        composer.focused = false
        controller.inProcessTarget = replacementFocused ? replacement.provider : composer.provider
        rig.cleanup.releaseHung()

        #expect(await eventually { controller.lastOutcome != nil })
        try expectFocusLossKeepingHistory(rawText: "um hello there")
        #expect(composer.words.isEmpty)
        #expect(replacement.words.isEmpty)
        // With no field of Halo's focused, the read after the model request look for a password field (D44).
        expectNoSystemInsertion(targetReads: replacementFocused ? 0 : 1)
    }

    @Test func aFieldThatDeclinesInsertionDoesNotReportSuccess() async {
        composer.acceptsInsertion = false
        controller.startListening()
        await dictate()
        #expect(await eventually { controller.lastOutcome != nil })
        #expect(controller.lastOutcome == .failed(.notInserted(.focusChanged, appName: "Halo")))
        #expect(controller.insertionTiming.insertedText.isEmpty)
        #expect(composer.words.isEmpty)
        expectNoSystemInsertion()
    }

    @Test func queuedPasteLastDoesNotUseAComposerThatLostFocus() async throws {
        controller.startListening()
        await dictate()
        try #require(await rig.waitFor { $0 == .inserted(.verified, appName: "Halo") })
        composer.focused = false
        rig.ax.hold()
        defer { rig.ax.release() }
        controller.pasteLast()
        try #require(await eventually { rig.ax.targetReads == 1 })

        composer.focused = true
        controller.pasteLast()
        composer.focused = false
        let replacement = FakeComposer()
        controller.inProcessTarget = replacement.provider
        controller.pasteLast(asSpoken: true)
        rig.ax.release()

        // The last paste acknowledges that both of its predecessors finished.
        #expect(await eventually { replacement.words == ["hello there"] })
        #expect(composer.words == ["hello there"])
        #expect(rig.ax.targetReads == 1)
        #expect(rig.world.snapshot.value.value == "Hi hello there")
    }

    /// Paste Last into the composer waits behind an insertion still running; deleting the dictation meanwhile revokes
    /// the words, as it does for another app's field.
    @Test func deletingTheDictationRevokesAPasteLastQueuedForTheComposer() async throws {
        controller.startListening()
        await dictate()
        try #require(await rig.waitFor { $0 == .inserted(.verified, appName: "Halo") })
        let session = try #require(controller.lastTranscript?.sessionID)
        composer.focused = false
        rig.ax.hold()
        defer { rig.ax.release() }
        controller.pasteLast()
        try #require(await eventually { rig.ax.targetReads == 1 })

        composer.focused = true
        controller.pasteLast()
        #expect(controller.pendingPasteCount == 2)
        controller.forgetDictations([session])
        rig.ax.release()
        #expect(await eventually { controller.pendingPasteCount == 0 })
        #expect(composer.words == ["hello there"])
        #expect(rig.world.snapshot.value.value == "Hi ")
    }

    @Test func noProviderTargetRunsTheSystemPath() async {
        composer.focused = false
        controller.startListening()
        await dictate(sleepers: 3)
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Notes") })
        #expect(controller.presenter == .system)
        #expect(composer.words.isEmpty)
        #expect(rig.ax.targetReads >= 1)
        #expect(rig.world.snapshot.value.value == "Hi hello there")
    }

    @Test(arguments: [false, true])
    func focusLeavingTheComposerBeforeKeyUpKeepsWordsInHistory(replacementFocused: Bool) async throws {
        controller.startListening()
        rig.fnDown()
        #expect(await rig.waitForListening())
        #expect(await eventually { rig.clock.sleepers == 2 })
        #expect(controller.presenter == .composer)
        let replacement = FakeComposer()
        composer.focused = false
        controller.inProcessTarget = replacementFocused ? replacement.provider : composer.provider
        rig.advance(.milliseconds(300))
        rig.fnUp()
        #expect(await eventually { controller.lastOutcome != nil })
        try expectFocusLossKeepingHistory(rawText: "hello there")
        #expect(composer.words.isEmpty)
        #expect(replacement.words.isEmpty)
        // With no field of Halo's focused, the reads at release and before cleanup look for a password field (D44).
        expectNoSystemInsertion(targetReads: replacementFocused ? 0 : 2)
    }
}
