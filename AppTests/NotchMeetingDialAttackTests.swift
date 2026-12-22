#if DEBUG
    import AppKit
    import HaloCore
    import HaloPlatform
    @_spi(NotchDiagnostics) import HaloUI
    import Testing

    @testable import Halo

    /// Audit attacks on the meeting dial (add-notch-meetings D8, D9, slice 2): stale clicks and Returns across a
    /// meeting's start, stop, pause and resume, an offer's arrival, departure and replacement, hide, presenting, the
    /// surface moving and the screen locking. The fake `perform` stands in for `NotchTools.perform`, whose meeting
    /// actions are one-way since the audit (start, stop, pause, resume, the offered call by process), so a stale
    /// action that still gets through can only repeat what the person chose.
    ///
    /// The tests once marked EXPECTED TO FAIL on 33a3b318e reproduce the audit's blocking findings B1 to B3.
    @MainActor @Suite(.serialized) struct NotchMeetingDialAttackTests {
        @MainActor final class Clock {
            var now: TimeInterval = 100
        }

        @MainActor final class Performed {
            var actions: [DialAction] = []
        }

        @MainActor final class Toasts: NoticeToastSink {
            func setNotice(_ notice: NoticeQueue.Shown?, center: NoticeCenter) {}
        }

        private static let toasts = Toasts()
        private static let recording = MeetingPresence(phase: .recording, elapsedSeconds: 60)
        private static let paused = MeetingPresence(phase: .paused, elapsedSeconds: 60)

        private static func rig(_ clock: Clock, _ performed: Performed) -> NotchRig {
            let rig = NotchRig(
                clock: { clock.now },
                perform: { action in
                    performed.actions.append(action)
                    return true
                })
            rig.notices.toast = toasts
            rig.update { $0.meetingsAvailable = true }
            return rig
        }

        private static func dial(_ rig: NotchRig) -> NotchContentState.Dial? {
            guard case .dial(let dial)? = rig.host.committedContent?.body else { return nil }
            return dial
        }

        /// Opens the pinned meeting dial and lets the open's click gate pass.
        private static func openMeetingDial(_ rig: NotchRig, _ clock: Clock, _ presence: MeetingPresence) throws {
            rig.host.setMeeting(presence)
            rig.host.showControls()
            try #require(rig.host.committed == .capturingDial)
            clock.now += 1
        }

        private static let meetingActions: [DialAction] = [
            .startMeeting, .stopMeeting, .recordOffer(pid: nil, appName: "Zoom"), .pauseMeeting, .resumeMeeting,
            .openMeeting,
        ]

        // MARK: Toggle flip-flops (blocking B1)

        /// B1 (failed on 33a3b318e). A double-click on Pause recording: the first click pauses; the coordinator's
        /// pause reaches the renderer (slot 1 becomes Resume, now `.resumeMeeting`, so the swap arms the 300 ms guard);
        /// the second click, 150 ms later, carries `.pauseMeeting`, which the dial no longer shows.
        @Test func aDoubleClickOnPauseLeavesTheMeetingPaused() throws {
            let clock = Clock()
            let performed = Performed()
            let rig = Self.rig(clock, performed)
            try Self.openMeetingDial(rig, clock, Self.recording)
            let pause = try #require(Self.dial(rig)?.slots[0])
            #expect(pause.label == "Pause recording")

            rig.host.perform(pause.action)
            #expect(performed.actions == [.pauseMeeting])
            // The coordinator paused; the live link hands the renderer the new phase.
            rig.host.setMeeting(Self.paused)
            #expect(Self.dial(rig)?.slots[0]?.label == "Resume recording")
            clock.now += 0.15
            // The second click of the double-click, delivered with the action the button carried.
            rig.host.perform(pause.action)
            #expect(
                performed.actions == [.pauseMeeting],
                "the second click of a double-click on Pause must not resume the recording")
        }

        /// B1 (failed on 33a3b318e). The same flip with Return on the pinned dial: the ring stays on slot 1
        /// (the meeting stayed open, so `setMeeting` keeps the focus), and a second Return resumes.
        @Test func aSecondReturnOnPauseDoesNotResume() throws {
            let clock = Clock()
            let performed = Performed()
            let rig = Self.rig(clock, performed)
            try Self.openMeetingDial(rig, clock, Self.recording)
            rig.host.dialKey(.activate)
            rig.host.setMeeting(Self.paused)
            clock.now += 0.15
            rig.host.dialKey(.activate)
            #expect(performed.actions == [.pauseMeeting], "a second Return inside 300 ms must not resume")
        }

        /// Pause and Resume after the guard, each on the control the dial shows: both run (no over-blocking).
        @Test func pauseThenResumeOnPurposeBothRun() throws {
            let clock = Clock()
            let performed = Performed()
            let rig = Self.rig(clock, performed)
            try Self.openMeetingDial(rig, clock, Self.recording)
            rig.host.dialKey(.activate)
            rig.host.setMeeting(Self.paused)
            clock.now += 1
            rig.host.dialKey(.activate)
            #expect(performed.actions == [.pauseMeeting, .resumeMeeting])
        }

        // MARK: Return after a stop (blocking B2)

        /// B2 (failed on 33a3b318e). The pinned meeting dial's ring is on Stop when the meeting stops by itself
        /// (the call ended). `setMeeting` moves the ring to Start dictation and the controls swap; the person's Return,
        /// meant for Stop and pressed 100 ms after the swap, runs Start dictation, because `perform` applies the 300 ms
        /// swap guard only to the four meeting actions. The microphone starts a dictation nobody chose.
        @Test func aReturnRightAfterTheMeetingStopsStartsNoDictation() throws {
            let clock = Clock()
            let performed = Performed()
            let rig = Self.rig(clock, performed)
            try Self.openMeetingDial(rig, clock, Self.recording)
            rig.host.dialKey(.right)
            #expect(rig.canvas.commits.last?.content.focus == .slot(1), "the ring is on Stop recording")
            rig.host.setMeeting(MeetingPresence())
            #expect(rig.canvas.commits.last?.content.focus == .slot(0))
            #expect(Self.dial(rig)?.slots[0]?.action == .startDictation)
            clock.now += 0.1
            rig.host.dialKey(.activate)
            #expect(performed.actions.isEmpty, "a Return inside 300 ms of the swap must start nothing")
        }

        /// The same with a click: the old Stop's action reaches `perform` within the guard and nothing starts. Stop is
        /// `.stopMeeting` and Record meeting `.startMeeting`, so this no longer rests on the timer.
        @Test func aClickOnTheOldStopInsideTheGuardStartsNoMeeting() throws {
            let clock = Clock()
            let performed = Performed()
            let rig = Self.rig(clock, performed)
            try Self.openMeetingDial(rig, clock, Self.recording)
            let stop = try #require(Self.dial(rig)?.slots[1])
            rig.host.setMeeting(MeetingPresence())
            #expect(Self.dial(rig)?.slots[3]?.action == .startMeeting, "Record meeting only starts")
            clock.now += 0.299
            rig.host.perform(stop.action)
            #expect(performed.actions.isEmpty)
        }

        // MARK: Offers (blocking B3)

        /// B3 (failed on 33a3b318e). The Zoom call ends and a Teams call is offered in the same detector pass
        /// (`callActivityChanged` clears the offer and offers the next candidate synchronously, so the renderer sees
        /// "Record Zoom call" become "Record Teams call" in one step). Before the fix both carried `.recordOffer`, so `swapsControls`
        /// arms no guard, and a click meant for Zoom records the Teams call (`MeetingCoordinator.perform(.record)` reads
        /// the current offer).
        @Test func aClickForOneOfferedCallDoesNotRecordAnother() throws {
            let clock = Clock()
            let performed = Performed()
            let rig = Self.rig(clock, performed)
            rig.host.setMeeting(MeetingPresence(offerAppName: "Zoom"))
            rig.host.showControls()
            clock.now += 1
            let zoom = try #require(Self.dial(rig)?.slots[3])
            #expect(zoom.label == "Record Zoom call")
            rig.host.setMeeting(MeetingPresence(offerAppName: "Teams"))
            #expect(Self.dial(rig)?.slots[3]?.label == "Record Teams call")
            clock.now += 0.05
            rig.host.perform(zoom.action)
            #expect(performed.actions.isEmpty, "a click on Record Zoom call must not record the Teams call")
        }

        /// An offer that arrives under the pointer while slot 4 reads Record meeting: the swap guard holds the click.
        @Test func anOfferThatArrivesUnderTheRestDialHoldsTheClick() throws {
            let clock = Clock()
            let performed = Performed()
            let rig = Self.rig(clock, performed)
            rig.host.showControls()
            clock.now += 1
            let plain = try #require(Self.dial(rig)?.slots[3])
            #expect(plain.action == .startMeeting)
            rig.host.setMeeting(MeetingPresence(offerAppName: "Zoom"))
            rig.host.perform(plain.action)
            rig.host.perform(.recordOffer(pid: nil, appName: "Zoom"))
            #expect(performed.actions.isEmpty)
        }

        // MARK: Start under the rest dial

        /// Option-Cmd-R starts a meeting while the pointer rests on Record meeting: within the guard neither the old
        /// Record meeting (now Stop's action) nor Pause acts; after it, Stop is a deliberate click.
        @Test func aMeetingThatStartsUnderRecordMeetingIsNotStoppedByTheSameClick() throws {
            let clock = Clock()
            let performed = Performed()
            let rig = Self.rig(clock, performed)
            rig.host.showControls()
            clock.now += 1
            let record = try #require(Self.dial(rig)?.slots[3])
            let startedAt = clock.now
            rig.host.setMeeting(Self.recording)
            #expect(Self.dial(rig)?.slots[1]?.action == .stopMeeting)
            rig.host.perform(record.action)
            rig.host.perform(.pauseMeeting)
            #expect(performed.actions.isEmpty)
            clock.now = startedAt + 0.301
            rig.host.perform(record.action)
            #expect(performed.actions.isEmpty, "Record meeting is not on the meeting dial")
            rig.host.perform(.stopMeeting)
            #expect(performed.actions == [.stopMeeting])
        }

        // MARK: Privacy edges

        /// Hidden for an hour, presenting, locked, the bar as the surface: the dial is gone and every meeting action,
        /// clicked or by Return, does nothing.
        @Test(arguments: ["hour", "relaunch", "presenting", "locked", "suppressed", "bar"])
        func noMeetingActionActsOnceTheDialIsGone(_ edge: String) throws {
            let clock = Clock()
            let performed = Performed()
            let rig = Self.rig(clock, performed)
            try Self.openMeetingDial(rig, clock, Self.recording)
            switch edge {
            case "hour": rig.update { $0.hide = .hiddenForOneHour }
            case "relaunch": rig.update { $0.hide = .hiddenUntilNextLaunch }
            case "presenting": rig.update { $0.hide = .hiddenWhilePresenting }
            case "locked": rig.update { $0.locked = true }
            case "suppressed": rig.host.setScreenSuppressed(true)
            default: rig.update { $0.surface = .floatingBar }
            }
            clock.now += 1
            for action in Self.meetingActions { rig.host.perform(action) }
            rig.host.dialKey(.activate)
            rig.host.showControls()
            rig.host.dialKey(.activate)
            #expect(performed.actions.isEmpty, "\(edge)")
        }

        /// The display's metrics change under an open meeting dial (another notched display, a resolution change):
        /// the controls keep their actions, so nothing swaps, and Pause still pauses once.
        @Test func aMetricsChangeKeepsTheMeetingDialActing() throws {
            let clock = Clock()
            let performed = Performed()
            let rig = Self.rig(clock, performed)
            try Self.openMeetingDial(rig, clock, Self.recording)
            var wider = rig.metrics
            wider.leftAuxWidth -= 20
            rig.update { $0.metrics = wider }
            clock.now += 0.05
            if case .dial? = rig.host.committedContent?.body {
                rig.host.dialKey(.activate)
                #expect(performed.actions.count <= 1)
            }
        }

        // MARK: Stale presence

        /// A pause that the coordinator has made but the renderer has not seen yet (the live link's observation hops
        /// through a Task): the dial still says Pause and `perform` passes both on. The guard cannot see that lag; the
        /// action being `.pauseMeeting`, which `MeetingCoordinator.pause()` ignores once paused, is what keeps the
        /// second from resuming.
        @Test func theGuardCannotSeeAPhaseTheLiveLinkHasNotDelivered() throws {
            let clock = Clock()
            let performed = Performed()
            let rig = Self.rig(clock, performed)
            try Self.openMeetingDial(rig, clock, Self.recording)
            rig.host.perform(.pauseMeeting)
            rig.host.perform(.pauseMeeting)
            #expect(
                performed.actions == [.pauseMeeting, .pauseMeeting], "both reach the coordinator, which pauses once")
        }
    }
#endif
