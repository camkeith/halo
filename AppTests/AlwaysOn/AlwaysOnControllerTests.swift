import Foundation
import HaloCore
import HaloPlatform
import Testing

@testable import Halo

/// Always-on's Recording, Paused and Off (add-always-on D4 to D6, D10, tasks 5.1, 5.10 and 5.12) over fakes.
@MainActor @Suite struct AlwaysOnControllerTests {
    // MARK: Starting (D5)

    @Test func withoutConsentTheSheetOpensAndNothingStarts() async {
        let rig = AlwaysOnRig(consented: false)
        rig.controller.turnOn(from: .shortcut)
        await rig.settle()
        #expect(rig.consents.count == 1)
        #expect(rig.controller.state == .off)
        #expect(rig.recorders.isEmpty)
        #expect(rig.toasts.isEmpty)
        #expect(!rig.settings.isOn)
    }

    @Test func agreeingRecordsTheVersionAndTheTimeAndTurnsOn() async {
        let rig = AlwaysOnRig(consented: false)
        rig.controller.turnOn(from: .shortcut)
        rig.consents.first?()
        await rig.settle()
        #expect(rig.settings.consentVersion == AlwaysOnConsentText.version)
        #expect(rig.settings.consentAt == Date(timeIntervalSince1970: 1_000))
        #expect(rig.controller.state == .recording)
        #expect(rig.recorders.map(\.calls) == [[.start]])
        #expect(rig.log == ["alwaysOn state=recording reasons= source=shortcut"])
    }

    @Test func laterUseTurnsOnWithOneActionAndOneToast() async {
        let rig = await AlwaysOnRig.recording()
        #expect(rig.consents.isEmpty)
        #expect(rig.toasts.map(\.title) == ["Always-on is on"])
        #expect(rig.toasts.map(\.detail) == [nil])
        rig.controller.turnOn(from: .menu)
        await rig.settle()
        #expect(rig.recorders.count == 1, "A second turn-on made another recorder")
    }

    /// The Terms come before the notice, and new Terms hold a stored On until they are accepted.
    @Test func withoutTheTermsNothingStarts() async {
        let rig = AlwaysOnRig(prepare: {
            $0.markRunning()
            $0.markCleanExit()
        })
        rig.termsAccepted = false
        rig.controller.restore()
        rig.controller.turnOn(from: .settings)
        await rig.settle()
        #expect(rig.controller.state == .off)
        #expect(rig.termsAsked == 1)
        #expect(rig.recorders.isEmpty)
        #expect(rig.settings.isOn, "Waiting for the Terms turned it off")
        rig.termsAccepted = true
        rig.controller.restore()
        #expect(rig.controller.state == .recording)
    }

    // MARK: Off and Pause (D4, D6)

    @Test func offDropsTheDemandBeforeAnythingElseAndStopsAtTheClick() async {
        let rig = await AlwaysOnRig.recording()
        rig.hostNow = 7_000
        rig.controller.turnOff(from: .menu)
        #expect(rig.order.all == ["start 1", "drop"], "The demand went on after Off returned")
        rig.hostNow = 9_000
        await rig.settle()
        #expect(rig.recorders[0].calls == [.start, .stop(7_000, signalsDelivered: true)])
        #expect(rig.controller.state == .off)
        #expect(!rig.settings.isOn)
        #expect(rig.settings.ranCleanly)
        #expect(rig.toasts.last?.title == "Always-on is off")
    }

    /// Off a moment after On, before the serial path reached the recorder.
    @Test func offBeforeTheRecorderStartedNeverOpensTheMicrophone() async {
        let rig = AlwaysOnRig()
        rig.controller.turnOn(from: .menu)
        rig.controller.turnOff(from: .menu)
        await rig.settle()
        #expect(!rig.recorders[0].calls.contains(.start))
    }

    @Test func pauseStopsAndResumeStartsANewRecorder() async {
        let rig = await AlwaysOnRig.recording()
        rig.controller.pause(from: .settings)
        #expect(rig.controller.state.words == "Paused")
        #expect(rig.settings.ownerPaused)
        #expect(rig.toasts.last?.title == "Always-on is paused")
        #expect(rig.toasts.last?.primary == nil)
        rig.controller.resume(from: .settings)
        await rig.settle()
        #expect(rig.controller.state == .recording)
        #expect(!rig.settings.ownerPaused)
        #expect(rig.order.all == ["start 1", "drop", "stop 1", "start 2"])
        #expect(rig.retired == 1, "The Paused toast outlived the pause")
    }

    @Test func thePauseShortcutDoesNothingWhileOff() async {
        let rig = AlwaysOnRig()
        rig.controller.togglePause(from: .shortcut)
        rig.controller.resume(from: .shortcut)
        await rig.settle()
        #expect(rig.controller.state == .off)
        #expect(rig.recorders.isEmpty)
        #expect(rig.log.isEmpty)
    }

    /// The scenario "Pause during a meeting": the owner's pause outlives the meeting's.
    @Test func aPauseDuringAMeetingStaysAfterIt() async {
        let rig = await AlwaysOnRig.recording()
        rig.controller.meetingActivityChanged(.recording("m"))
        rig.controller.togglePause(from: .shortcut)
        rig.controller.meetingActivityChanged(.idle)
        await rig.settle()
        #expect(rig.controller.state == .paused([.owner]))
        #expect(rig.recorders.count == 1)
        rig.controller.togglePause(from: .shortcut)
        #expect(rig.controller.state == .recording)
    }

    // MARK: Relaunch (D4)

    @Test func aCleanRelaunchRecordsAgainWithoutAsking() async {
        let rig = AlwaysOnRig(prepare: {
            $0.markRunning()
            $0.markCleanExit()
        })
        rig.controller.restore()
        await rig.settle()
        #expect(rig.controller.state == .recording)
        #expect(!rig.settings.ranCleanly, "A crash after this launch would read as a clean exit")
        #expect(rig.toasts.isEmpty)
        #expect(rig.log == ["alwaysOn state=recording reasons= source=launch"])
    }

    @Test func aCleanRelaunchKeepsTheOwnersPauseQuietly() async {
        let rig = AlwaysOnRig(prepare: {
            $0.markRunning()
            $0.setOwnerPaused(true)
            $0.markCleanExit()
        })
        rig.controller.restore()
        await rig.settle()
        #expect(rig.controller.state == .paused([.owner]))
        #expect(rig.recorders.isEmpty)
        #expect(rig.toasts.isEmpty)
    }

    /// Killed while it recorded, and killed while a meeting had paused it: both wait for a click on Resume.
    @Test(arguments: [false, true])
    func afterACrashOnlyAClickResumes(duringMeeting: Bool) async {
        let earlier = await AlwaysOnRig.recording()
        if duringMeeting { earlier.controller.meetingActivityChanged(.recording("m")) }
        #expect(!earlier.settings.ranCleanly)

        let rig = AlwaysOnRig(prepare: { $0.markRunning() })
        rig.controller.restore()
        await rig.settle()
        #expect(rig.controller.state == .paused([.restartNeedsResume]))
        #expect(rig.recorders.isEmpty)
        let toast = rig.toasts.first
        #expect(toast?.detail == "Paused after Halo quit unexpectedly")
        #expect(toast?.primary?.title == "Resume")

        rig.controller.togglePause(from: .shortcut)
        #expect(rig.controller.state == .paused([.restartNeedsResume]), "A shortcut lifted the wait for a click")

        #expect(toast?.primary?.perform() == true)
        await rig.settle()
        #expect(rig.controller.state == .recording)
        #expect(toast?.primary?.perform() == false, "The toast's Resume ran twice")
    }

    /// Halo goes away: asked first, as Quit and a restart of the Mac do, or only told.
    private static func quit(_ rig: AlwaysOnRig, asked: Bool) {
        if asked { _ = rig.controller.terminate {} }
        rig.controller.applicationWillTerminate()
    }

    /// Quitting is no answer to "Paused after Halo quit unexpectedly": the next launch waits for Resume again.
    @Test(arguments: [true, false])
    func quittingBeforeResumeWaitsForItAgain(asked: Bool) async {
        let crashed = AlwaysOnRig(prepare: { $0.markRunning() })
        crashed.controller.restore()
        await crashed.settle()
        Self.quit(crashed, asked: asked)

        let next = AlwaysOnRig(after: crashed)
        next.controller.restore()
        await next.settle()
        #expect(next.controller.state == .paused([.restartNeedsResume]), "It records though nobody clicked Resume")
        #expect(next.recorders.isEmpty)
        #expect(next.toasts.first?.primary?.title == "Resume")

        next.controller.resume(from: .settings)
        await next.settle()
        Self.quit(next, asked: asked)
        let last = AlwaysOnRig(after: next)
        last.controller.restore()
        #expect(last.controller.state == .recording, "The wait came back after Resume and a clean exit")
    }

    /// New Terms hold a stored On before the way the last run ended was read, so a quit must leave it as it is.
    @Test(arguments: [true, false], [true, false])
    func quittingBeforeTheTermsKeepsHowTheLastRunEnded(crashed: Bool, asked: Bool) async {
        let waiting = AlwaysOnRig(prepare: {
            $0.markRunning()
            if !crashed { $0.markCleanExit() }
        })
        waiting.termsAccepted = false
        waiting.controller.restore()
        #expect(waiting.controller.state == .off)
        Self.quit(waiting, asked: asked)

        let next = AlwaysOnRig(after: waiting)
        next.controller.restore()
        await next.settle()
        #expect(next.controller.state == (crashed ? .paused([.restartNeedsResume]) : .recording))
    }

    /// The consent text changed while Always-on was on (D5): nothing records under the old one, and On waits for the
    /// sheet.
    @Test func aRelaunchWithoutConsentToThisTextWaitsForTheSheet() async {
        let rig = AlwaysOnRig(
            consented: false,
            prepare: {
                $0.markRunning()
                $0.markCleanExit()
            })
        rig.controller.restore()
        await rig.settle()
        #expect(rig.controller.state == .off)
        #expect(rig.recorders.isEmpty)
        #expect(rig.settings.isOn, "Waiting for consent turned it off")
        rig.controller.turnOn(from: .settings)
        rig.consents.first?()
        await rig.settle()
        #expect(rig.controller.state == .recording)
    }

    @Test func offStaysOffAtLaunch() async {
        let rig = AlwaysOnRig()
        rig.controller.restore()
        await rig.settle()
        #expect(rig.controller.state == .off)
        #expect(rig.log.isEmpty)
        #expect(!rig.environment.isStarted)
    }

    // MARK: Automatic pauses (D4)

    @Test func aMeetingPausesAndTheEndResumes() async {
        let rig = await AlwaysOnRig.recording()
        let toasts = rig.toasts.count
        for activity in [MeetingActivity.recording("m"), .paused("m")] {
            rig.controller.meetingActivityChanged(activity)
            #expect(rig.controller.state.words == "Paused during your meeting")
        }
        rig.controller.meetingActivityChanged(.processing("m"))
        await rig.settle()
        #expect(rig.controller.state == .recording)
        #expect(rig.recorders.count == 2)
        #expect(rig.toasts.count == toasts, "A meeting's pause posted a toast")
        #expect(rig.announced == ["Always-on is paused during your meeting", "Always-on is on"])
    }

    @Test func aCallPausesOnlyOnSpeakersAndFollowsTheRoute() async {
        let rig = await AlwaysOnRig.recording()
        var call = CallActivity.idle
        call.inputAndOutput = [
            AudioProcess(objectID: 1, pid: 1, bundleID: "test.call", runsInput: true, runsOutput: true)
        ]
        call.headphones = true
        rig.controller.callActivityChanged(call)
        #expect(rig.controller.state == .recording)
        rig.controller.outputRouteChanged(headphones: false)
        #expect(rig.controller.state.words == "Paused during a call on speakers")
        rig.controller.outputRouteChanged(headphones: true)
        #expect(rig.controller.state == .recording)
        call.headphones = false
        rig.controller.callActivityChanged(call)
        #expect(rig.controller.state == .paused([.callOnSpeakers]))
        rig.controller.callActivityChanged(.idle)
        #expect(rig.controller.state == .recording)
    }

    /// Off then On again: the second turn-on must still hear the lock. A cancelled loop over the environment's one
    /// stream would finish it.
    @Test func aLockPausesAlsoAfterOffAndOn() async {
        let rig = await AlwaysOnRig.recording()
        rig.controller.turnOff(from: .menu)
        rig.controller.turnOn(from: .menu)
        rig.environment.handle(.locked(true))
        #expect(await eventually { rig.controller.state == .paused([.locked]) })
        rig.environment.handle(.locked(false))
        #expect(await eventually { rig.controller.state == .recording })
    }

    /// N7: the demand is gone as the sleep notification returns, and a wake into the lock screen never records.
    @Test func sleepDropsTheDemandAtOnceAndAWakeIntoTheLockScreenStaysPaused() async {
        let rig = await AlwaysOnRig.recording()
        rig.controller.systemWillSleep()
        #expect(rig.order.all.last == "drop")
        #expect(rig.controller.state == .paused([.asleep]))
        rig.session.locked = true
        rig.environment.handle(.asleep(false))
        #expect(await eventually { rig.controller.state == .paused([.locked]) })
        await rig.settle()
        #expect(rig.recorders.count == 1, "The microphone opened between the wake and the lock")
        #expect(!rig.log.contains("alwaysOn state=recording reasons= source=automatic"))
    }

    /// N8: a Bluetooth microphone chosen in Halo pauses before macOS reports any device change.
    @Test func choosingABluetoothMicrophonePausesAtOnce() async {
        let rig = await AlwaysOnRig.recording()
        rig.input = AlwaysOnRig.bluetooth
        rig.controller.microphoneSelectionChanged()
        #expect(rig.controller.state == .paused([.bluetoothMicrophone]))
        rig.input = AlwaysOnRig.builtIn
        rig.controller.microphoneSelectionChanged()
        #expect(rig.controller.state == .recording)
    }

    @Test func aLostMicrophonePausesAndANewDeviceResumes() async {
        let rig = await AlwaysOnRig.recording()
        rig.controller.microphoneLost()
        #expect(rig.controller.state.words == "Paused: no microphone")
        #expect(rig.toasts.last?.title == "Always-on is paused")
        #expect(rig.toasts.last?.detail == "No microphone")
        rig.environment.handle(.devicesChanged)
        #expect(await eventually { rig.controller.state == .recording })
    }

    /// A microphone that refuses to start is one toast, however often Halo tries again.
    @Test func aMicrophoneThatCannotStartIsToldOnce() async {
        let rig = AlwaysOnRig()
        rig.refusesToStart = true
        rig.controller.turnOn(from: .menu)
        await rig.settle()
        #expect(rig.controller.state == .paused([.microphoneUnavailable]))
        #expect(rig.log.contains("alwaysOn failed reason=start"))
        #expect(rig.toasts.map(\.detail) == [nil, "No microphone"])
        for tries in 2...3 {
            rig.environment.handle(.activated)
            #expect(await eventually { rig.recorders.count == tries })
            #expect(await eventually { rig.controller.state == .paused([.microphoneUnavailable]) })
        }
        #expect(rig.toasts.count == 2, "Each failed try posted another toast")
        rig.refusesToStart = false
        rig.environment.handle(.activated)
        #expect(await eventually { rig.controller.state == .recording })
        await rig.settle()
        rig.controller.microphoneLost()
        #expect(rig.toasts.count == 3, "A new loss after it worked again was not told")
    }

    /// Turned on while something already pauses it: one toast says both.
    @Test func turningOnWhilePausedSaysWhyItDoesNotRecord() async {
        let rig = AlwaysOnRig()
        rig.freeSpace = 1_000_000_000
        rig.controller.turnOn(from: .menu)
        await rig.settle()
        #expect(rig.controller.state == .paused([.diskLow]))
        #expect(rig.recorders.isEmpty)
        #expect(rig.toasts.count == 1)
        #expect(rig.toasts.last?.title == "Always-on is on")
        #expect(rig.toasts.last?.detail == "Paused: your Mac is almost out of space")
    }

    // MARK: Speech recognition (D4, D7)

    /// Nothing serves the language: no recorder is made, so nothing is stored. It records once one is ready, and a
    /// launch that only waits for its models says nothing for 30 s.
    @Test func withNoEngineNothingRecordsUntilOneIsReady() async {
        let rig = AlwaysOnRig(prepare: {
            $0.markRunning()
            $0.markCleanExit()
        })
        rig.speechReady = false
        rig.controller.restore()
        await rig.settle()
        #expect(rig.controller.state.words == "Paused: speech recognition isn't ready")
        #expect(rig.recorders.isEmpty)
        #expect(rig.library.calls.isEmpty)
        #expect(rig.toasts.isEmpty)

        for _ in 0..<2 {
            #expect(await eventually { rig.retry.sleepers == 1 })
            rig.retry.advance(by: .seconds(30))
        }
        #expect(await eventually { rig.toasts.count == 1 && rig.retry.sleepers == 1 })
        #expect(rig.toasts.map(\.detail) == ["Speech recognition isn't ready"])

        rig.speechReady = true
        rig.controller.speechReadinessChanged()
        await rig.settle()
        #expect(rig.controller.state == .recording)
        #expect(rig.recorders.count == 1)
        #expect(rig.retired == 1)
    }

    @Test func aLanguageNothingServesPausesARecordingAtOnce() async {
        let rig = await AlwaysOnRig.recording()
        rig.speechReady = false
        rig.controller.speechReadinessChanged()
        #expect(rig.controller.state == .paused([.speechUnavailable]))
        #expect(rig.order.all.last == "drop")
    }

    @Test func aLostVoiceDetectorIsTriedAgainAndToldOnceUntilItWorked() async {
        let rig = await AlwaysOnRig.recording()
        rig.recorders[0].report(.speechUnavailable)
        #expect(await eventually { rig.controller.state == .paused([.speechUnavailable]) })
        #expect(rig.log.contains("alwaysOn failed reason=speech"))
        #expect(rig.log.last == "alwaysOn state=paused reasons=speechUnavailable source=recorder")
        #expect(rig.toasts.count == 2)

        #expect(await eventually { rig.retry.sleepers == 1 })
        rig.retry.advance(by: .seconds(30))
        #expect(await eventually { rig.recorders.count == 2 })
        rig.recorders[1].report(.speechUnavailable)
        #expect(await eventually { rig.controller.state == .paused([.speechUnavailable]) })
        #expect(rig.toasts.count == 2, "The same failure was told twice")

        #expect(await eventually { rig.retry.sleepers == 1 })
        rig.retry.advance(by: .seconds(30))
        #expect(await eventually { rig.recorders.count == 3 })
        rig.recorders[2].report(.pieceEnded(seconds: 4))
        rig.recorders[2].report(.speechUnavailable)
        #expect(await eventually { rig.toasts.count == 3 })
    }

    // MARK: The library (D4)

    @Test func aFailedWritePausesWithOneToastUntilTheLibraryOpensAgain() async {
        let rig = await AlwaysOnRig.recording()
        rig.recorders[0].report(.journalFailed)
        #expect(await eventually { rig.controller.state.words == "Paused: Halo can't open your library" })
        #expect(rig.log.contains("alwaysOn failed reason=journal"))
        rig.controller.libraryChanged(open: false)
        #expect(rig.toasts.map(\.detail) == [nil, "Halo can't open your library"])
        rig.controller.libraryChanged(open: true)
        await rig.settle()
        #expect(rig.controller.state == .recording)
    }

    @Test func aFailureOfARecorderThatStoppedChangesNothing() async {
        let rig = await AlwaysOnRig.recording()
        rig.controller.pause(from: .menu)
        rig.controller.resume(from: .menu)
        await rig.settle()
        rig.recorders[0].report(.journalFailed)
        #expect(await eventually { rig.log.contains("alwaysOn failed reason=journal") })
        #expect(rig.controller.state == .recording)
    }

    /// Delete All while it records (D9): the open conversation ends, the deletion runs with none open, then a new
    /// recorder starts. The state never reads as anything but Recording.
    @Test func deletingEndsTheOpenConversationFirst() async {
        let rig = await AlwaysOnRig.recording()
        let order = rig.order
        await rig.controller.withConversationsClosed {
            order.note("delete")
            // A state change meanwhile must not open another conversation.
            rig.controller.meetingActivityChanged(.recording("m"))
            rig.controller.meetingActivityChanged(.idle)
            await rig.settle()
            #expect(rig.recorders.count == 1)
        }
        await rig.settle()
        #expect(order.all == ["start 1", "drop", "stop 1", "delete", "start 2"])
        #expect(rig.controller.state == .recording)
    }

    @Test func aDeletionThatFailsStillGoesOnRecording() async {
        let rig = await AlwaysOnRig.recording()
        await #expect(throws: AlwaysOnTestFailure.self) {
            try await rig.controller.withConversationsClosed { throw AlwaysOnTestFailure() }
        }
        await rig.settle()
        #expect(rig.recorders.count == 2)
    }

    // MARK: Signals (D6.6, task 5.12)

    private static func keyDown(_ id: UUID) -> DictationSignal { .keyDown(sessionID: id, uptimeNanoseconds: 1) }

    private static func settled(_ id: UUID) -> DictationSignal {
        .settled(sessionID: id, outcome: .cancelled, endToInsertMilliseconds: nil, engine: nil)
    }

    /// A key-down just before Off reaches the recorder before its stop, which can then say that it did.
    @Test func aKeyDownJustBeforeOffArrivesBeforeTheStop() async {
        let rig = await AlwaysOnRig.recording()
        let id = UUID()
        rig.hostNow = 2_000
        rig.controller.dictationSignal(Self.keyDown(id))
        rig.hostNow = 3_000
        rig.controller.turnOff(from: .menu)
        await rig.settle()
        #expect(
            rig.recorders[0].calls == [.start, .keyDown(id, at: 2_000), .stop(3_000, signalsDelivered: true)])
    }

    /// A key-down while the recorder starts waits for `start()` to return.
    @Test func noSignalReachesARecorderBeforeItsStartReturned() async {
        let rig = AlwaysOnRig()
        rig.holdsStart = true
        rig.controller.turnOn(from: .menu)
        #expect(await eventually { rig.recorders.first?.calls == [.start] })
        let id = UUID()
        rig.controller.dictationSignal(Self.keyDown(id))
        rig.controller.ownSound(.dictationPlayer, playing: true)
        try? await Task.sleep(for: .milliseconds(20))
        #expect(rig.recorders[0].calls == [.start])
        rig.recorders[0].release()
        await rig.settle()
        #expect(rig.recorders[0].calls == [.start, .keyDown(id, at: 1_000), .ownSound(true, at: 1_000)])
    }

    /// A recorder started during a dictation is told of it, with the key-down's own instant, and not of one that
    /// settled before.
    @Test func aRecorderStartedDuringADictationIsToldOfIt() async {
        let rig = await AlwaysOnRig.recording()
        let done = UUID()
        let going = UUID()
        rig.controller.dictationSignal(Self.keyDown(done))
        rig.controller.dictationSignal(Self.settled(done))
        rig.controller.pause(from: .menu)
        rig.hostNow = 5_000
        rig.controller.dictationSignal(Self.keyDown(going))
        rig.hostNow = 6_000
        rig.controller.resume(from: .menu)
        await rig.settle()
        #expect(rig.recorders[1].calls == [.start, .keyDown(going, at: 5_000)])
        rig.controller.dictationSignal(Self.settled(going))
        await rig.settle()
        #expect(rig.recorders[1].calls.last == .settled(going, at: 6_000))
    }

    /// D6.10: overlapping sounds are one, from the first start to the last stop.
    @Test func overlappingOwnSoundsKeepTheMuteUntilTheLastStop() async {
        let rig = await AlwaysOnRig.recording()
        rig.controller.ownSound(.dictationPlayer, playing: true)
        rig.controller.ownSound(.meetingPlayer, playing: true)
        rig.controller.ownSound(.dictationPlayer, playing: false)
        await rig.settle()
        #expect(rig.recorders[0].calls == [.start, .ownSound(true, at: 1_000)])
        rig.hostNow = 4_000
        rig.controller.ownSound(.meetingPlayer, playing: false)
        rig.controller.ownSound(.meetingPlayer, playing: false)
        await rig.settle()
        #expect(rig.recorders[0].calls.dropFirst(2) == [.ownSound(false, at: 4_000)])
    }

    // MARK: Words (D10)

    /// Without a presenter VoiceOver hears every change; with one, a toast is announced by the notice center.
    @Test func everyChangeIsToldOnce() async {
        let rig = AlwaysOnRig()
        rig.showsToasts = false
        rig.controller.turnOn(from: .menu)
        rig.controller.pause(from: .menu)
        rig.controller.turnOff(from: .menu)
        #expect(rig.announced == ["Always-on is on", "Always-on is paused", "Always-on is off"])
        rig.showsToasts = true
        rig.controller.turnOn(from: .menu)
        #expect(rig.announced.count == 3, "The toast and VoiceOver both said it")
    }

    // MARK: Quit (D6.8)

    @Test func quitWithNothingRecordedDoesNotWait() {
        let rig = AlwaysOnRig()
        var replies = 0
        #expect(rig.controller.terminate { replies += 1 } == .terminateNow)
        #expect(replies == 0)
    }

    @Test func quitStopsTheRecorderAndThenAnswers() async {
        let rig = await AlwaysOnRig.recording()
        var replies = 0
        #expect(rig.controller.terminate { replies += 1 } == .terminateLater)
        #expect(rig.settings.ranCleanly)
        #expect(rig.settings.isOn, "Quit turned Always-on off")
        #expect(await eventually { replies == 1 })
        #expect(rig.recorders[0].stops == 1)
        #expect(!rig.log.contains("alwaysOn drain timedOut=1"))
        // A meeting begins and ends while Halo waits for the store.
        rig.controller.meetingActivityChanged(.recording("m"))
        rig.controller.meetingActivityChanged(.idle)
        await rig.settle()
        #expect(rig.recorders.count == 1, "A recorder started while Halo quits")
    }

    /// Quitting while the owner's own pause holds is a clean exit, so the next launch is paused by the owner again and
    /// says nothing of a crash.
    @Test(arguments: [true, false]) func quittingDuringTheOwnersPauseIsACleanExit(asked: Bool) async {
        let paused = await AlwaysOnRig.recording()
        paused.controller.pause(from: .menu)
        await paused.settle()
        Self.quit(paused, asked: asked)
        #expect(paused.settings.ranCleanly)
        let next = AlwaysOnRig(after: paused)
        next.controller.restore()
        #expect(next.controller.state == .paused([.owner]))
        #expect(next.toasts.isEmpty)
    }

    /// The app goes away without waiting for the store.
    @Test func goingAwayDropsTheDemandAndIsACleanExit() async {
        let rig = await AlwaysOnRig.recording()
        #expect(!rig.settings.ranCleanly)
        rig.controller.applicationWillTerminate()
        #expect(rig.order.all == ["start 1", "drop"])
        #expect(rig.settings.ranCleanly)
        #expect(rig.settings.isOn)
    }
}
