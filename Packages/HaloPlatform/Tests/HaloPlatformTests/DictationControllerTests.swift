import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import HaloCore
import HaloPlatform
import OSLog
import Testing

/// The whole pipeline with fakes for every seam (add-dictation design.md D17): no real tap, microphone, pasteboard,
/// AX call, key post or defaults domain. The controller's clock moves only when a test advances it.
@MainActor
struct DictationControllerTests {
    private let rig = DictationRig()

    private var controller: DictationController { rig.controller }

    @Test func modifierAdmissionDrainsAfterMappingAndOnTerminalStreamExit() async throws {
        let admission = try #require(rig.source.workAdmission)
        var drains = 0
        controller.onBackgroundInputDrained = { drains += 1 }
        controller.startListening()
        rig.rightCommandDown()
        #expect(!admission.allowsWork)
        controller.stopListening()
        #expect(!admission.allowsWork)
        controller.startListening()
        #expect(await eventually { drains == 1 })
        #expect(admission.allowsWork)

        admission.setSessionHeld(true)
        admission.willDeliverModifier(.maskSecondaryFn)
        rig.source.finishEvents()
        #expect(await eventually { drains == 2 })
        #expect(!admission.allowsWork)
        admission.setSessionHeld(false)
        admission.willDeliverModifier(.maskSecondaryFn)
        #expect(admission.allowsWork)
    }

    /// Holds Fn for `hold` of controller time and releases it.
    private func dictate(hold: Duration = .milliseconds(300)) async {
        await dictate(rig, hold: hold)
    }

    /// The same on another rig.
    private func dictate(_ rig: DictationRig, hold: Duration = .milliseconds(300)) async {
        rig.fnDown()
        #expect(await rig.waitForListening())
        #expect(await eventually { rig.clock.sleepers == 3 })
        rig.advance(hold)
        rig.fnUp()
    }

    /// A push-to-talk session's sleeps are registered (the cap, the 250 ms check and the 300 ms snapshot), so an
    /// advance of the clock reaches them.
    private func pushToTalkTimersScheduled() async -> Bool {
        await eventually { rig.clock.sleepers == 3 }
    }

    private func isListening(_ mode: DictationMode) -> (DictationState) -> Bool {
        { if case .listening(mode, _) = $0 { true } else { false } }
    }

    private func sessionID(_ state: DictationState) -> UUID? {
        switch state {
        case .listening(_, let id), .paused(_, let id), .finalizing(let id): id
        case .idle, .inserted, .failed: nil
        }
    }

    // MARK: Signals and states

    @Test func recordMeetingShortcutGoesToTheMeetingHandlerEvenWhenSuspended() {
        var presses = 0
        controller.onRecordMeeting = { presses += 1 }
        controller.shortcutPressed(.recordMeeting)
        controller.suspended = true
        controller.shortcutPressed(.recordMeeting)
        #expect(presses == 2)
        #expect(controller.state == .idle)
    }

    @Test func cancelFromMenuEndsTheSession() async {
        controller.startListening()
        rig.fnDown()
        #expect(await rig.waitForListening())
        controller.cancelFromMenu()
        #expect(await eventually { controller.state == .idle || controller.lastOutcome == .cancelled })
    }

    @Test func pushToTalkStatesAndOneSignalPair() async {
        let log = SignalLog(controller.signals())
        rig.speech.holdFinish()
        controller.startListening()
        rig.fnDown()
        #expect(await rig.waitFor(isListening(.pushToTalk)))
        let id = sessionID(controller.state)
        rig.advance(.milliseconds(300))
        rig.fnUp()
        #expect(await rig.waitFor { $0 == .finalizing(sessionID: id!) })
        rig.speech.releaseFinish()
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Notes") })
        #expect(await eventually { log.settled.count == 1 })
        #expect(log.keyDowns == [id!])
        #expect(log.settled.map(\.id) == [id!])
        #expect(log.settled.first?.outcome == .inserted(.verified))
        #expect(rig.world.snapshot.value.value == "Hi hello there")
        #expect(controller.lastOutcome == .inserted(.verified))
        #expect(controller.lastTranscript?.text == "hello there")
    }

    @Test func lateSubscriberReplaysOnlyUnsettledKeyDownsBeforeLiveSignals() async throws {
        let original = SignalLog(controller.signals())
        controller.startFromMenu()
        controller.stop()
        controller.cancelFromMenu()  // Settled, even if delivery is still winding down.

        controller.startFromMenu()
        controller.stop()  // Finalizing while the next session listens.
        controller.startFromMenu()
        let capture = SignalLog(controller.signals(replayingUnsettled: true))
        let liveOnly = SignalLog(controller.signals())
        // Both settles are published before either new subscriber has a turn to read.
        controller.cancelFromMenu()
        controller.cancelFromMenu()

        try #require(
            await eventually {
                original.settled.count == 3 && capture.settled.count == 2 && liveOnly.settled.count == 2
            })
        #expect(original.keyDowns.count == 3)
        #expect(capture.signals == Array(original.signals.dropFirst(2)))
        #expect(liveOnly.signals == Array(original.signals.suffix(2)))
    }

    @Test func fiveSessionsGiveFivePairsToTwoSubscribers() async {
        let first = SignalLog(controller.signals())
        let second = SignalLog(controller.signals())
        controller.startListening()
        // 1. A short tap is discarded.
        await dictate(hold: .milliseconds(100))
        #expect(await eventually { first.settled.count == 1 })
        rig.advance(.seconds(1))
        // 2. Esc right away cancels.
        rig.fnDown()
        #expect(await rig.waitForListening())
        rig.escape()
        rig.fnUp()
        #expect(await eventually { first.settled.count == 2 })
        rig.advance(.seconds(1))
        // 3. Silence.
        rig.speech.setDefaultText("  ")
        await dictate()
        #expect(await eventually { first.settled.count == 3 })
        rig.advance(.seconds(1))
        // 4. Typing into apps is off: copied.
        rig.speech.setDefaultText("hello there")
        rig.scope = .notGranted
        await dictate()
        #expect(await eventually { first.settled.count == 4 })
        rig.advance(.seconds(1))
        // 5. Verified.
        rig.scope = .full
        await dictate()
        #expect(await eventually { first.settled.count == 5 && second.settled.count == 5 })

        #expect(first.signals == second.signals)
        #expect(first.signals.count == 10)
        for (index, signal) in first.signals.enumerated() where index.isMultiple(of: 2) {
            guard case .keyDown(let id, _) = signal, case .settled(let settledID, _, _, _, _) = first.signals[index + 1]
            else {
                Issue.record("signal \(index) is not a keyDown followed by settled")
                continue
            }
            #expect(id == settledID)
        }
        #expect(
            first.settled.map(\.outcome) == [
                .discarded, .cancelled, .failed(.nothingHeard),
                .failed(.copiedInstead(.typingOff, appName: "Notes")), .inserted(.verified),
            ])
    }

    @Test func pauseAndResumeKeepOneSession() async {
        controller.startListening()
        controller.shortcutPressed(.toggleDictation)
        #expect(await rig.waitFor(isListening(.toggle)))
        let id = sessionID(controller.state)
        #expect(await eventually { rig.speech.count("begin") == 1 })
        for _ in 0..<2 {
            rig.pause()
            #expect(await rig.waitForPaused())
            #expect(sessionID(controller.state) == id)
            rig.advance(.seconds(20))
            rig.pause()
            #expect(await rig.waitFor(isListening(.toggle)))
            #expect(sessionID(controller.state) == id)
        }
        controller.shortcutPressed(.toggleDictation)
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Notes") })
        #expect(rig.speech.count("begin") == 1)
        #expect(rig.speech.count("finish ") == 1)
        #expect(rig.microphone.pauses == 2)
        #expect(rig.world.snapshot.value.value == "Hi hello there")
    }

    // MARK: Focus-change rule

    @Test func handsFreeFocusChangeHoldsForPasteLast() async {
        controller.startListening()
        controller.shortcutPressed(.toggleDictation)
        #expect(await rig.waitForListening())
        #expect(await eventually { controller.target?.app == DictationRig.notes })
        rig.frontmost = DictationRig.mail
        controller.shortcutPressed(.toggleDictation)
        #expect(await rig.waitFor { $0 == .failed(.notInserted(.focusChanged, appName: "Notes")) })
        #expect(rig.world.snapshot.value.value == "Hi ")
        #expect(controller.lastTranscript?.text == "hello there")
        controller.pasteLast()
        #expect(await eventually { rig.world.snapshot.value.value == "Hi hello there" })
    }

    @Test func noTextElementAtStartInsertsAtStop() async {
        rig.ax.setFocus(.noFocusedElement, pid: DictationRig.notes.pid)
        controller.startListening()
        controller.shortcutPressed(.toggleDictation)
        #expect(await eventually { controller.target != nil })
        rig.ax.setFocus(focus(.native, token: 3), pid: DictationRig.notes.pid)
        controller.shortcutPressed(.toggleDictation)
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Notes") })
    }

    @Test func webLeafReplacedInTheSameWindowInserts() async {
        rig.ax.setFocus(focus(.web, token: 5, window: 9), pid: DictationRig.notes.pid)
        controller.startListening()
        controller.shortcutPressed(.toggleDictation)
        #expect(await eventually { controller.target?.appClass == .web })
        rig.ax.setFocus(focus(.web, token: 6, window: 9), pid: DictationRig.notes.pid)
        controller.shortcutPressed(.toggleDictation)
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Notes") })
        #expect(rig.world.snapshot.value.value == "Hi hello there")
    }

    // MARK: Secure field and Esc

    @Test func secureFieldAtKeyDownCancelsWithoutWaitingForCapture() async {
        let log = SignalLog(controller.signals())
        rig.ax.setFocus(focus(.native, secure: true), pid: DictationRig.notes.pid)
        rig.ax.hold()
        controller.startListening()
        rig.fnDown()
        #expect(await rig.waitForListening())
        #expect(await eventually { rig.ax.targetReads == 1 })
        // Capture started while the AX read is still pending.
        #expect(rig.microphone.starts == 1)
        #expect(await eventually { rig.speech.count("begin") == 1 })
        rig.ax.release()
        #expect(await rig.waitFor { $0 == .failed(.notInserted(.secureField, appName: nil)) })
        #expect(await eventually { rig.speech.count("cancel") == 1 })
        #expect(rig.microphone.stops == 1)
        #expect(!rig.microphone.running)
        #expect(rig.speech.count("finish") == 0)
        #expect(controller.lastTranscript == nil)
        #expect(log.settled.map(\.outcome) == [.failed(.notInserted(.secureField, appName: nil))])
        #expect(rig.world.snapshot.value.value == "Hi ")
        #expect(rig.world.snapshot.clip == .user)
    }

    @Test func escAfterThreeSecondsKeepsTheTranscriptForPasteLast() async {
        let log = SignalLog(controller.signals())
        controller.startListening()
        controller.shortcutPressed(.toggleDictation)
        #expect(await rig.waitFor(isListening(.toggle)))
        rig.advance(.seconds(3))
        rig.escape()
        #expect(controller.state == .idle)
        #expect(await eventually { log.settled.map(\.outcome) == [.cancelled] })
        #expect(await eventually { controller.lastTranscript?.cancelled == true })
        #expect(controller.lastTranscript?.text == "hello there")
        #expect(rig.speech.count("finish ") == 1)
        #expect(rig.world.snapshot.value.value == "Hi ")
        controller.pasteLast()
        #expect(await eventually { rig.world.snapshot.value.value == "Hi hello there" })
    }

    @Test func escWhileTheAxWriteIsAwaitedDoesNotInsert() async {
        let log = SignalLog(controller.signals())
        rig.speech.holdFinish()
        controller.startListening()
        controller.shortcutPressed(.toggleDictation)
        #expect(await rig.waitFor(isListening(.toggle)))
        controller.shortcutPressed(.toggleDictation)
        #expect(await rig.waitFor(\.isFinalizing))
        #expect(await eventually { rig.speech.count("finishStart") == 1 })
        rig.world.holdWrites()
        rig.speech.releaseFinish()
        #expect(await eventually { rig.world.writesWaiting == 1 })
        rig.escape()
        #expect(controller.state == .idle)
        #expect(await eventually { log.settled.map(\.outcome) == [.cancelled] })
        rig.world.releaseWrites()
        #expect(await eventually { controller.lastTranscript?.cancelled == true })
        #expect(controller.lastTranscript?.text == "hello there")
        #expect(controller.lastOutcome == .cancelled)
        #expect(rig.world.snapshot.value.value == "Hi ")
        #expect(rig.world.snapshot.axWrites == 0)
        #expect(rig.world.snapshot.clip == .user)
        #expect(await eventually { log.settled.count == 1 })
        #expect(log.settled.map(\.outcome) == [.cancelled])
    }

    @Test func escAtOneHundredMillisecondsKeepsNothing() async {
        controller.startListening()
        controller.shortcutPressed(.toggleDictation)
        #expect(await rig.waitForListening())
        #expect(await eventually { rig.speech.count("begin") == 1 })
        rig.advance(.milliseconds(100))
        rig.escape()
        #expect(controller.state == .idle)
        #expect(await eventually { rig.speech.count("cancel") == 1 })
        #expect(rig.speech.count("finish") == 0)
        #expect(controller.lastTranscript == nil)
        #expect(controller.lastOutcome == .cancelled)
    }

    // MARK: Settings and suspension

    @Test func theStoredLanguageReachesTheSession() async {
        rig.settings.language = .de
        controller.startListening()
        await dictate()
        #expect(await eventually { rig.speech.requests.first?.language == .de })
        #expect(rig.speech.log.contains("prewarm de"))
    }

    @Test func `injected preferredEngine reaches beginSession`() async {
        final class Choice { var engine: SpeechEngineID? = .parakeetV2 }
        let choice = Choice()
        let rig = DictationRig(preferredEngine: { choice.engine })
        rig.settings.speechPin = .ultra
        let log = SignalLog(rig.controller.signals())
        rig.controller.startListening()
        await dictate(rig)
        #expect(await eventually { rig.speech.requests.count == 1 })
        #expect(rig.speech.requests.first?.preferredEngine == .parakeetV2)
        #expect(rig.speech.prewarmEngines.first == .some(.parakeetV2))
        #expect(await eventually { log.settled.count == 1 })
        rig.advance(.seconds(2))
        choice.engine = nil
        await dictate(rig)
        #expect(await eventually { rig.speech.requests.count == 2 })
        #expect(rig.speech.requests.last?.preferredEngine == nil)
        // The rig's seams are unowned: let the session settle before the rig goes away.
        #expect(await eventually { log.settled.count == 2 })
    }

    @Test func suspendedIgnoresKeysAndRegistersNothing() async {
        let log = SignalLog(controller.signals())
        controller.startListening()
        controller.shortcutPressed(.toggleDictation)
        #expect(await rig.waitForListening())
        #expect(rig.hotkeys.registered.contains(.escape))
        controller.suspended = true
        #expect(rig.hotkeys.registered.isEmpty)
        rig.escape()
        controller.shortcutPressed(.toggleDictation)
        #expect(await rig.waitForListening())
        rig.fnDown()
        rig.advance(.milliseconds(400))
        rig.fnUp()
        #expect(await rig.waitForHandled(2))
        #expect(rig.hotkeys.registered.isEmpty)
        #expect(log.keyDowns.count == 1)
        #expect(rig.source.counts.keyTapStarts == 0)
        controller.suspended = false
        #expect(rig.hotkeys.registered.contains(.escape))
    }

    @Test func keyChangeAppliesToTheNextEvent() async {
        controller.startListening()
        rig.settings.key = .rightCommand
        rig.fnDown()
        rig.fnUp()
        #expect(await rig.waitForHandled(2))
        #expect(controller.state == .idle)
        #expect(rig.microphone.starts == 0)
        rig.rightCommandDown()
        #expect(await rig.waitFor(isListening(.pushToTalk)))
        // Right Command never registers Fn + Space.
        #expect(!rig.hotkeys.registered.contains(.fnSpace))
    }

    /// Control and Option as the key (add-onboarding-shortcuts D2): the chord held 800 ms runs a push-to-talk
    /// session that finishes, with the fallback setting off and Fn ignored.
    @Test func controlOptionKeyRunsAPushToTalkSession() async {
        rig.settings.controlOption = false
        rig.settings.key = .controlOption
        controller.startListening()
        rig.fnDown()
        rig.fnUp()
        #expect(await rig.waitForHandled(2))
        #expect(controller.state == .idle)
        rig.controlOptionDown()
        #expect(await rig.waitFor(isListening(.pushToTalk)))
        #expect(!rig.hotkeys.registered.contains(.fnSpace))
        #expect(await pushToTalkTimersScheduled())
        rig.advance(.milliseconds(800))
        rig.controlOptionUp()
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Notes") })
        #expect(controller.lastOutcome == .inserted(.verified))
    }

    @Test func fnSpaceLocksHandsFreeWhileFnIsHeld() async {
        controller.startListening()
        rig.fnDown()
        #expect(await rig.waitForListening())
        #expect(rig.hotkeys.registered.contains(.fnSpace))
        rig.hotkeys.press(.fnSpace)
        #expect(await rig.waitFor(isListening(.handsFree)))
        rig.fnUp()
        #expect(await rig.waitForHandled(2))
        #expect(!rig.hotkeys.registered.contains(.fnSpace))
        #expect(controller.state.isListeningHandsFree)
    }

    // MARK: Capture

    @Test func captureIsPreparedAtIdleAndStartedOnlyOnKeyDown() async {
        controller.startListening()
        #expect(rig.microphone.prepares == 1)
        #expect(rig.microphone.selected == ["BuiltIn"])
        #expect(rig.microphone.starts == 0)
        rig.fnDown()
        #expect(await rig.waitForListening())
        #expect(rig.microphone.starts == 1)
        #expect(rig.microphone.recordings == 1)
        #expect(rig.microphone.prepares == 1)
    }

    @Test func microphoneNotDeterminedNeverTouchesCapture() async {
        rig.microphoneAccess = .notDetermined
        let log = SignalLog(controller.signals())
        controller.startListening()
        rig.fnDown()
        #expect(await rig.waitFor { $0 == .failed(.microphoneUnavailable) })
        rig.fnUp()
        #expect(await rig.waitForHandled(2))
        #expect(rig.microphone.calls == 0)
        #expect(await eventually { log.settled.map(\.outcome) == [.failed(.microphoneUnavailable)] })
    }

    @Test func aDefaultDeviceChangeAtIdleReprepares() async {
        controller.startListening()
        #expect(rig.microphone.selected == ["BuiltIn"])
        rig.inputs = InputEnvironment(
            defaultInput: DictationRig.usb, devices: [DictationRig.builtIn, DictationRig.usb], lidClosed: false)
        controller.prepareCapture()
        #expect(rig.microphone.selected.last == "USB-1")
        #expect(rig.microphone.prepares == 2)
        // A change nobody reported is caught at the next key-down, before capture starts.
        rig.inputs = InputEnvironment(
            defaultInput: DictationRig.builtIn, devices: [DictationRig.builtIn, DictationRig.usb], lidClosed: false)
        rig.fnDown()
        #expect(await rig.waitForListening())
        #expect(rig.microphone.selected.last == "BuiltIn")
        #expect(rig.microphone.prepares == 3)
        #expect(rig.microphone.starts == 1)
    }

    @Test func startFromMenuTargetsTheFrontmostApp() async {
        controller.startListening()
        controller.startFromMenu()
        #expect(controller.state.isListeningToggle)
        #expect(await eventually { controller.target?.app == DictationRig.notes })
        controller.stop()
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Notes") })
    }

    @Test func aLostMicrophoneInsertsWhatWasCaptured() async {
        controller.startListening()
        controller.shortcutPressed(.toggleDictation)
        #expect(await rig.waitForListening())
        #expect(await eventually { rig.speech.count("begin") == 1 })
        rig.microphone.emit(.noInputDevice)
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Notes") })
        #expect(rig.world.snapshot.value.value == "Hi hello there")
    }

    @Test func aMicrophoneLostBeforeAnyAudioIsUnavailable() async {
        rig.microphone.chunks = 0
        controller.startListening()
        controller.shortcutPressed(.toggleDictation)
        #expect(await rig.waitForListening())
        rig.microphone.emit(.noInputDevice)
        #expect(await rig.waitFor { $0 == .failed(.microphoneUnavailable) })
    }

    /// The hub reports a persistent stall as `noInputDevice` (add-capture-hub D9): during a hold, the session ends
    /// as unavailable with no samples and otherwise transcribes what it had.
    @Test(arguments: [0, 3]) func aStalledMicrophoneDuringAHoldEndsLikeALostOne(chunks: Int) async {
        rig.microphone.chunks = chunks
        controller.startListening()
        rig.fnDown()
        #expect(await rig.waitForListening())
        if chunks > 0 { #expect(await eventually { rig.speech.count("begin") == 1 }) }
        rig.microphone.emit(.noInputDevice)
        // The event arrives through the capture's stream; the key comes up only once it ended the listening.
        #expect(await rig.waitFor { if case .listening = $0 { false } else { true } })
        rig.fnUp()
        if chunks == 0 {
            #expect(await rig.waitFor { $0 == .failed(.microphoneUnavailable) })
        } else {
            #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Notes") })
        }
    }

    @Test func finishEndsTheRecordingThroughTheReleaseInstantBeforeTheTranscript() async {
        rig.microphone.holdFinish = true
        controller.startListening()
        await dictate()
        #expect(await eventually { rig.microphone.finishedThrough.count == 1 })
        let release = controller.insertionTiming.keyReleaseHostTime
        #expect(release != nil)
        #expect(rig.microphone.finishedThrough == [release ?? 0])
        // The stream is still open, so the transcript is not requested and the capture is not released.
        try? await Task.sleep(for: .milliseconds(50))
        #expect(rig.speech.count("finishStart") == 0)
        #expect(rig.microphone.stops == 0)
        rig.microphone.releaseFinish()
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Notes") })
        #expect(rig.speech.count("finishStart") == 1)
        #expect(await eventually { rig.microphone.stops == 1 })
    }

    @Test func backToBackSessionsInsertInOrder() async {
        rig.speech.setText("first", forSession: 1)
        rig.speech.setText("second", forSession: 2)
        rig.speech.holdFinish()
        controller.startListening()
        await dictate()
        #expect(await eventually { rig.speech.log.contains("finishStart 1") })
        await dictate()
        #expect(await eventually { controller.state.isFinalizing })
        #expect(!rig.speech.log.contains("begin 2"))
        rig.speech.releaseFinish()
        #expect(await eventually { rig.world.snapshot.value.value == "Hi firstsecond" })
        let log = rig.speech.log
        #expect(log.firstIndex(of: "finish 1")! < log.firstIndex(of: "begin 2")!)
    }

    // MARK: Stuck keys

    @Test func theReconcileEndsAPushToTalkSessionWhoseKeyUpWasLost() async {
        controller.startListening()
        rig.fnDown()
        #expect(await rig.waitForListening())
        #expect(await pushToTalkTimersScheduled())
        rig.advance(.milliseconds(300))
        // The 60-minute cap and the next 250 ms check.
        #expect(await eventually { rig.clock.sleepers == 2 })
        rig.source.flags = []
        rig.advance(.milliseconds(250))
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Notes") })
    }

    @Test func aDisabledTapReconciles() async {
        controller.startListening()
        rig.fnDown()
        #expect(await rig.waitForListening())
        rig.advance(.milliseconds(300))
        rig.source.flags = []
        rig.source.send(.tapDisabled(.timeout))
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Notes") })
    }

    @Test func aShortTapAndFnArrowNeverReadTheClipboard() async {
        let log = SignalLog(controller.signals())
        controller.startListening()
        await dictate(hold: .milliseconds(100))
        #expect(await eventually { log.settled.count == 1 })
        rig.advance(.seconds(1))
        rig.fnDown()
        #expect(await rig.waitForListening())
        rig.otherKey()
        #expect(await eventually { log.settled.count == 2 })
        rig.fnUp()
        rig.advance(.seconds(1))
        #expect(await rig.waitForHandled(5))
        #expect(log.settled.map(\.outcome) == [.discarded, .discarded])
        #expect(rig.snapshotter.startCount == 0)
        #expect(rig.source.counts.keyTapStarts == 2)
        #expect(rig.source.counts.keyTapStops == 2)
    }

    @Test func aHoldPastThreeHundredMillisecondsSnapshotsTheClipboard() async {
        rig.ax.setFocus(focus(.web), pid: DictationRig.notes.pid)
        controller.startListening()
        rig.fnDown()
        #expect(await rig.waitForListening())
        #expect(await pushToTalkTimersScheduled())
        rig.advance(.milliseconds(300))
        #expect(await eventually { rig.snapshotter.startCount == 1 })
        rig.fnUp()
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Notes") })
        #expect(await eventually { rig.world.snapshot.restores == 1 })
    }

    // MARK: Outcomes, announcements, timing

    @Test func outcomesReturnToIdleAfterOnePointFiveSecondsAndNoTimerStaysIdle() async {
        controller.startListening()
        #expect(rig.clock.sleepers == 0)
        await dictate()
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Notes") })
        #expect(await eventually { rig.clock.sleepers == 1 })
        rig.advance(.milliseconds(1_400))
        #expect(controller.state == .inserted(.verified, appName: "Notes"))
        rig.advance(.milliseconds(100))
        #expect(await rig.waitForIdle())
        #expect(controller.lastOutcome == .inserted(.verified))
        #expect(rig.clock.sleepers == 0)
    }

    @Test func announcementsComeFromTheControllerOnly() async {
        controller.startListening()
        // A discarded tap and an early cancel announce only that listening began.
        await dictate(hold: .milliseconds(100))
        #expect(await rig.waitForIdle())
        rig.advance(.seconds(1))
        controller.shortcutPressed(.toggleDictation)
        #expect(await rig.waitForListening())
        rig.pause()
        #expect(await rig.waitForPaused())
        controller.shortcutPressed(.toggleDictation)
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Notes") })
        rig.advance(.seconds(2))
        rig.scope = .notGranted
        controller.shortcutPressed(.toggleDictation)
        #expect(await rig.waitForListening())
        controller.shortcutPressed(.toggleDictation)
        #expect(await rig.waitFor { $0 == .failed(.copiedInstead(.typingOff, appName: "Notes")) })
        // On headphones (the rig's route) "Listening" is spoken; a key-down within 3 s of an announcement
        // interrupts it with a single space (improve-notch-island D18).
        #expect(
            rig.announcements == [
                "Listening", " ", "Listening", "Dictation paused", "Inserted into Notes", " ", "Listening",
            ])
        #expect(rig.tones == 0)
    }

    @Test func onSpeakersVoiceOverHearsATone() async {
        rig.headphones = false
        rig.voiceOver = true
        controller.startListening()
        controller.shortcutPressed(.toggleDictation)
        #expect(await rig.waitForListening())
        #expect(rig.tones == 1)
        #expect(rig.announcements.isEmpty)
        controller.cancelFromMenu()
        #expect(await rig.waitForIdle())
        #expect(rig.announcements == ["Dictation cancelled"])
    }

    @Test func aRetriedTranscriptReplacesOnlyItsOwnFailedTranscription() async throws {
        rig.microphone.chunks = 20
        rig.speech.failBegin(.engineFailed(description: "test"))
        let log = SignalLog(controller.signals())
        controller.startListening()
        await dictate()
        #expect(await eventually { log.settled.first?.outcome == .failed(.transcriptionFailed) })
        let session = try #require(log.settled.first?.id)
        let stale = LastTranscript(text: "Late.", language: .en, time: Date(), cancelled: false, sessionID: UUID())
        #expect(!controller.adoptRetriedTranscript(stale))
        #expect(controller.lastTranscript == nil)
        #expect(controller.lastOutcome == .failed(.transcriptionFailed))

        let words = LastTranscript(
            text: "Retried words.", language: .en, time: Date(), cancelled: false, sessionID: session)
        #expect(controller.adoptRetriedTranscript(words))
        #expect(controller.lastTranscript == words)
        #expect(controller.lastOutcome == nil)
        // Once the failure is no longer the last outcome, a later retry changes nothing.
        #expect(!controller.adoptRetriedTranscript(words))
        #expect(controller.lastTranscript == words)
    }

    @Test func anActiveDictationPreventsAdoptingThePreviousFailure() async throws {
        rig.microphone.chunks = 20
        rig.speech.failBegin(.engineFailed(description: "test"))
        let log = SignalLog(controller.signals())
        controller.startListening()
        await dictate()
        #expect(await eventually { log.settled.first?.outcome == .failed(.transcriptionFailed) })
        let session = try #require(log.settled.first?.id)
        #expect(controller.canFinishRetry(sessionID: session))

        rig.fnDown()
        #expect(await rig.waitForListening())
        #expect(controller.lastOutcome == .failed(.transcriptionFailed))
        #expect(!controller.canFinishRetry(sessionID: session))
        let words = LastTranscript(
            text: "Retried words.", language: .en, time: Date(), cancelled: false, sessionID: session)
        #expect(!controller.adoptRetriedTranscript(words))
        #expect(controller.lastTranscript == nil)
        controller.cancelFromMenu()
        rig.fnUp()
        #expect(await rig.waitForIdle())
    }

    /// The failure is spoken by its toast (add-app-notification-toasts), not by the controller; each rejection,
    /// including an identical Paste Last retry, gets a fresh rejection ID the toast observes.
    @Test func clipboardRejectionKeepsTheTranscriptAndMarksEveryAttempt() async throws {
        rig.scope = .notGranted
        rig.pasteboard.rejectsPlainWrites = true
        controller.startListening()
        await dictate()
        #expect(await rig.waitFor { $0 == .failed(.notInserted(.pasteboardRejected, appName: "Notes")) })
        #expect(!rig.announcements.contains { $0.contains("clipboard") })
        #expect(controller.lastOutcomeSessionID != nil)
        #expect(controller.lastTranscript?.text == "hello there")
        #expect(rig.world.snapshot.value.value == "Hi ")
        #expect(rig.world.snapshot.events.isEmpty)

        let firstFailure = try #require(controller.pasteboardRejectionID)
        controller.pasteLast()
        #expect(await eventually { controller.pasteboardRejectionID != firstFailure })
        let retryFailure = try #require(controller.pasteboardRejectionID)
        #expect(controller.lastOutcome == .failed(.notInserted(.pasteboardRejected, appName: "Notes")))
        // No dictation session owns a Paste Last outcome.
        #expect(controller.lastOutcomeSessionID == nil)
        #expect(rig.world.snapshot.events.isEmpty)

        rig.scope = .full
        controller.pasteLast()
        #expect(await eventually { rig.world.snapshot.value.value == "Hi hello there" })
        #expect(controller.pasteboardRejectionID == retryFailure)
    }

    @Test func keyToAudioUsesTheTimebase() async {
        let rig = DictationRig(timebase: MachTimebase(numer: 125, denom: 3))
        let log = SignalLog(rig.controller.signals())
        rig.microphone.firstBufferHostTime = rig.nextTick + 2_400_000
        rig.controller.startListening()
        rig.fnDown()
        #expect(await eventually { rig.controller.keyToAudioMilliseconds == 100 })
        #expect(await eventually { log.keyDowns.count == 1 })
        guard case .keyDown(_, let uptime)? = log.signals.first else { return }
        #expect(uptime == MachTimebase(numer: 125, denom: 3).nanoseconds(rig.nextTick - 1_000))
        #expect(MachTimebase(numer: 125, denom: 3).milliseconds(from: 1_000, to: 2_401_000) == 100)
    }

    @Test func backgroundDeliveryIsSeenOnlyWhileHaloIsInactive() async {
        controller.startListening()
        rig.active = true
        rig.fnDown()
        #expect(await rig.waitForHandled(1))
        #expect(controller.backgroundDelivery == .unknown)
        rig.active = false
        rig.fnUp()
        #expect(await rig.waitForHandled(2))
        #expect(controller.backgroundDelivery == .seen)
    }

    @Test func aRefusedTapIsAFailedListener() {
        rig.source.refuseStart()
        controller.startListening()
        #expect(controller.listener == .failed)
    }

    @Test func copyLastWritesAPlainString() async {
        controller.copyLast()
        #expect(rig.world.snapshot.clip == .user)
        controller.startListening()
        await dictate()
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Notes") })
        controller.copyLast()
        #expect(rig.world.snapshot.clip == .plain("hello there"))
        #expect(rig.announcements.last == "Copied")
    }

    /// QA F4: a Copy Last the clipboard refused says so, as a refused Paste Last does, and never says "Copied".
    @Test func aRejectedCopyLastShowsTheClipboardNotice() async {
        controller.startListening()
        await dictate()
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Notes") })
        rig.pasteboard.rejectsPlainWrites = true
        controller.copyLast()
        #expect(controller.state == .failed(.notInserted(.pasteboardRejected, appName: nil)))
        #expect(controller.lastOutcome == .failed(.notInserted(.pasteboardRejected, appName: nil)))
        #expect(controller.pasteboardRejectionID != nil)
        // The app posts the clipboard toast for the new rejection ID, and the toast carries the announcement
        // (add-app-notification-toasts); the controller never says "Copied" for it.
        #expect(!rig.announcements.contains("Copied"))
    }

    /// QA F1: dictation and Paste Last into Halo's own field never reach the AX client, whose queue would run AppKit
    /// off the main thread; the field's text view takes the words on the main actor.
    @Test func dictatingAndPastingIntoHalosOwnFieldNeverUsesAX() async {
        let view = NSTextView()
        rig.ownTextView = view
        rig.frontmost = DictationRig.halo
        controller.startListening()
        await dictate()
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Halo") })
        #expect(view.string == "hello there")
        controller.pasteLast()
        #expect(await eventually { view.string == "hello therehello there" })
        #expect(rig.ax.targetReads == 0)
        #expect(rig.ax.contextReads.isEmpty)
        #expect(rig.world.snapshot.axWrites == 0)
        #expect(rig.world.snapshot.events.isEmpty)
        #expect(rig.world.snapshot.clip == .user)
    }

    // MARK: Cleanup (add-dictation-cleanup D5, D9)

    static let terminal = FrontmostApp(
        pid: 503, bundleID: "com.apple.Terminal", name: "Terminal", bundleURL: nil)
    private static let xcode = FrontmostApp(pid: 504, bundleID: "com.apple.dt.Xcode", name: "Xcode", bundleURL: nil)

    @Test func insertsTheCleanedText() async {
        rig.speech.setDefaultText("um hello there")
        rig.cleanup.answer(.text("Hello there."))
        controller.startListening()
        await dictate()
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Notes") })
        #expect(rig.world.snapshot.value.value == "Hi Hello there.")
        #expect(controller.insertionTiming.insertedText == "Hello there.")
        #expect(rig.cleanup.requests.map(\.text) == ["hello there"])
    }

    @Test func pasteLastPastesTheCleanedTextAndKeepsTheRawWords() async {
        rig.speech.setDefaultText("um hello there")
        rig.cleanup.answer(.text("Hello there."))
        controller.startListening()
        await dictate()
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Notes") })
        #expect(controller.lastTranscript?.text == "Hello there.")
        #expect(controller.lastTranscript?.rawText == "um hello there")
        controller.pasteLast()
        #expect(await eventually { rig.world.snapshot.value.value == "Hi Hello there.Hello there." })
    }

    @Test func asSpokenPastesAndCopiesTheRawWords() async {
        rig.speech.setDefaultText("um hello there")
        rig.cleanup.answer(.text("Hello there."))
        controller.startListening()
        await dictate()
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Notes") })
        controller.copyLast(asSpoken: true)
        #expect(rig.world.snapshot.clip == .plain("um hello there"))
        controller.copyLast()
        #expect(rig.world.snapshot.clip == .plain("Hello there."))
        controller.pasteLast(asSpoken: true)
        #expect(await eventually { rig.world.snapshot.value.value == "Hi Hello there.um hello there" })
    }

    // MARK: History (add-dictation-cleanup D11)

    /// The words each session hands to history, by session id.
    @MainActor final class HistoryTexts {
        var texts: [(id: UUID, text: DictationHistoryText)] = []
        var settled: [DictationOutcome] = []
        /// Session ids in `began` order.
        var began: [UUID] = []
        /// Audio chunks handed over.
        var audio = 0
        /// Session ids in `discarded` order.
        var discarded: [UUID] = []
        /// Session ids in `untranscribed` order.
        var untranscribed: [UUID] = []

        /// Weak: the controller's capture tee can still hand over audio after a test has returned.
        var sink: DictationHistorySink {
            DictationHistorySink(
                willCapture: {}, began: { [weak self] start in self?.began.append(start.id) },
                audio: { [weak self] _, _ in self?.audio += 1 },
                // Weak: a test can end while the controller still settles its last dictation.
                transcribed: { [weak self] id, text in self?.texts.append((id, text)) },
                settled: { [weak self] _, outcome in self?.settled.append(outcome) },
                untranscribed: { [weak self] id in self?.untranscribed.append(id) },
                discarded: { [weak self] id in self?.discarded.append(id) })
        }
    }

    @Test func backgroundWorkGuardClosesBeforeJournalBegins() async {
        let history = HistoryTexts()
        let rig = DictationRig(history: history.sink)
        let log = SignalLog(rig.controller.signals())
        var guarded: [DictationSignal] = []
        rig.controller.onBackgroundWorkSignal = { signal in
            if case .keyDown = signal { #expect(history.began.isEmpty) }
            guarded.append(signal)
        }
        rig.controller.startListening()
        await dictate(rig)
        #expect(await eventually { log.settled.count == 1 })
        #expect(guarded == log.signals)
        #expect(history.began == log.keyDowns)
    }

    @Test func historyGetsTheRawAndCleanedTextAndTheCleanupModel() async {
        let history = HistoryTexts()
        let rig = DictationRig(history: history.sink)
        rig.speech.setDefaultText("um hello there")
        rig.cleanup.answer(.text("Hello there."))
        rig.controller.startListening()
        await dictate(rig)
        #expect(await eventually { history.texts.count == 1 })
        let model = history.texts.first
        #expect(model?.text.transcript.text == "um hello there")
        #expect(model?.text.cleanedText == "Hello there.")
        #expect(model?.text.cleanupModel == "s1-mini-q4km")
        #expect(model?.text.cleanupMilliseconds != nil)
        // The id is the last transcript's, so Undo AI Edit in Dictations reaches Paste Last.
        #expect(await rig.waitFor { if case .inserted = $0 { true } else { false } })
        #expect(rig.controller.lastTranscript?.sessionID == model?.id)

        // A terminal takes the rules: the fillers go, the model is never asked.
        rig.frontmost = Self.terminal
        await dictate(rig)
        #expect(await eventually { history.texts.count == 2 })
        let rules = history.texts.last?.text
        #expect(rules?.transcript.text == "um hello there")
        #expect(rules?.cleanedText == "hello there")
        #expect(rules?.cleanupModel == "rules")
        #expect(rig.cleanup.calls == 1)
    }

    @Test func historyGetsNoCleanupModelWithCleanupOff() async {
        let history = HistoryTexts()
        let rig = DictationRig(history: history.sink)
        rig.cleanupSettings.enabled = false
        rig.speech.setDefaultText("um hello there")
        rig.controller.startListening()
        await dictate(rig)
        #expect(await eventually { history.texts.count == 1 })
        #expect(history.texts.first?.text.cleanedText == "um hello there")
        #expect(history.texts.first?.text.cleanupModel == nil)
        #expect(history.texts.first?.text.cleanupMilliseconds == nil)
    }

    /// Paste Last pastes the cleaned text unless Undo AI Edit chose the raw words (add-dictation-history D7).
    @Test func pasteLastFollowsUndoAIEdit() async throws {
        rig.speech.setDefaultText("um hello there")
        rig.cleanup.answer(.text("Hello there."))
        controller.startListening()
        await dictate()
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Notes") })
        let id = try #require(controller.lastTranscript?.sessionID)
        controller.replaceLastTranscript(id: id, text: "um hello there")
        controller.pasteLast()
        #expect(await eventually { rig.world.snapshot.value.value == "Hi Hello there.um hello there" })
        controller.replaceLastTranscript(id: id, text: "Hello there.")
        #expect(controller.lastTranscript?.text == "Hello there.")
        #expect(controller.lastTranscript?.rawText == "um hello there")
    }

    @Test func theSettledSignalNamesTheCleanupModel() async {
        let log = SignalLog(controller.signals())
        rig.speech.setDefaultText("um hello there")
        rig.cleanup.answer(.text("Hello there."))
        controller.startListening()
        await dictate()
        #expect(await eventually { log.cleanupModels == [ModelRegistry.s1MiniQ4KM.id] })
        rig.frontmost = Self.terminal
        await dictate()
        #expect(await eventually { log.cleanupModels == [ModelRegistry.s1MiniQ4KM.id, nil] })
    }

    /// Holds the clock until the hung model request is in flight, then passes its deadline and grace.
    private func passTheCleanupDeadline() async -> Bool {
        await passTheCleanupDeadline(rig)
    }

    /// The same on another rig.
    private func passTheCleanupDeadline(_ rig: DictationRig) async -> Bool {
        guard await eventually({ rig.cleanup.calls == 1 }) else { return false }
        return await eventually {
            rig.advance(.milliseconds(50))
            return rig.cleanup.calls == 1 && rig.controller.lastOutcome != nil
        }
    }

    /// The focus moves while a toggle dictation's model request runs: the words are held, not pasted into the new
    /// app (review finding 2).
    @Test func aFocusChangeDuringCleanupHoldsAToggleDictation() async {
        rig.speech.setDefaultText("um hello there")
        rig.cleanup.answer(.hang)
        controller.startListening()
        controller.shortcutPressed(.toggleDictation)
        #expect(await rig.waitFor(isListening(.toggle)))
        #expect(await eventually { controller.target?.app == DictationRig.notes })
        controller.shortcutPressed(.toggleDictation)
        #expect(await eventually { rig.cleanup.calls == 1 })
        rig.frontmost = DictationRig.mail
        #expect(await passTheCleanupDeadline())
        #expect(controller.lastOutcome == .failed(.notInserted(.focusChanged, appName: "Notes")))
        #expect(rig.world.snapshot.value.value == "Hi ")
    }

    /// The focus moves to a terminal while a push-to-talk dictation's model request runs: the words are cleaned
    /// again for the terminal, so no newline reaches the shell (review finding 2).
    @Test func aFocusChangeToATerminalDuringCleanupSendsNoNewline() async {
        rig.ax.setFocus(focus(.native, token: 9, window: 300), pid: Self.terminal.pid)
        rig.speech.setDefaultText("first line new line second line")
        rig.cleanup.answer(.hang)
        controller.startListening()
        await dictate()
        #expect(await eventually { rig.cleanup.calls == 1 })
        rig.frontmost = Self.terminal
        #expect(await passTheCleanupDeadline())
        #expect(controller.lastOutcome.map { if case .inserted = $0 { true } else { false } } == true)
        #expect(!rig.world.snapshot.value.value.contains("\n"))
        #expect(rig.world.snapshot.value.value.hasSuffix("second line"))
    }

    @Test func aFillerOnlyDictationInsertsNothing() async {
        let log = SignalLog(controller.signals())
        rig.speech.setDefaultText("um uh")
        controller.startListening()
        await dictate()
        #expect(await eventually { log.settled.map(\.outcome) == [.failed(.nothingHeard)] })
        #expect(rig.world.snapshot.value.value == "Hi ")
        #expect(controller.lastTranscript == nil)
    }

    /// A filler-only dictation cleans to nothing: history gets the raw words as its text, so Dictations shows them
    /// and offers no Undo AI Edit (D11; develop integration review findings 1 and 2).
    @Test func aFillerOnlyDictationGivesHistoryTheRawWords() async {
        let history = HistoryTexts()
        let rig = DictationRig(history: history.sink)
        rig.speech.setDefaultText("um uh")
        rig.controller.startListening()
        await dictate(rig)
        #expect(await eventually { history.settled == [.failed(.nothingHeard)] })
        #expect(history.texts.count == 1)
        let text = history.texts.first?.text
        #expect(text?.transcript.text == "um uh")
        #expect(text?.cleanedText == "um uh")
        #expect(text?.cleanupModel == "rules")
        #expect(rig.world.snapshot.value.value == "Hi ")
    }

    /// Esc after 300 ms cleans the words before history gets them; a filler-only result keeps the raw words and
    /// leaves Paste Last empty.
    @Test func aCancelledDictationCleansBeforeHistory() async {
        let history = HistoryTexts()
        let rig = DictationRig(history: history.sink)
        rig.speech.setDefaultText("um hello there")
        rig.cleanup.answer(.text("Hello there."))
        rig.controller.startListening()
        rig.controller.shortcutPressed(.toggleDictation)
        #expect(await rig.waitFor(isListening(.toggle)))
        rig.advance(.seconds(3))
        rig.escape()
        #expect(await eventually { history.settled == [.cancelled] })
        #expect(history.texts.first?.text.transcript.text == "um hello there")
        #expect(history.texts.first?.text.cleanedText == "Hello there.")
        #expect(history.texts.first?.text.cleanupModel == "s1-mini-q4km")
        #expect(rig.controller.lastTranscript?.text == "Hello there.")

        rig.speech.setDefaultText("um uh")
        #expect(await rig.waitForIdle())
        rig.controller.shortcutPressed(.toggleDictation)
        #expect(await rig.waitFor(isListening(.toggle)))
        rig.advance(.seconds(3))
        rig.escape()
        #expect(await eventually { history.settled == [.cancelled, .cancelled] })
        #expect(history.texts.last?.text.transcript.text == "um uh")
        #expect(history.texts.last?.text.cleanedText == "um uh")
        #expect(rig.controller.lastTranscript?.text == "Hello there.")
        #expect(rig.world.snapshot.value.value == "Hi ")
    }

    @Test func aFillerOnlyDictationKeepsThePreviousForPasteLast() async {
        rig.speech.setDefaultText("hello there")
        controller.startListening()
        await dictate()
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Notes") })
        // The outcome timer is scheduled before the clock moves.
        #expect(await eventually { rig.clock.sleepers == 1 })
        rig.advance(.seconds(2))
        #expect(await rig.waitForIdle())
        rig.speech.setDefaultText("um uh")
        await dictate()
        #expect(await rig.waitFor { $0 == .failed(.nothingHeard) })
        #expect(controller.lastTranscript?.rawText == "hello there")
        let before = rig.world.snapshot.value.value
        let last = controller.lastTranscript?.text ?? ""
        #expect(!last.isEmpty)
        controller.pasteLast()
        #expect(await eventually { rig.world.snapshot.value.value == before + last })
    }

    /// A web leaf rebuilt in the same window while the model request runs is the same target: one model request,
    /// and the words are inserted (review finding 2, second round).
    @Test func aWebLeafReplacedDuringCleanupAsksTheModelOnce() async {
        rig.ax.setFocus(focus(.web, token: 5, window: 9), pid: DictationRig.notes.pid)
        rig.speech.setDefaultText("um hello there")
        rig.cleanup.answer(.hang)
        controller.startListening()
        await dictate()
        #expect(await eventually { rig.cleanup.calls == 1 })
        rig.ax.setFocus(focus(.web, token: 6, window: 9), pid: DictationRig.notes.pid)
        #expect(await passTheCleanupDeadline())
        #expect(rig.cleanup.calls == 1)
        #expect(controller.lastOutcome.map { if case .inserted = $0 { true } else { false } } == true)
        #expect(rig.world.snapshot.value.value.hasSuffix("hello there"))
    }

    @Test func aCancelledSessionKeepsTheCleanedText() async {
        let log = SignalLog(controller.signals())
        rig.speech.setDefaultText("um hello there")
        rig.cleanup.answer(.text("Hello there."))
        controller.startListening()
        controller.shortcutPressed(.toggleDictation)
        #expect(await rig.waitFor(isListening(.toggle)))
        rig.advance(.seconds(3))
        rig.escape()
        #expect(await eventually { log.settled.map(\.outcome) == [.cancelled] })
        #expect(await eventually { controller.lastTranscript?.cancelled == true })
        #expect(controller.lastTranscript?.text == "Hello there.")
        #expect(controller.lastTranscript?.rawText == "um hello there")
        #expect(rig.world.snapshot.value.value == "Hi ")
    }

    /// One push-to-talk dictation into `app`; the caret reads it made.
    private func caretReads(into app: FrontmostApp = DictationRig.notes) async -> Int {
        rig.ax.setCaretContext(CaretContext(before: "Hi ", after: "", elementToken: ""))
        rig.frontmost = app
        controller.startListening()
        await dictate()
        #expect(await rig.waitFor { if case .inserted = $0 { true } else { false } })
        return rig.ax.caretReads
    }

    /// The caret context is part of the one context read (add-personalization D21): one AX read per dictation, and
    /// `AccessibilityClient` has no separate caret read.
    @Test func oneCaretReadPerSession() async {
        #expect(await caretReads() == 1)
        #expect(rig.ax.contextReads.count == 1)
        #expect(await eventually { rig.clock.sleepers == 1 })
        rig.advance(.seconds(2))
        #expect(await rig.waitForIdle())
        await dictate()
        #expect(await eventually { rig.ax.caretReads == 2 })
        #expect(rig.ax.contextReads.count == 2)
    }

    @Test func noCaretReadWhenMatchingTheTextIsOff() async {
        rig.cleanupSettings.matchContext = false
        #expect(await caretReads() == 0)
    }

    @Test func noCaretReadWhenCleanupIsOff() async {
        rig.cleanupSettings.enabled = false
        #expect(await caretReads() == 0)
    }

    @Test func noCaretReadInATerminal() async {
        rig.ax.setFocus(focus(.native, token: 9, window: 300), pid: Self.terminal.pid)
        #expect(await caretReads(into: Self.terminal) == 0)
    }

    @Test func noCaretReadInARulesOnlyApp() async {
        rig.ax.setFocus(focus(.native, token: 10, window: 400), pid: Self.xcode.pid)
        #expect(await caretReads(into: Self.xcode) == 0)
    }

    @Test func noCaretReadInASecureField() async {
        rig.ax.setCaretContext(CaretContext(before: "Hi ", after: "", elementToken: ""))
        rig.ax.setFocus(focus(.native, secure: true), pid: DictationRig.notes.pid)
        controller.startListening()
        rig.fnDown()
        #expect(await rig.waitFor { $0 == .failed(.notInserted(.secureField, appName: nil)) })
        #expect(rig.ax.caretReads == 0)
    }

    @Test func theCaretContextShapesTheInsertedText() async {
        rig.speech.setDefaultText("The launch moved.")
        #expect(await caretReads() == 1)
        #expect(rig.world.snapshot.value.value == "Hi the launch moved.")
    }

    @Test func aCaretReadFromAnotherElementIsDiscarded() async {
        rig.speech.setDefaultText("The launch moved.")
        rig.ax.setCaretContext(CaretContext(before: "Hi ", after: "", elementToken: ""))
        controller.startListening()
        rig.fnDown()
        #expect(await rig.waitForListening())
        #expect(await eventually { rig.ax.caretReads == 1 })
        rig.ax.setFocus(focus(.native, token: 2), pid: DictationRig.notes.pid)
        #expect(await pushToTalkTimersScheduled())
        rig.advance(.milliseconds(300))
        rig.fnUp()
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Notes") })
        #expect(rig.world.snapshot.value.value == "Hi The launch moved.")
    }

    @Test func theDoneLineCarriesTheCleanupCodesAndNoWords() {
        let raw = "um so the launch moved to friday"
        let cleaned = CleanedTranscript(
            transcript: raw, text: "So the launch moved to Friday.", route: .rules, reason: .guardTripped,
            trip: .novelWord, modelID: nil, milliseconds: 82)
        let line = DictationController.doneLine(
            mode: .pushToTalk, outcome: ("inserted", "none"), insertion: nil, engine: .ultra, audioMilliseconds: 900,
            endToInsertMilliseconds: 140, pauses: 0, cleanup: cleaned)
        #expect(line.contains("cleanup=rules cleanupReason=guardTripped cleanupTrip=novelWord cleanupMs=82"))
        let words = Set(
            (raw + " " + cleaned.text).lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init))
        let lineWords = Set(line.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init))
        #expect(words.isDisjoint(with: lineWords))
        let none = DictationController.doneLine(
            mode: .pushToTalk, outcome: ("failed", "nothingHeard"), insertion: nil, engine: nil, audioMilliseconds: 0,
            endToInsertMilliseconds: nil, pauses: 0)
        #expect(none.contains("cleanup=none cleanupReason=none cleanupTrip=none cleanupMs=none boosted=0"))
    }

    // MARK: Secure field at release (fix-secure-field-history)

    private static let refusedInNotes = DictationOutcome.failed(.notInserted(.secureField, appName: "Notes"))
    private static let refusedState = DictationState.failed(.notInserted(.secureField, appName: "Notes"))

    /// Holds Fn in the ordinary Notes field, waits until the key-down read has seen it, moves the focus to a password
    /// field in Notes and releases Fn.
    private func dictateTowardAPasswordField(_ rig: DictationRig) async {
        let reads = rig.ax.targetReads
        rig.fnDown()
        #expect(await rig.waitForListening())
        #expect(
            await eventually { rig.ax.targetReads == reads + 1 && rig.controller.target?.app == DictationRig.notes })
        rig.ax.setFocus(focus(.native, token: 2, secure: true), pid: DictationRig.notes.pid)
        #expect(await eventually { rig.clock.sleepers == 3 })
        rig.advance(.milliseconds(300))
        rig.fnUp()
    }

    /// Inserts "first note" into Notes and waits until the controller is idle again.
    private func dictateFirstNote(_ rig: DictationRig) async -> UUID? {
        rig.speech.setText("first note", forSession: 1)
        await dictate(rig)
        #expect(await rig.waitFor { $0 == .inserted(.verified, appName: "Notes") })
        #expect(await eventually { rig.clock.sleepers == 1 })
        rig.advance(.seconds(2))
        #expect(await rig.waitForIdle())
        #expect(rig.controller.lastTranscript?.text == "first note")
        return rig.controller.lastTranscript?.sessionID
    }

    /// Halo's log lines since `start`, read again off the main actor and the cooperative pool (a read takes about
    /// two seconds) until `done` holds or 60 s pass; the unified log can trail the process by a moment.
    private nonisolated static func logLines(since start: Date, until done: @Sendable ([String]) -> Bool) async
        -> [String]
    {
        let deadline = ContinuousClock.now + .seconds(60)
        while true {
            // A dispatch thread, not the cooperative pool: the read blocks for its whole length.
            let lines = await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .utility).async { continuation.resume(returning: readLog(since: start)) }
            }
            if done(lines) || ContinuousClock.now >= deadline { return lines }
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    /// Filters in Swift: an `NSPredicate` on the subsystem makes the read many times slower.
    private nonisolated static func readLog(since start: Date) -> [String] {
        guard let store = try? OSLogStore(scope: .currentProcessIdentifier),
            let entries = try? store.getEntries(at: store.position(date: start))
        else { return [] }
        return entries.compactMap { entry in
            guard let log = entry as? OSLogEntryLog, log.subsystem == HaloLog.subsystem else { return nil }
            return log.composedMessage
        }
    }

    /// A done line for a release-time refusal of `audioMs` milliseconds of audio.
    private nonisolated static func isRefusalDoneLine(_ line: String, audioMs: Int) -> Bool {
        line.hasPrefix("dictation done mode=pushToTalk outcome=notInserted reason=secureField route=none")
            && line.contains(" audioMs=\(audioMs) ") && line.contains(" cleanup=none ")
    }

    @Test func secureFieldAtReleaseKeepsNothing() async {
        let history = HistoryTexts()
        let rig = DictationRig(history: history.sink)
        rig.controller.startListening()
        await dictateTowardAPasswordField(rig)
        #expect(await rig.waitFor { $0 == Self.refusedState })
        #expect(rig.controller.lastOutcome == Self.refusedInNotes)
        #expect(await eventually { history.discarded.count == 1 })
        #expect(history.began.count == 1)
        #expect(history.discarded == history.began)
        #expect(history.audio > 0)
        #expect(history.texts.isEmpty)
        #expect(history.settled.isEmpty)
        #expect(rig.cleanup.requests.isEmpty)
        #expect(rig.controller.lastTranscript == nil)
        #expect(rig.world.snapshot.value.value == "Hi ")
        #expect(rig.world.snapshot.clip == .user)
        // With no last transcript, Paste Last queues nothing and Copy Last copies nothing.
        rig.controller.shortcutPressed(.pasteLastTranscript)
        rig.controller.shortcutPressed(.copyLastTranscript)
        #expect(rig.world.snapshot.value.value == "Hi ")
        #expect(rig.world.snapshot.clip == .user)
    }

    @Test func aRefusedDictationLeavesThePreviousLastTranscript() async {
        let history = HistoryTexts()
        let rig = DictationRig(history: history.sink)
        rig.controller.startListening()
        let first = await dictateFirstNote(rig)
        rig.speech.setText("secret words", forSession: 2)
        await dictateTowardAPasswordField(rig)
        #expect(await rig.waitFor { $0 == Self.refusedState })
        #expect(await eventually { history.discarded.count == 1 })
        #expect(history.discarded == [history.began.last])
        #expect(history.texts.map(\.id) == [first])
        #expect(rig.controller.lastTranscript?.text == "first note")
        #expect(rig.controller.lastTranscript?.sessionID == first)
        #expect(rig.controller.lastTranscript?.cancelled == false)
        rig.controller.copyLast()
        #expect(rig.world.snapshot.clip == .plain("first note"))
    }

    @Test(arguments: [false, true])
    func aBlankDictationAtAPasswordFieldIsRefused(lateEsc: Bool) async {
        let history = HistoryTexts()
        let rig = DictationRig(history: history.sink)
        rig.controller.startListening()
        _ = await dictateFirstNote(rig)
        let previous = rig.controller.lastTranscript
        let requests = rig.cleanup.requests.count
        let log = SignalLog(rig.controller.signals())
        rig.speech.setText(" \n\t", forSession: 2)
        rig.speech.holdFinish()
        await dictateTowardAPasswordField(rig)
        #expect(await eventually { rig.speech.count("finishStart 2") == 1 && history.discarded.count == 1 })
        if lateEsc { rig.escape() }
        rig.speech.releaseFinish()

        #expect(await rig.waitFor { $0 == Self.refusedState })
        let outcomes: [DictationOutcome] = lateEsc ? [.cancelled, Self.refusedInNotes] : [Self.refusedInNotes]
        #expect(await eventually { log.settled.map(\.outcome) == outcomes })
        #expect(rig.controller.lastOutcome == Self.refusedInNotes)
        #expect(history.discarded == [history.began.last])
        #expect(history.texts.map(\.id) == [previous?.sessionID])
        #expect(rig.cleanup.requests.count == requests)
        #expect(rig.controller.lastTranscript == previous)
    }

    @Test func handsFreeEndingInAPasswordFieldIsRefusedNotHeld() async {
        let history = HistoryTexts()
        let rig = DictationRig(history: history.sink)
        rig.controller.startListening()
        rig.controller.shortcutPressed(.toggleDictation)
        #expect(await rig.waitForListening())
        #expect(await eventually { rig.ax.targetReads == 1 && rig.controller.target?.app == DictationRig.notes })
        rig.ax.setFocus(focus(.native, token: 2, secure: true), pid: DictationRig.notes.pid)
        rig.controller.shortcutPressed(.toggleDictation)
        #expect(await rig.waitFor { $0 == Self.refusedState })
        #expect(rig.controller.lastOutcome == Self.refusedInNotes)
        #expect(await eventually { history.discarded.count == 1 })
        #expect(history.texts.isEmpty)
        #expect(rig.cleanup.requests.isEmpty)
        #expect(rig.controller.lastTranscript == nil)
        #expect(rig.world.snapshot.value.value == "Hi ")
    }

    /// (a) Another element, a password field, takes focus during the model request; (b) the same field turns secure
    /// in place (the rig's Notes focus is token 1).
    @Test(arguments: [UInt64(2), 1])
    func aFieldThatTurnsSecureDuringCleanupIsRefused(token: UInt64) async {
        let history = HistoryTexts()
        let rig = DictationRig(history: history.sink)
        rig.speech.setDefaultText("um hello there")
        rig.cleanup.answer(.hang)
        rig.controller.startListening()
        await dictate(rig)
        #expect(await eventually { rig.cleanup.calls == 1 })
        rig.ax.setFocus(focus(.native, token: token, secure: true), pid: DictationRig.notes.pid)
        #expect(await passTheCleanupDeadline(rig))
        #expect(rig.cleanup.requests.count == 1)
        #expect(rig.controller.lastOutcome == Self.refusedInNotes)
        #expect(await eventually { history.discarded.count == 1 })
        #expect(history.texts.isEmpty)
        #expect(rig.controller.lastTranscript == nil)
        #expect(rig.world.snapshot.value.value == "Hi ")
    }

    @Test func secureFieldRefusalLogsNoText() async {
        let started = Date()
        let marker = "zirconquill\(UInt32.random(in: 100_000...999_999))"
        rig.speech.setDefaultText(marker)
        // 13 chunks of 100 ms: an audio length no other test uses.
        rig.microphone.chunks = 13
        controller.startListening()
        await dictateTowardAPasswordField(rig)
        #expect(await rig.waitFor { $0 == Self.refusedState })
        let lines = await Self.logLines(since: started) {
            $0.contains { Self.isRefusalDoneLine($0, audioMs: 1_300) }
        }
        #expect(lines.contains { Self.isRefusalDoneLine($0, audioMs: 1_300) })
        #expect(!lines.contains { $0.contains(marker) })
        #expect(!lines.contains { $0.contains("Notes") })
    }

    @Test func aLateEscDuringARefusalKeepsThePreviousTranscript() async {
        let started = Date()
        let history = HistoryTexts()
        let rig = DictationRig(history: history.sink)
        rig.controller.startListening()
        let first = await dictateFirstNote(rig)
        let log = SignalLog(rig.controller.signals())
        // 17 chunks of 100 ms: an audio length no other test uses.
        rig.microphone.chunks = 17
        let reads = rig.ax.targetReads
        rig.fnDown()
        #expect(await rig.waitForListening())
        #expect(await eventually { rig.ax.targetReads == reads + 1 })
        rig.ax.setFocus(focus(.native, token: 2, secure: true), pid: DictationRig.notes.pid)
        rig.ax.hold()
        #expect(await eventually { rig.clock.sleepers == 3 })
        rig.advance(.milliseconds(300))
        rig.fnUp()
        // The release read is in flight.
        #expect(await eventually { rig.ax.targetReads == reads + 2 })
        rig.escape()
        rig.ax.release()
        #expect(await eventually { history.discarded.count == 1 })
        let lines = await Self.logLines(since: started) {
            $0.contains { Self.isRefusalDoneLine($0, audioMs: 1_700) }
        }
        #expect(lines.contains { Self.isRefusalDoneLine($0, audioMs: 1_700) })
        #expect(!lines.contains { $0.contains("audioMs=1700 ") && $0.contains("outcome=cancelled") })
        // The Esc settled the session as cancelled first; the refusal replaces it.
        #expect(await eventually { log.settled.map(\.outcome) == [.cancelled, Self.refusedInNotes] })
        #expect(rig.controller.lastOutcome == Self.refusedInNotes)
        #expect(await rig.waitFor { $0 == Self.refusedState })
        #expect(history.discarded == [history.began.last])
        #expect(history.texts.map(\.id) == [first])
        #expect(rig.controller.lastTranscript?.text == "first note")
        #expect(rig.controller.lastTranscript?.cancelled == false)
        #expect(rig.controller.lastTranscript?.sessionID == first)
        #expect(rig.world.snapshot.value.value == "Hi first note")
    }

    @Test func aSecureKeyDownReadThatReturnsAfterReleaseIsRefused() async {
        let history = HistoryTexts()
        let rig = DictationRig(history: history.sink)
        rig.ax.setFocus(focus(.native, secure: true), pid: DictationRig.notes.pid)
        rig.ax.hold()
        rig.controller.startListening()
        await dictate(rig)
        #expect(await eventually { rig.ax.targetReads == 1 })
        rig.ax.setFocus(focus(.native, token: 2), pid: DictationRig.notes.pid)
        rig.ax.release()
        #expect(await rig.waitFor { $0 == Self.refusedState })
        #expect(await eventually { history.discarded.count == 1 })
        #expect(history.texts.isEmpty)
        #expect(rig.cleanup.requests.isEmpty)
        #expect(rig.controller.lastTranscript == nil)
        #expect(rig.world.snapshot.value.value == "Hi ")
    }

    /// Esc while listening finishes the words in the background; a key-down read that answers a password field only
    /// then keeps nothing.
    @Test func aSecureKeyDownReadThatReturnsAfterEscKeepsNothing() async {
        let history = HistoryTexts()
        let rig = DictationRig(history: history.sink)
        rig.ax.setFocus(focus(.native, secure: true), pid: DictationRig.notes.pid)
        rig.ax.hold()
        rig.controller.startListening()
        rig.controller.shortcutPressed(.toggleDictation)
        #expect(await rig.waitFor(isListening(.toggle)))
        #expect(await eventually { rig.ax.targetReads == 1 })
        rig.advance(.seconds(3))
        rig.escape()
        #expect(await eventually { rig.speech.count("finish ") == 1 })
        rig.ax.release()
        #expect(await eventually { history.discarded.count == 1 })
        #expect(history.texts.isEmpty)
        #expect(history.settled.isEmpty)
        #expect(rig.cleanup.requests.isEmpty)
        #expect(rig.controller.lastTranscript == nil)
        #expect(rig.world.snapshot.value.value == "Hi ")
    }

    /// An Esc while the words are still being transcribed comes before the release read; the read still runs, so a
    /// dictation that ends in a password field is refused, not cleaned and kept as a cancelled transcript.
    @Test func anEscBeforeTheReleaseReadStillRefusesAPasswordField() async {
        let started = Date()
        let history = HistoryTexts()
        let rig = DictationRig(history: history.sink)
        rig.controller.startListening()
        let first = await dictateFirstNote(rig)
        let requests = rig.cleanup.requests.count
        let log = SignalLog(rig.controller.signals())
        rig.speech.setText("secret words", forSession: 2)
        // 19 chunks of 100 ms: an audio length no other test uses.
        rig.microphone.chunks = 19
        rig.speech.holdFinish()
        await dictateTowardAPasswordField(rig)
        #expect(await eventually { rig.speech.count("finishStart 2") == 1 })
        rig.escape()
        rig.speech.releaseFinish()
        #expect(await eventually { history.discarded.count == 1 })
        let lines = await Self.logLines(since: started) {
            $0.contains { Self.isRefusalDoneLine($0, audioMs: 1_900) }
        }
        #expect(lines.contains { Self.isRefusalDoneLine($0, audioMs: 1_900) })
        #expect(await eventually { log.settled.map(\.outcome) == [.cancelled, Self.refusedInNotes] })
        #expect(rig.controller.lastOutcome == Self.refusedInNotes)
        #expect(await rig.waitFor { $0 == Self.refusedState })
        #expect(history.discarded == [history.began.last])
        #expect(history.texts.map(\.id) == [first])
        #expect(rig.cleanup.requests.count == requests)
        #expect(rig.learnedPairs.isEmpty)
        #expect(rig.controller.lastTranscript?.text == "first note")
        #expect(rig.controller.lastTranscript?.cancelled == false)
        #expect(rig.controller.lastTranscript?.sessionID == first)
        #expect(rig.world.snapshot.value.value == "Hi first note")
    }

    /// The focus moves to a password field while a hands-free dictation listens, and Esc comes before it is stopped:
    /// the focus at the Esc refuses the words while they are still being transcribed, and a transcription that then
    /// fails keeps no audio either (D15).
    @Test(arguments: [false, true])
    func anEscWhileListeningAtAPasswordFieldKeepsNothing(transcriptionFails: Bool) async {
        let history = HistoryTexts()
        let rig = DictationRig(history: history.sink)
        rig.controller.startListening()
        let first = await dictateFirstNote(rig)
        let requests = rig.cleanup.requests.count
        let log = SignalLog(rig.controller.signals())
        rig.speech.setText("secret words", forSession: 2)
        if transcriptionFails { rig.speech.holdBegin() } else { rig.speech.holdFinish() }
        let reads = rig.ax.targetReads
        rig.controller.shortcutPressed(.toggleDictation)
        #expect(await rig.waitFor(isListening(.toggle)))
        #expect(await eventually { rig.ax.targetReads == reads + 1 })
        rig.ax.setFocus(focus(.native, token: 2, secure: true), pid: DictationRig.notes.pid)
        rig.advance(.seconds(3))
        rig.escape()
        // Discarded and refused while the words are still being transcribed.
        #expect(await eventually { history.discarded.count == 1 })
        #expect(await eventually { log.settled.map(\.outcome) == [.cancelled, Self.refusedInNotes] })
        #expect(await rig.waitFor { $0 == Self.refusedState })
        #expect(rig.controller.lastOutcome == Self.refusedInNotes)
        if transcriptionFails {
            #expect(await eventually { rig.speech.beginsWaiting == 1 })
            rig.speech.releaseBegin(throwing: .noEngine(.en))
        } else {
            #expect(await eventually { rig.speech.count("finishStart 2") == 1 })
            rig.speech.releaseFinish()
            #expect(await eventually { rig.speech.count("finish ") == 2 })
        }
        // The next dictation waits for this one's transcription, so nothing of it can still be on its way.
        rig.ax.setFocus(focus(.native, token: 3), pid: DictationRig.notes.pid)
        rig.speech.setText("next note", forSession: 3)
        rig.controller.shortcutPressed(.toggleDictation)
        #expect(await rig.waitFor(isListening(.toggle)))
        #expect(await eventually { rig.ax.targetReads == reads + 3 })
        #expect(rig.controller.lastTranscript?.text == "first note")
        #expect(rig.controller.lastTranscript?.cancelled == false)
        #expect(rig.controller.lastTranscript?.sessionID == first)
        rig.controller.shortcutPressed(.toggleDictation)
        // A speech service without an engine fails the next dictation too, which keeps its own audio.
        #expect(await eventually { history.texts.count + history.untranscribed.count == 2 })
        #expect(
            history.texts.map(\.text.transcript.text)
                == (transcriptionFails ? ["first note"] : ["first note", "next note"]))
        #expect(history.discarded == [history.began[1]])
        #expect(history.untranscribed == (transcriptionFails ? [history.began[2]] : []))
        #expect(rig.cleanup.requests.count <= requests + 1)
        #expect(rig.learnedPairs.isEmpty)
    }

    /// The journal of a dictation released into a password field is discarded at key release, while the words are
    /// still being transcribed, so a quit or crash meanwhile leaves nothing for recovery (D7).
    @Test func aPasswordFieldAtReleaseIsDiscardedBeforeTranscriptionEnds() async {
        let history = HistoryTexts()
        let rig = DictationRig(history: history.sink)
        rig.speech.holdFinish()
        rig.controller.startListening()
        await dictateTowardAPasswordField(rig)
        #expect(await eventually { rig.speech.count("finishStart 1") == 1 })
        #expect(await eventually { history.discarded.count == 1 })
        #expect(history.discarded == history.began)
        #expect(rig.controller.lastOutcome == nil)
        rig.speech.releaseFinish()
        #expect(await rig.waitFor { $0 == Self.refusedState })
        #expect(rig.controller.lastOutcome == Self.refusedInNotes)
        #expect(history.discarded.count == 1)
        #expect(history.texts.isEmpty)
        #expect(rig.cleanup.requests.isEmpty)
        #expect(rig.controller.lastTranscript == nil)
        #expect(rig.world.snapshot.value.value == "Hi ")
    }

    /// The focus moves to an ordinary field in Mail during the model request, so push-to-talk cleans again for Mail;
    /// a password field in Mail during that second request refuses the words.
    @Test func aPasswordFieldDuringTheSecondCleanupIsRefused() async {
        let history = HistoryTexts()
        let rig = DictationRig(history: history.sink)
        rig.speech.setDefaultText("um hello there")
        rig.cleanup.answer(.hang)
        rig.controller.startListening()
        await dictate(rig)
        #expect(await eventually { rig.cleanup.calls == 1 })
        rig.frontmost = DictationRig.mail
        #expect(
            await eventually {
                rig.advance(.milliseconds(50))
                return rig.cleanup.calls == 2
            })
        rig.ax.setFocus(focus(.native, token: 8, window: 200, secure: true), pid: DictationRig.mail.pid)
        #expect(
            await eventually {
                rig.advance(.milliseconds(50))
                return rig.controller.lastOutcome != nil
            })
        #expect(rig.cleanup.requests.count == 2)
        #expect(rig.controller.lastOutcome == .failed(.notInserted(.secureField, appName: "Mail")))
        #expect(await eventually { history.discarded.count == 1 })
        #expect(history.texts.isEmpty)
        #expect(rig.controller.lastTranscript == nil)
        #expect(rig.world.snapshot.value.value == "Hi ")
    }

    /// The key-down read answers a password field only after release, and the speech service has no engine: the
    /// journaled audio is discarded, never kept to transcribe later.
    @Test func aSecureKeyDownReadWithAFailedTranscriptionKeepsNoAudio() async {
        let history = HistoryTexts()
        let rig = DictationRig(history: history.sink)
        rig.microphone.chunks = 20
        rig.speech.holdBegin()
        rig.ax.setFocus(focus(.native, secure: true), pid: DictationRig.notes.pid)
        rig.ax.hold()
        rig.controller.startListening()
        rig.controller.shortcutPressed(.toggleDictation)
        #expect(await rig.waitForListening())
        #expect(await eventually { history.audio == 20 && rig.speech.beginsWaiting == 1 && rig.ax.targetReads == 1 })
        rig.speech.releaseBegin(throwing: .noEngine(.en))
        rig.controller.shortcutPressed(.toggleDictation)
        rig.ax.setFocus(focus(.native, token: 2), pid: DictationRig.notes.pid)
        rig.ax.release()
        #expect(await rig.waitFor { $0 == Self.refusedState })
        #expect(await eventually { history.discarded.count == 1 })
        #expect(history.untranscribed.isEmpty)
        #expect(history.texts.isEmpty)
        #expect(rig.controller.lastTranscript == nil)
    }

    /// Halo's own window takes the words where its focus is when they are written, so a password field focused after
    /// the release reads (key-down, the release check and delivery's read) is refused before history and Paste Last
    /// get them (D14).
    @Test func aPasswordFieldFocusedInHaloAfterTheReleaseReadsIsRefused() async {
        let history = HistoryTexts()
        let rig = DictationRig(history: history.sink)
        let view = NSTextView()
        let field = NSSecureTextField()
        let editor = OwnWindowInsertionTests.fieldEditor(editing: field)
        rig.ownTextView = view
        rig.nextOwnTextView = (3, editor)
        rig.frontmost = DictationRig.halo
        rig.controller.startListening()
        await dictate(rig)
        #expect(await rig.waitFor { $0 == .failed(.notInserted(.secureField, appName: "Halo")) })
        #expect(await eventually { history.discarded.count == 1 })
        #expect(rig.ownTextView === editor)
        #expect(history.discarded == history.began)
        #expect(history.texts.isEmpty)
        #expect(history.settled.isEmpty)
        #expect(rig.controller.lastTranscript == nil)
        #expect(view.string.isEmpty)
        #expect(editor.string.isEmpty)
        #expect(rig.world.snapshot.clip == .user)
    }

    /// The same after Esc while listening: the background finish fails, and the late secure read keeps no audio.
    @Test func aSecureKeyDownReadWithAFailedTranscriptionAfterEscKeepsNoAudio() async {
        let history = HistoryTexts()
        let rig = DictationRig(history: history.sink)
        rig.microphone.chunks = 20
        rig.speech.holdBegin()
        rig.ax.setFocus(focus(.native, secure: true), pid: DictationRig.notes.pid)
        rig.ax.hold()
        rig.controller.startListening()
        rig.controller.shortcutPressed(.toggleDictation)
        #expect(await rig.waitFor(isListening(.toggle)))
        #expect(await eventually { history.audio == 20 && rig.speech.beginsWaiting == 1 && rig.ax.targetReads == 1 })
        rig.advance(.seconds(3))
        rig.escape()
        rig.speech.releaseBegin(throwing: .noEngine(.en))
        rig.ax.release()
        #expect(await eventually { history.discarded.count == 1 })
        #expect(history.untranscribed.isEmpty)
        #expect(history.texts.isEmpty)
        #expect(rig.controller.lastTranscript == nil)
    }
}

extension DictationState {
    fileprivate var isListeningHandsFree: Bool {
        if case .listening(.handsFree, _) = self { true } else { false }
    }

    fileprivate var isListeningToggle: Bool {
        if case .listening(.toggle, _) = self { true } else { false }
    }

    fileprivate var isFinalizing: Bool {
        if case .finalizing = self { true } else { false }
    }
}
