import AppKit
import Carbon.HIToolbox
import Foundation
import HaloCore
import Testing

@testable import HaloPlatform

/// Voice commands through the whole controller (add-voice-commands D1 to D3): a hold with Control hands its words to
/// the app and leaves no trace of a dictation.
@MainActor
struct DictationControllerCommandTests {
    /// What the controller told the app, and the signals in between, in order.
    @MainActor final class Calls {
        enum Event: Equatable {
            case keyDown, began
            case words(String)
            case settled(DictationOutcome)
            case ended(DictationOutcome)
        }

        private(set) var events: [Event] = []

        init(_ controller: DictationController) {
            controller.onBackgroundWorkSignal = { [weak self] signal in
                switch signal {
                case .keyDown: self?.events.append(.keyDown)
                case .settled(_, let outcome, _, _, _): self?.events.append(.settled(outcome))
                }
            }
            controller.onCommandBegan = { [weak self] _ in self?.events.append(.began) }
            controller.onCommand = { [weak self] in self?.events.append(.words($0.words)) }
            controller.onCommandEnded = { [weak self] _, outcome in self?.events.append(.ended(outcome)) }
        }
    }

    private let history = HistoryRecorder()
    private let rig: DictationRig
    private let calls: Calls

    private var controller: DictationController { rig.controller }

    init() {
        rig = DictationRig(history: history.sink)
        history.world = rig.world
        calls = Calls(rig.controller)
        rig.speech.setDefaultText("make it shorter")
        rig.controller.startListening()
    }

    /// Fn, then Control, held for `hold`, then both let go.
    private func command(hold: Duration = .milliseconds(400)) async {
        await begin()
        rig.advance(hold)
        rig.fnUp()
        rig.controlUp()
    }

    /// Fn, then Control, still held.
    private func begin() async {
        rig.fnDown()
        rig.controlDown()
        #expect(await eventually { controller.isCommand })
    }

    /// An ordinary dictation of `text` as session `number`, shown and gone again.
    private func dictate(_ text: String, session number: Int) async {
        rig.speech.setText(text, forSession: number)
        let before = controller.lastOutcomeDate
        rig.fnDown()
        #expect(await rig.waitForListening())
        #expect(!controller.isCommand)
        #expect(await eventually { rig.clock.sleepers == 3 })
        rig.advance(.milliseconds(300))
        rig.fnUp()
        #expect(await eventually { controller.lastOutcomeDate != before })
        #expect(await eventually { rig.clock.sleepers == 1 })
        rig.advance(.seconds(2))
        #expect(await rig.waitForIdle())
    }

    /// `snapshots`: the most clipboard snapshots that may have begun. A hold begins one after 300 ms, which a command
    /// drops; when both wait out the same stall, either may come first.
    private func expectNothingWritten(value: String = "Hi ", snapshots: Int = 0) {
        let world = rig.world.snapshot
        #expect(world.value.value == value)
        #expect(world.axWrites == 0)
        #expect(world.clip == .user)
        #expect(world.changeCount == 10)
        #expect(world.events.isEmpty)
        #expect(rig.snapshotter.startCount <= snapshots)
    }

    @Test func aCommandHandsOverItsWordsAndLeavesNoTrace() async {
        await command()
        #expect(await eventually { calls.events.last == .settled(.command) })
        #expect(calls.events == [.keyDown, .began, .words("make it shorter"), .settled(.command)])
        #expect(await rig.waitForIdle())
        #expect(!controller.isCommand)
        #expect(controller.lastTranscript == nil)
        #expect(controller.lastOutcome == nil)
        #expect(controller.lastOutcomeSessionID == nil)
        #expect(controller.insertionTiming.insertedText.isEmpty)
        #expect(rig.cleanup.requests.isEmpty)
        #expect(rig.learnedPairs.isEmpty)
        #expect(history.terminals.map(\.kind) == ["discarded"])
        #expect(!history.events.contains { $0.kind == "transcribed" })
        expectNothingWritten()
    }

    /// The journal goes when the hold becomes a command, not when it ends, so a crash meanwhile leaves nothing.
    @Test func theJournalIsDiscardedAtOnce() async {
        await begin()
        #expect(history.terminals.map(\.kind) == ["discarded"])
        #expect(calls.events == [.keyDown, .began])
        rig.escape()
    }

    @Test func controlBeforeTheKeyIsACommandToo() async {
        rig.controlDown()
        rig.fnDown()
        #expect(await eventually { controller.isCommand })
        rig.advance(.milliseconds(400))
        rig.controlUp()
        rig.fnUp()
        #expect(await eventually { calls.events.contains(.words("make it shorter")) })
    }

    /// Control after the first second changes nothing: the words are typed.
    @Test func lateControlStaysADictation() async {
        rig.fnDown()
        #expect(await rig.waitForListening())
        #expect(await eventually { rig.clock.sleepers == 3 })
        rig.advance(.milliseconds(1_001))
        let handled = rig.handledEvents
        rig.controlDown()
        #expect(await rig.waitForHandled(handled + 1))
        #expect(!controller.isCommand)
        rig.controlUp()
        rig.fnUp()
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Notes") })
        #expect(rig.world.snapshot.value.value == "Hi make it shorter")
        #expect(calls.events == [.keyDown, .settled(.inserted(.verified))])
    }

    /// The main thread stalls right after the key-down, and Control, pressed half a second in, is handled later: the
    /// events' own times count, so the words are a command and nothing is typed.
    @Test func aCommandKeyHandledLateStillMakesACommand() async {
        rig.fnDown()
        #expect(await rig.waitForListening())
        #expect(await eventually { rig.clock.sleepers == 3 })
        rig.advance(.milliseconds(500))
        rig.controlDown()
        // Nothing awaits here, so the event waits through the rest of the stall.
        rig.advance(.milliseconds(900))
        #expect(await eventually { controller.isCommand })
        rig.fnUp()
        rig.controlUp()
        #expect(await eventually { calls.events.last == .settled(.command) })
        #expect(calls.events == [.keyDown, .began, .words("make it shorter"), .settled(.command)])
        expectNothingWritten(snapshots: 1)
    }

    /// The same stall lasts until every key is up again. What is held now no longer matters, only what was held when
    /// Control went down.
    @Test func aWholeCommandDuringAStallIsNeverTyped() async {
        rig.fnDown()
        #expect(await rig.waitForListening())
        #expect(await eventually { rig.clock.sleepers == 3 })
        rig.advance(.milliseconds(500))
        rig.controlDown()
        rig.advance(.milliseconds(900))
        rig.fnUp()
        rig.controlUp()
        #expect(await eventually { calls.events.last == .settled(.command) })
        #expect(calls.events == [.keyDown, .began, .words("make it shorter"), .settled(.command)])
        #expect(await rig.waitForIdle())
        expectNothingWritten(snapshots: 1)
    }

    /// What can wait ahead of Control in the same stall: the last typed letter or Shift comes up, or macOS turned a tap
    /// off.
    enum EventAhead: CaseIterable {
        case letterUp, shiftUp, tapDisabled

        func event(at ticks: UInt64) -> KeyEvent {
            switch self {
            case .letterUp: .keyUp(keyCode: CGKeyCode(kVK_ANSI_A), machTime: ticks)
            case .shiftUp: .flags(keyCode: CGKeyCode(kVK_Shift), flags: .maskSecondaryFn, machTime: ticks)
            case .tapDisabled: .tapDisabled(.timeout)
            }
        }
    }

    /// That event finds every key up already, but only the ones behind it say what the hold was.
    @Test(arguments: EventAhead.allCases)
    func anEventAheadOfTheCommandKeyNeverEndsTheHold(_ ahead: EventAhead) async {
        rig.fnDown()
        #expect(await rig.waitForListening())
        #expect(await eventually { rig.clock.sleepers == 3 })
        rig.advance(.milliseconds(500))
        rig.source.send(ahead.event(at: rig.nextTick))
        rig.controlDown()
        rig.advance(.milliseconds(900))
        rig.fnUp()
        rig.controlUp()
        #expect(await eventually { calls.events.count >= 2 && calls.events.last != .began })
        #expect(await rig.waitForIdle())
        #expect(calls.events == [.keyDown, .began, .words("make it shorter"), .settled(.command)])
        expectNothingWritten(snapshots: 1)
    }

    /// With nothing waiting behind it, an event still ends a hold whose key-up was lost, before the 250 ms check does.
    @Test func aLostKeyUpStillEndsTheHoldAtTheNextEvent() async {
        rig.fnDown()
        #expect(await rig.waitForListening())
        rig.advance(.milliseconds(200))
        rig.source.flags = []
        rig.source.send(.keyUp(keyCode: CGKeyCode(kVK_ANSI_A), machTime: rig.nextTick))
        #expect(await eventually { calls.events == [.keyDown, .settled(.discarded)] })
    }

    /// Event times that run backwards count as no time at all.
    @Test func aCommandKeyStampedBeforeTheHoldStillJoinsIt() async {
        rig.fnDown()
        #expect(await rig.waitForListening())
        rig.source.flags.formUnion([.maskControl])
        rig.source.send(.flags(keyCode: CGKeyCode(kVK_Control), flags: rig.source.flags, machTime: 1))
        #expect(await eventually { controller.isCommand })
        rig.escape()
        #expect(await rig.waitForIdle())
    }

    /// Control pressed after the first second is late even when the stall let the key-down be handled just before it.
    @Test func aStallNeverMakesALateControlACommand() async {
        rig.fnDown()
        rig.advance(.milliseconds(1_001))
        rig.controlDown()
        #expect(await rig.waitForHandled(2))
        #expect(await rig.waitForListening())
        #expect(!controller.isCommand)
        rig.escape()
        #expect(await rig.waitForIdle())
        #expect(!calls.events.contains(.began))
    }

    /// A second command begins while the first is still being recognized: both are known as commands when the first
    /// one ends, so nobody takes it for a dictation.
    @Test func anOlderCommandIsStillKnownAfterANewerOneBegan() async {
        let log = SignalLog(controller.signals())
        rig.speech.setText("  ", forSession: 1)
        rig.speech.holdFinish()
        await command()
        #expect(await eventually { rig.speech.count("finishStart") == 1 })
        await begin()
        #expect(await eventually { calls.events.count(where: { $0 == .began }) == 2 })
        rig.speech.releaseFinish()
        #expect(await eventually { calls.events.last == .ended(.failed(.nothingHeard)) })
        #expect(await eventually { log.settled.count == 1 })
        #expect(controller.commandIDs.count == 2)
        #expect(log.settled.allSatisfy { controller.commandIDs.contains($0.id) })
        rig.escape()
    }

    @Test func turnedOffControlHasNoEffect() async {
        rig.settings.commands = false
        rig.controlDown()
        rig.fnDown()
        #expect(await rig.waitForListening())
        #expect(await eventually { rig.clock.sleepers == 3 })
        #expect(!controller.isCommand)
        rig.advance(.milliseconds(400))
        rig.fnUp()
        rig.controlUp()
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Notes") })
        #expect(calls.events == [.keyDown, .settled(.inserted(.verified))])
    }

    @Test func anotherKeyCancelsACommandAndKeepsNothing() async {
        await begin()
        rig.advance(.seconds(3))
        rig.otherKey(49)
        #expect(await rig.waitForIdle())
        #expect(calls.events == [.keyDown, .began, .settled(.discarded), .ended(.discarded)])
        rig.fnUp()
        rig.controlUp()
        #expect(await eventually { rig.speech.count("cancel 1") == 1 || rig.speech.count("begin") == 0 })
        #expect(rig.speech.count("finish") == 0)
        expectNothingWritten()
    }

    @Test func escapeWhileListeningGivesNothing() async {
        await begin()
        rig.advance(.seconds(2))
        rig.escape()
        #expect(await rig.waitForIdle())
        #expect(calls.events == [.keyDown, .began, .settled(.cancelled), .ended(.cancelled)])
        #expect(controller.lastTranscript == nil)
        #expect(rig.speech.count("finish") == 0)
    }

    @Test func escapeWhileRecognizingGivesNothing() async {
        rig.speech.holdFinish()
        await command()
        #expect(await eventually { rig.speech.count("finishStart") == 1 })
        #expect(controller.isCommand)
        rig.escape()
        #expect(await rig.waitForIdle())
        rig.speech.releaseFinish()
        // The next dictation is delivered after the dropped command.
        await dictate("hello there", session: 2)
        #expect(!calls.events.contains { if case .words = $0 { true } else { false } })
        #expect(calls.events.prefix(4) == [.keyDown, .began, .settled(.cancelled), .ended(.cancelled)])
        #expect(controller.lastTranscript?.text == "hello there")
        #expect(rig.world.snapshot.value.value == "Hi hello there")
    }

    @Test func nothingHeardAndAFailureEndTheCommand() async {
        rig.speech.setDefaultText("  ")
        await command()
        #expect(await eventually { calls.events.last == .ended(.failed(.nothingHeard)) })
        #expect(controller.state == .failed(.nothingHeard))
        #expect(controller.lastOutcome == nil)

        rig.speech.failBegin(.noEngine(.en))
        #expect(await eventually { rig.clock.sleepers == 1 })
        rig.advance(.seconds(2))
        await command()
        #expect(await eventually { calls.events.last == .ended(.failed(.noSpeechEngine)) })
        #expect(history.terminals.map(\.kind) == ["discarded", "discarded"])
    }

    @Test func aPasswordFieldAtKeyDownRefusesTheCommand() async {
        rig.ax.setFocus(focus(.native, secure: true), pid: DictationRig.notes.pid)
        rig.controlDown()
        rig.fnDown()
        #expect(await eventually { calls.events.last == .ended(.failed(.notInserted(.secureField, appName: nil))) })
        rig.fnUp()
        #expect(!calls.events.contains { if case .words = $0 { true } else { false } })
        #expect(rig.ax.contextReads.isEmpty)
    }

    @Test func aPasswordFieldAtReleaseRefusesTheCommand() async {
        await begin()
        #expect(await eventually { rig.ax.targetReads == 1 && controller.target != nil })
        rig.ax.setFocus(focus(.native, token: 2, secure: true), pid: DictationRig.notes.pid)
        rig.advance(.milliseconds(400))
        rig.fnUp()
        let refused = DictationOutcome.failed(.notInserted(.secureField, appName: "Notes"))
        #expect(await eventually { calls.events.last == .ended(refused) })
        #expect(calls.events == [.keyDown, .began, .settled(refused), .ended(refused)])
        #expect(controller.lastTranscript == nil)
    }

    /// The vocabulary that recognition uses is sent whether the hold became a command before or after the one context
    /// read, and the words get the dictionary's spelling.
    @Test(arguments: [true, false]) func theDictionarySpellsTheCommand(beforeTheContextRead: Bool) async {
        rig.appGlossary = DictationControllerTests.szaphir
        rig.speech.setDefaultText("send it to Safeer")
        if beforeTheContextRead { rig.ax.hold() }
        rig.fnDown()
        #expect(await rig.waitForListening())
        if !beforeTheContextRead { #expect(await eventually { rig.ax.contextReads.count == 1 }) }
        rig.controlDown()
        #expect(await eventually { controller.isCommand })
        rig.ax.release()
        #expect(await eventually { rig.speech.count("vocabulary") == 1 })
        rig.advance(.milliseconds(400))
        rig.fnUp()
        #expect(await eventually { calls.events.contains(.words("send it to Szaphir")) })
        #expect(rig.ax.contextReads.count == (beforeTheContextRead ? 0 : 1))
        #expect(rig.cleanup.requests.isEmpty)
    }

    /// A dictation's own traces survive a command made after it, and the next dictation is ordinary.
    @Test func dictationsAroundACommandAreUntouched() async {
        rig.ax.setContext(ContextRead(around: "Hi ", aroundCaret: 3, fieldRegion: "Hi hello there"))
        await dictate("hello there", session: 1)
        let (transcript, outcome) = (controller.lastTranscript, controller.lastOutcomeSessionID)
        rig.ax.hold()
        await begin()
        rig.ax.release()
        rig.advance(.milliseconds(400))
        rig.fnUp()
        rig.controlUp()
        #expect(await eventually { calls.events.contains(.words("make it shorter")) })
        #expect(await rig.waitForIdle())
        #expect(controller.lastTranscript?.text == transcript?.text)
        #expect(controller.lastTranscript?.sessionID == outcome)
        #expect(controller.lastTranscriptDisposition == .available)
        #expect(controller.lastOutcome == .inserted(.verified))
        #expect(controller.lastOutcomeSessionID == outcome)

        await dictate("send it", session: 3)
        #expect(rig.world.snapshot.value.value == "Hi hello theresend it")
        #expect(controller.lastTranscript?.text == "send it")
        // What the user changed after the first dictation is still learned at the next one.
        #expect(rig.ax.contextReads.last?.options.learn == true)
    }

    /// Control arrives while the context read is under way: the late read is dropped, nothing is learned from the field
    /// during the command, and the next dictation still reads it to learn (mutation C9).
    @Test func aContextReadThatEndsInACommandIsDropped() async {
        rig.ax.setContext(ContextRead(around: "Hi ", aroundCaret: 3, fieldRegion: "Hi ask Kameron about the plan"))
        await dictate("ask Kameron about the plan", session: 1)
        // The person corrects the name before the next key-down.
        rig.ax.setContext(ContextRead(around: "Hi ", aroundCaret: 3, fieldRegion: "Hi ask Cameron about the plan"))
        rig.ax.holdContext()
        rig.fnDown()
        #expect(await eventually { rig.ax.contextReadsWaiting == 1 })
        #expect(rig.ax.contextReads.last?.options.learn == true)
        rig.controlDown()
        #expect(await eventually { controller.isCommand })
        rig.ax.releaseContext()
        rig.advance(.milliseconds(400))
        rig.fnUp()
        rig.controlUp()
        #expect(await eventually { calls.events.contains(.words("make it shorter")) })
        #expect(await rig.waitForIdle())
        #expect(rig.learnedPairs.isEmpty)

        let reads = rig.ax.contextReads.count
        await dictate("send it", session: 3)
        #expect(rig.ax.contextReads.count == reads + 1)
        #expect(rig.ax.contextReads.last?.options.learn == true)
        #expect(await eventually { rig.learnedPairs.first?.pairs == [LearnedPair(wrong: "Kameron", right: "Cameron")] })
    }

    /// A dictation that was still being recognized lands before the command's words arrive.
    @Test func anEarlierDictationLandsFirst() async {
        rig.speech.setText("hello there", forSession: 1)
        rig.speech.holdFinish()
        rig.fnDown()
        #expect(await rig.waitForListening())
        #expect(await eventually { rig.clock.sleepers == 3 })
        rig.advance(.milliseconds(300))
        rig.fnUp()
        #expect(await eventually { rig.speech.count("finishStart") == 1 })
        await command()
        rig.speech.releaseFinish()
        #expect(await eventually { calls.events.last == .settled(.command) })
        #expect(
            calls.events == [
                .keyDown, .keyDown, .began, .settled(.inserted(.verified)), .words("make it shorter"),
                .settled(.command),
            ])
        #expect(rig.world.snapshot.value.value == "Hi hello there")
    }

    /// A command begun in the Ask composer is shown by the bar or the island and never typed into the composer.
    @Test func aCommandInTheComposerLeavesIt() async {
        let composer = DictationControllerInProcessTests.FakeComposer()
        controller.inProcessTarget = composer.provider
        await begin()
        #expect(controller.presenter == .system)
        #expect(controller.composerFieldID == nil)
        rig.advance(.milliseconds(400))
        rig.fnUp()
        #expect(await eventually { calls.events.last == .settled(.command) })
        #expect(composer.words.isEmpty)
    }

    @Test func sleepDropsACommand() async {
        await begin()
        rig.advance(.seconds(1))
        controller.systemWillSleep()
        #expect(calls.events == [.keyDown, .began, .settled(.cancelled), .ended(.cancelled)])
    }

    /// A lost microphone still hands over what was heard, like a dictation; nothing heard fails.
    @Test func withoutAMicrophoneTheSessionIsNoCommand() async {
        rig.microphoneAccess = .denied
        rig.controlDown()
        rig.fnDown()
        #expect(await eventually { calls.events.last == .settled(.failed(.microphoneUnavailable)) })
        #expect(!calls.events.contains { if case .words = $0 { true } else { false } })
        rig.fnUp()
    }
}
