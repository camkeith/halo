#if DEBUG
    import AppKit
    import HaloCore
    import HaloPlatform
    @_spi(NotchDiagnostics) import HaloUI
    import Testing

    @testable import Halo

    /// A meeting at the notch (add-notch-meetings D1 to D7, D15): the full form for 10 s after each boundary, then the
    /// settled dot; one surface with the bar; the dot takes no pointer and costs nothing at rest, while the housing
    /// sensor stays on to open the dial. The renderer runs over the canvas fake on a clock the test moves.
    @MainActor @Suite(.serialized) struct NotchMeetingTests {
        @MainActor final class Clock {
            var now: TimeInterval = 100
        }

        private static let recording = MeetingPresence(phase: .recording, elapsedSeconds: 0)

        /// Takes the notices, as `AppNotificationToasts` does in the app. Without a presenter the center falls back
        /// to the retired notch notice card, so Hide for an Hour's farewell (C1) and the presenting return (C2) would
        /// draw over the meeting here and never in Halo.
        @MainActor final class Toasts: NoticeToastSink {
            private(set) var shown: [NoticeQueue.Shown] = []
            func setNotice(_ notice: NoticeQueue.Shown?, center: NoticeCenter) {
                if let notice { shown.append(notice) }
            }
        }

        /// One presenter for every rig: the center holds it weakly.
        private static let toasts = Toasts()

        private static func rig(_ clock: Clock, gaps: MenuBarGaps? = nil) -> NotchRig {
            let rig = NotchRig(gaps: gaps, clock: { clock.now })
            rig.notices.toast = toasts
            return rig
        }

        /// The 10 s full form ran out: the renderer's clock reaches the deadline and its task fires.
        private static func settle(_ rig: NotchRig, _ clock: Clock) {
            clock.now += IslandHost.meetingFullSeconds
            rig.host.meetingSettleDue()
        }

        private static func dictate(_ rig: NotchRig, session: UUID = UUID()) {
            rig.host.hotkey(modelCold: false, microphoneReady: true, appName: "Notes")
            rig.update { $0.state = .listening(.pushToTalk, sessionID: session) }
        }

        // MARK: The full form and the dot (D1, D2)

        @Test func aStartShowsTheFullFormThenTheDotAfterTenSeconds() throws {
            let clock = Clock()
            let rig = Self.rig(clock)
            rig.host.setMeeting(Self.recording)
            #expect(rig.host.committed == .meeting)
            let full = try #require(rig.host.committedContent)
            guard case .live(let mark)? = full.leading, case .meeting = mark.kind else {
                Issue.record("the full form has no meeting mark")
                return
            }
            #expect(full.trailing == .text("0:00:00"))
            #expect(full.meetingDot == .recording)
            #expect(rig.bar.meetingOnNotch == true)

            // Before the deadline (a wake from sleep fires early) the form holds.
            clock.now += 9
            rig.host.meetingSettleDue()
            #expect(rig.host.committed == .meeting)
            clock.now += 1
            rig.host.meetingSettleDue()
            #expect(rig.host.committed == .meetingSettled)
            let settled = try #require(rig.host.committedContent)
            #expect(settled.leading == nil)
            #expect(settled.trailing == nil)
            #expect(settled.meetingDot == .recording)
        }

        @Test func pauseAndResumeShowTheFullFormAgain() {
            let clock = Clock()
            let rig = Self.rig(clock)
            rig.host.setMeeting(Self.recording)
            Self.settle(rig, clock)
            #expect(rig.host.committed == .meetingSettled)

            rig.host.setMeeting(MeetingPresence(phase: .paused, elapsedSeconds: 12))
            #expect(rig.host.committed == .meeting)
            #expect(rig.host.committedContent?.meetingDot == .paused)
            Self.settle(rig, clock)
            #expect(rig.host.committed == .meetingSettled)
            #expect(rig.host.committedContent?.meetingDot == .paused)

            rig.host.setMeeting(MeetingPresence(phase: .recording, elapsedSeconds: 12))
            #expect(rig.host.committed == .meeting)
            #expect(rig.host.committedContent?.meetingDot == .recording)
        }

        @Test func noSettleWhileTheStatusItemIsHidden() {
            let clock = Clock()
            let rig = Self.rig(clock)
            rig.host.setStatusItemHidden(true)
            rig.host.setMeeting(Self.recording)
            Self.settle(rig, clock)
            #expect(rig.host.committed == .meeting, "the notch is the only place that says a meeting records")
            rig.host.setStatusItemHidden(false)
            #expect(rig.host.committed == .meetingSettled)
        }

        @Test func noSettleWhileThePointerHoldsTheNotch() throws {
            let clock = Clock()
            let rig = Self.rig(clock)
            rig.host.setMeeting(Self.recording)
            // Reach the housing a little before the deadline and stay until Aware commits.
            clock.now += 9.95
            rig.pointer.location = rig.global(x: 0, y: rig.metrics.h / 2)
            rig.host.reachedSensor()
            for _ in 1...6 {
                clock.now += 0.01
                rig.host.pointer(.moved, rig.pointer.provider())
                rig.host.hoverTick(at: clock.now)
            }
            try #require(clock.now >= 100 + IslandHost.meetingFullSeconds)
            try #require(rig.host.committed == .meeting)
            rig.host.meetingSettleDue()
            #expect(rig.host.committed == .meeting, "Aware holds the full form past its 10 s")
            #expect(rig.host.committedContent?.trailing != nil)
        }

        @Test func aStopRetractsToRest() async throws {
            let clock = Clock()
            let rig = Self.rig(clock)
            rig.host.setMeeting(Self.recording)
            rig.host.setMeeting(MeetingPresence())
            #expect(rig.host.committed == nil)
            #expect(rig.host.restCost.scheduledTimers <= 1, "only the retract's settle may remain")
            try await waitUntil(timeout: waitLimit(.seconds(2))) { rig.host.restCost.scheduledTimers == 0 }
            #expect(rig.canvas.sensorActive)
            // A stop while settled retracts the dot too.
            rig.host.setMeeting(Self.recording)
            Self.settle(rig, clock)
            rig.host.setMeeting(MeetingPresence())
            #expect(rig.host.committed == nil)
            #expect(rig.canvas.commits.last?.content.meetingDot == nil)
        }

        @Test func processingAfterStopIsClosed() {
            #expect(IslandLiveLink.phase(.processing("m1")) == nil)
            #expect(IslandLiveLink.phase(.idle) == nil)
            #expect(IslandLiveLink.phase(.recording("m1")) == .recording)
            #expect(IslandLiveLink.phase(.paused("m1")) == .paused)
        }

        // MARK: Dictation inside a meeting (D1)

        @Test func aDictationShowsTheMeetingWingsOnItsFirstFrameAndReturnsToTheDot() async throws {
            let clock = Clock()
            let rig = Self.rig(clock)
            rig.host.setMeeting(Self.recording)
            Self.settle(rig, clock)
            let before = rig.canvas.commits.count
            rig.host.hotkey(modelCold: false, microphoneReady: true, appName: "Notes")
            let first = try #require(rig.canvas.commits.dropFirst(before).first)
            #expect(first.content.shape == .meetingCapture(hovered: false))
            #expect(first.content.meetingDot == .recording)
            guard case .live? = first.content.leading else {
                Issue.record("the dictation's mark is missing")
                return
            }

            let session = UUID()
            rig.update { $0.state = .listening(.pushToTalk, sessionID: session) }
            #expect(rig.host.committed == .meetingCapture(hovered: false))
            #expect(rig.host.committedContent?.accessibilityValue != "Recording meeting")
            rig.update { $0.state = .finalizing(sessionID: session) }
            rig.update { $0.state = .inserted(.verified, appName: "Notes") }
            try await waitUntil(timeout: waitLimit(.seconds(3))) { rig.host.capture == .rest }
            rig.update { $0.state = .idle }
            #expect(rig.host.committed == .meetingSettled)
            #expect(rig.host.committedContent?.meetingDot == .recording)
        }

        // MARK: Hidden, presenting and locked (D6)

        @Test func hiddenForAnHourShowsTheDotWithTheSensorOff() {
            let clock = Clock()
            let rig = Self.rig(clock)
            rig.update { $0.hide = .hiddenForOneHour }
            #expect(Self.toasts.shown.last?.notice.title == "Halo is hidden for 1 hour.", "the farewell is a toast")
            rig.host.setMeeting(Self.recording)
            #expect(rig.host.committed == .meetingSettled, "a hidden Halo shows no full form")
            #expect(!rig.canvas.sensorActive)
            #expect(rig.host.hitTester?.monitorsInstalled != true)
            #expect(rig.bar.meetingOnNotch == true)
        }

        @Test func hiddenForAnHourWithTheStatusItemHiddenShowsTheFullFormWithTheSensorOff() {
            let clock = Clock()
            let rig = Self.rig(clock)
            rig.host.setStatusItemHidden(true)
            rig.update { $0.hide = .hiddenUntilNextLaunch }
            rig.host.setMeeting(Self.recording)
            Self.settle(rig, clock)
            #expect(rig.host.committed == .meeting)
            #expect(!rig.canvas.sensorActive)
            #expect(rig.host.hitTester?.monitorsInstalled != true, "a hidden Halo's meeting opens nothing")
        }

        @Test(arguments: ["presenting", "locked"])
        func presentingAndLockedShowNothing(_ edge: String) {
            let clock = Clock()
            let rig = Self.rig(clock)
            rig.host.setMeeting(Self.recording)
            if edge == "presenting" {
                rig.update { $0.hide = .hiddenWhilePresenting }
            } else {
                rig.host.setScreenSuppressed(true)
            }
            #expect(rig.host.committed == nil)
            #expect(!rig.canvas.isShown)
            #expect(rig.bar.meetingOnNotch == false)
            // Ticks and the deadline draw nothing either.
            rig.host.setMeeting(MeetingPresence(phase: .recording, elapsedSeconds: 5))
            Self.settle(rig, clock)
            #expect(rig.host.committed == nil)
            #expect(!rig.canvas.isShown)

            // Back: the settled dot, since the full form's 10 s ran out meanwhile.
            if edge == "presenting" {
                rig.update { $0.hide = .shown }
            } else {
                rig.host.setScreenSuppressed(false)
            }
            #expect(rig.host.committed == .meetingSettled)
            #expect(rig.bar.meetingOnNotch == true)
        }

        @Test func unhidingTheSameShapeInstallsItsPointerAgain() {
            let clock = Clock()
            let rig = Self.rig(clock)
            rig.host.setStatusItemHidden(true)
            rig.host.setMeeting(Self.recording)
            #expect(rig.host.hitTester?.monitorsInstalled == true)
            rig.update { $0.hide = .hiddenForOneHour }
            #expect(rig.host.committed == .meeting)
            #expect(rig.host.hitTester?.monitorsInstalled != true)
            rig.update { $0.hide = .shown }
            #expect(rig.host.committed == .meeting)
            #expect(rig.host.hitTester?.monitorsInstalled == true)
        }

        // MARK: The settled dot at rest (D3)

        @Test func theSettledDotCostsNothingAndTakesNoClick() async throws {
            let clock = Clock()
            let gaps = MenuBarGaps(reader: { [] })
            defer { gaps.setPeriodic(false) }
            let rig = Self.rig(clock, gaps: gaps)
            rig.host.setMeeting(Self.recording)
            #expect(gaps.hasPeriodicTimer, "the full form's wings keep the gaps fresh")
            Self.settle(rig, clock)
            #expect(rig.host.committed == .meetingSettled)
            try await waitUntil(timeout: waitLimit(.seconds(2))) { rig.host.restCost.scheduledTimers == 0 }
            let cost = rig.host.restCost
            #expect(cost.eventMonitors == 0)
            #expect(!cost.displayLinkRunning)
            #expect(!gaps.hasPeriodicTimer)
            #expect(rig.canvas.ignoresMouseEvents)
            #expect(rig.canvas.sensorActive)

            // A click on the dot's wing reaches no monitor: nothing opens.
            let dot = try #require(rig.host.committedContent?.meetingDotFrame)
            rig.pointer.send(.leftDown, to: rig.global(x: dot.midX, y: dot.midY))
            await NotchRig.turn()
            #expect(rig.host.committed == .meetingSettled)
        }

        @Test(arguments: [false, true])
        func theSensorStaysOnAfterSettlingAndAClickOpensTheDial(afterDial: Bool) async throws {
            let clock = Clock()
            let rig = Self.rig(clock)
            rig.host.setMeeting(Self.recording)
            Self.settle(rig, clock)
            if afterDial {
                rig.host.showControls()
                #expect(rig.host.committed == .capturingDial)
                rig.host.dialKey(.close)
                // The compact fade commits the shape first and its content when the body has faded.
                try await waitUntil(timeout: waitLimit(.seconds(2))) {
                    rig.host.committed == .meetingSettled && rig.host.committedContent != nil
                }
            }
            #expect(rig.canvas.sensorActive)
            // The same snapshot again, then an app switch: both renders return early and must keep the sensor.
            rig.update { _ in }
            #expect(rig.canvas.sensorActive)
            rig.update { $0.frontmostApp = "Xcode" }
            #expect(rig.canvas.sensorActive)

            let housing = rig.global(x: 0, y: rig.metrics.h / 2)
            rig.pointer.location = housing
            rig.host.pointer(.leftDown, NotchPointer(location: housing, buttons: 1))
            #expect(rig.host.committed == .capturingDial)
            let open = try #require(rig.host.committedContent)
            #expect(open.meetingDot == .recording)
            #expect(open.trailing == .text("0:00:00"))
        }

        // MARK: VoiceOver (D15)

        @Test func theVoiceOverValueChangesAtTheNextWholeMinuteAndNotBetween() {
            let clock = Clock()
            let rig = Self.rig(clock)
            rig.host.setMeeting(MeetingPresence(phase: .recording, elapsedSeconds: 59))
            Self.settle(rig, clock)
            #expect(rig.host.committedContent?.accessibilityValue == "Recording meeting")
            var commits = rig.canvas.commits.count
            rig.host.setMeeting(MeetingPresence(phase: .recording, elapsedSeconds: 60))
            #expect(rig.host.committedContent?.accessibilityValue == "Recording meeting, 1 minute")
            #expect(rig.canvas.commits.count == commits + 1)
            commits = rig.canvas.commits.count
            for second in 61..<120 {
                rig.host.setMeeting(MeetingPresence(phase: .recording, elapsedSeconds: second))
            }
            #expect(rig.canvas.commits.count == commits, "the settled dot draws no timer, so no second redraws it")
            rig.host.setMeeting(MeetingPresence(phase: .recording, elapsedSeconds: 120))
            #expect(rig.host.committedContent?.accessibilityValue == "Recording meeting, 2 minutes")
            rig.host.setMeeting(MeetingPresence(phase: .paused, elapsedSeconds: 121))
            #expect(rig.host.committedContent?.accessibilityValue == "Meeting paused")
        }

        @Test func theFullFormRedrawsItsTimerEachSecond() {
            let clock = Clock()
            let rig = Self.rig(clock)
            rig.host.setMeeting(MeetingPresence(phase: .recording, elapsedSeconds: 3))
            #expect(rig.host.committedContent?.trailing == .text("0:00:03"))
            rig.host.setMeeting(MeetingPresence(phase: .recording, elapsedSeconds: 4))
            #expect(rig.host.committedContent?.trailing == .text("0:00:04"))
            #expect(rig.host.committed == .meeting)
        }

        // MARK: Attack cases

        @Test func repeatedAndOutOfOrderFactsKeepOneSettleTimer() {
            let clock = Clock()
            let rig = Self.rig(clock)
            for _ in 0..<20 {
                rig.host.setMeeting(Self.recording)
                rig.host.setMeeting(MeetingPresence(phase: .paused, elapsedSeconds: 0))
            }
            // A start, pause, resume burst keeps at most one settle task.
            #expect(rig.host.restCost.scheduledTimers <= 2)
            // A negative or huge time never breaks the form.
            rig.host.setMeeting(MeetingPresence(phase: .recording, elapsedSeconds: -5))
            #expect(rig.host.committedContent?.trailing == .text("0:00:00"))
            rig.host.setMeeting(MeetingPresence(phase: .recording, elapsedSeconds: 100 * 3_600))
            #expect(rig.host.committed == .meeting)
            // A deadline that fires after a stop does nothing.
            rig.host.setMeeting(MeetingPresence())
            Self.settle(rig, clock)
            #expect(rig.host.committed == nil)
        }

        @Test func aMeetingWhileTheDialIsOpenKeepsTheDial() {
            let clock = Clock()
            let rig = Self.rig(clock)
            rig.host.showControls()
            let opened = rig.host.committed
            rig.host.setMeeting(Self.recording)
            #expect(rig.host.committed == .capturingDial || rig.host.committed == opened)
            #expect(rig.host.committedContent?.meetingDot == .recording)
        }

        // MARK: The meeting dial (D8, D9, slice 2)

        @MainActor final class Performed {
            var actions: [DialAction] = []
            /// What the app answers; false is a Stop with no live meeting to stop.
            var accepts = true
        }

        private static func dialRig(_ clock: Clock, _ performed: Performed) -> NotchRig {
            let rig = NotchRig(
                clock: { clock.now },
                perform: { action in
                    performed.actions.append(action)
                    return performed.accepts
                })
            rig.notices.toast = toasts
            rig.update { $0.meetingsAvailable = true }
            return rig
        }

        private static func dial(_ rig: NotchRig) -> NotchContentState.Dial? {
            guard case .dial(let dial)? = rig.host.committedContent?.body else { return nil }
            return dial
        }

        @Test func eachMeetingControlRunsItsActionOnce() throws {
            let clock = Clock()
            let performed = Performed()
            let rig = Self.dialRig(clock, performed)
            rig.host.setMeeting(Self.recording)
            rig.host.showControls()
            #expect(rig.host.committed == .capturingDial)
            let dial = try #require(Self.dial(rig))
            #expect(
                dial.slots.map { $0?.id } == [
                    .pauseMeeting, .recordMeeting, .openMeeting, nil, .start, nil, nil, .more,
                ])
            #expect(dial.meta.text == "Recording \u{00B7} stays on this Mac")
            for index in [0, 1, 2] {
                let slot = try #require(dial.slots[index])
                rig.host.perform(slot.action)
            }
            #expect(performed.actions == [.pauseMeeting, .stopMeeting, .openMeeting])
        }

        @Test func thePinnedMeetingDialPausesOnReturn() throws {
            let clock = Clock()
            let performed = Performed()
            let rig = Self.dialRig(clock, performed)
            rig.host.setMeeting(Self.recording)
            rig.host.showControls()
            #expect(rig.host.pinned)
            #expect(rig.canvas.commits.last?.content.focus == .slot(0))
            rig.host.dialKey(.activate)
            #expect(performed.actions == [.pauseMeeting], "a stray Return pauses, it never stops")
        }

        /// The ring was on Paste when Option-Cmd-R started a meeting: Paste's slot is now Stop recording, so the ring
        /// returns to Pause and a Return never stops the meeting it just started.
        @Test func aMeetingThatStartsUnderAPinnedDialMovesTheRingToPause() {
            let clock = Clock()
            let performed = Performed()
            let rig = Self.dialRig(clock, performed)
            rig.update {
                $0.lastTranscript = LastTranscript(
                    text: "Send it.", rawText: "um send it", language: .en, time: Date(), cancelled: false,
                    sessionID: UUID())
            }
            rig.host.showControls()
            rig.host.dialKey(.right)
            #expect(rig.canvas.commits.last?.content.focus == .slot(1))
            let swapAt = clock.now
            rig.host.setMeeting(Self.recording)
            #expect(rig.canvas.commits.last?.content.focus == .slot(0))
            rig.host.dialKey(.activate)
            #expect(performed.actions.isEmpty, "a Return in the 300 ms after the swap does nothing")
            clock.now = swapAt + 0.301
            rig.host.dialKey(.activate)
            #expect(performed.actions == [.pauseMeeting])
            rig.host.setMeeting(MeetingPresence())
            let rest = Self.dial(rig)?.slots ?? []
            #expect(rest.first??.id == .start)
            #expect(rig.canvas.commits.last?.content.focus == .slot(0), "a stop moves the ring back to Start")
        }

        /// A pause keeps the meeting open, so the ring stays where the person put it: only a meeting that opens or
        /// closes moves it (the reset follows `isOpen`, not the phase).
        @Test func aPauseLeavesTheRingWhereItIs() {
            let clock = Clock()
            let performed = Performed()
            let rig = Self.dialRig(clock, performed)
            rig.host.setMeeting(Self.recording)
            rig.host.showControls()
            rig.host.dialKey(.right)
            #expect(rig.canvas.commits.last?.content.focus == .slot(1))
            clock.now += 1
            rig.host.setMeeting(MeetingPresence(phase: .paused, elapsedSeconds: 1))
            #expect(Self.dial(rig)?.slots[0]?.action == .resumeMeeting)
            #expect(rig.canvas.commits.last?.content.focus == .slot(1), "the ring stays on Stop through a pause")
        }

        /// The swap guard holds Return for exactly 300 ms: at 300 ms the control the ring shows runs.
        @Test func returnActsAgainOnceThreeHundredMillisecondsHavePassed() {
            let clock = Clock()
            let performed = Performed()
            let rig = Self.dialRig(clock, performed)
            rig.host.showControls()
            let swapAt = clock.now
            rig.host.setMeeting(Self.recording)
            clock.now = swapAt + BodyClickGate.swapDelay - 0.001
            rig.host.dialKey(.activate)
            #expect(performed.actions.isEmpty)
            clock.now = swapAt + BodyClickGate.swapDelay
            rig.host.dialKey(.activate)
            #expect(performed.actions == [.pauseMeeting])
        }

        /// Attack: the meeting stops elsewhere (Option-Cmd-R, the menu, a call that ends) while its dial is pinned
        /// with the ring on Stop. The dial becomes the rest dial; a late click or Return meant for Stop must not
        /// start a new meeting through Record meeting, and Pause and Open meeting from the old dial do nothing.
        @Test func aMeetingThatEndsUnderItsOpenDialActsOnNothingStale() throws {
            let clock = Clock()
            let performed = Performed()
            let rig = Self.dialRig(clock, performed)
            rig.host.setMeeting(Self.recording)
            rig.host.showControls()
            rig.host.dialKey(.right)
            #expect(rig.canvas.commits.last?.content.focus == .slot(1))
            #expect(Self.dial(rig)?.slots[1]?.action == .stopMeeting)
            clock.now += 1
            rig.update { $0.increaseContrast = true }
            try #require(rig.canvas.acceptsBodyClicks)

            let stoppedAt = clock.now
            rig.host.setMeeting(MeetingPresence())
            #expect(rig.host.pinned, "the dial stays open as the rest dial")
            guard case .dial? = rig.host.committed else {
                Issue.record("the stopped meeting's dial did not become the rest dial")
                return
            }
            let rest = try #require(Self.dial(rig))
            #expect(!rest.slots.contains { $0?.id == .pauseMeeting || $0?.id == .openMeeting })
            #expect(rest.slots[3]?.id == .recordMeeting)
            #expect(rig.canvas.commits.last?.content.focus == .slot(0))
            #expect(!rig.canvas.acceptsBodyClicks)

            // The old Stop, Pause and Open from the dial drawn a moment ago, and a Return, inside the guard.
            rig.host.perform(.stopMeeting)
            rig.host.perform(.pauseMeeting)
            rig.host.perform(.openMeeting)
            rig.host.dialKey(.activate)
            #expect(performed.actions.isEmpty)

            // After the guard Stop, Pause and Open still name nothing on the rest dial: Stop never becomes Record.
            clock.now = stoppedAt + 0.301
            rig.host.perform(.stopMeeting)
            rig.host.perform(.pauseMeeting)
            rig.host.perform(.openMeeting)
            rig.host.perform(.recordOffer(pid: nil, appName: "Zoom"))
            #expect(performed.actions.isEmpty)
            // Return runs the control the ring shows, Start dictation, never a meeting.
            rig.host.dialKey(.activate)
            #expect(performed.actions == [.startDictation])
        }

        /// Attack: the ring is on "Record Zoom call" when the call ends and the offer goes away. Slot 4 becomes Record
        /// meeting; the old offer's click does nothing, a Return inside 300 ms does nothing, and only a Return after
        /// the guard, on the control now shown, records.
        @Test func anOfferThatGoesWhileSlotFourIsFocusedRecordsNothingStale() throws {
            let clock = Clock()
            let performed = Performed()
            let rig = Self.dialRig(clock, performed)
            rig.host.setMeeting(MeetingPresence(offerAppName: "Zoom", offerPID: 900))
            rig.host.showControls()
            let offered = try #require(Self.dial(rig)?.slots[3])
            #expect(offered.label == "Record Zoom call")
            #expect(offered.action == .recordOffer(pid: 900, appName: "Zoom"))
            rig.host.dialKey(.right)
            #expect(rig.canvas.commits.last?.content.focus == .slot(3), "no last dictation: Right goes to slot 4")

            let goneAt = clock.now
            rig.host.setMeeting(MeetingPresence())
            let plain = try #require(Self.dial(rig)?.slots[3])
            #expect(plain.label == "Record meeting")
            #expect(plain.action == .startMeeting)
            #expect(rig.canvas.commits.last?.content.focus == .slot(3), "the ring stays on slot 4")
            #expect(!rig.canvas.acceptsBodyClicks)

            rig.host.perform(offered.action)
            rig.host.dialKey(.activate)
            #expect(performed.actions.isEmpty)
            clock.now = goneAt + 0.301
            rig.host.perform(offered.action)
            #expect(performed.actions.isEmpty, "no offer is left to record")
            rig.host.dialKey(.activate)
            #expect(performed.actions == [.startMeeting])
        }

        /// The shelf is open (hub) when Option-Cmd-R starts a meeting: the hub closes to the meeting's dial, so neither
        /// the shelf rows nor the last dictation's words show over the recording (D8).
        @Test func aHubOpenWhenAMeetingStartsClosesToTheMeetingDial() throws {
            let clock = Clock()
            let rig = Self.dialRig(clock, Performed())
            rig.update {
                $0.settings.showRecentDictations = true
                $0.historyOn = true
                $0.lastTranscript = LastTranscript(
                    text: "Send it.", rawText: "um send it", language: .en, time: Date(), cancelled: false,
                    sessionID: UUID())
            }
            rig.host.setShelf([
                NotchShelfRow(
                    id: "earlier", time: "13:41", app: "Slack", duration: 4, preview: "See you at three.",
                    outcome: .inserted)
            ])
            rig.host.showControls()
            rig.host.showControls()
            guard case .hub? = rig.host.committed else {
                Issue.record("the second press did not open the hub")
                return
            }
            rig.host.setMeeting(Self.recording)
            #expect(rig.host.committed == .capturingDial)
            let dial = try #require(Self.dial(rig))
            #expect(dial.shelf.isEmpty)
            #expect(dial.text == nil)
            #expect(dial.slots[0]?.id == .pauseMeeting)
        }

        /// Stop closes the dial, so the rest dial's Paste never sits under the pointer while the meeting saves.
        @Test func stopClosesTheDial() throws {
            let clock = Clock()
            let performed = Performed()
            let rig = Self.dialRig(clock, performed)
            rig.host.setMeeting(Self.recording)
            rig.host.showControls()
            clock.now += 1
            let stop = try #require(Self.dial(rig)?.slots[1])
            rig.host.perform(stop.action)
            #expect(performed.actions == [.stopMeeting])
            #expect(!rig.host.pinned)
            #expect(rig.host.committed != .capturingDial)
        }

        /// Just after a sleep stop the dial can still show Stop with no live meeting: the app stops nothing, so the
        /// dial stays open rather than close without acting.
        @Test func aStopThatStopsNothingLeavesTheDialOpen() throws {
            let clock = Clock()
            let performed = Performed()
            performed.accepts = false
            let rig = Self.dialRig(clock, performed)
            rig.host.setMeeting(Self.recording)
            rig.host.showControls()
            clock.now += 1
            let stop = try #require(Self.dial(rig)?.slots[1])
            rig.host.perform(stop.action)
            #expect(performed.actions == [.stopMeeting])
            #expect(rig.host.pinned)
            #expect(Self.dial(rig)?.slots[1]?.action == .stopMeeting)
        }

        @Test func showHaloControlsTwiceDuringAMeetingNeverOpensTheShelf() {
            let clock = Clock()
            let rig = Self.dialRig(clock, Performed())
            rig.update {
                $0.settings.showRecentDictations = true
                $0.historyOn = true
            }
            rig.host.setShelf([
                NotchShelfRow(
                    id: "earlier", time: "13:41", app: "Slack", duration: 4, preview: "See you at three.",
                    outcome: .inserted)
            ])
            rig.host.setMeeting(Self.recording)
            rig.host.showControls()
            #expect(rig.host.committed == .capturingDial)
            rig.host.showControls()
            if case .hub? = rig.host.committed { Issue.record("the shelf opened over a meeting") }
            #expect(!rig.host.pinned, "the second press closes the meeting dial")
        }

        @Test func aMeetingThatStartsUnderAnOpenDialHoldsClicksBriefly() throws {
            let clock = Clock()
            let rig = Self.dialRig(clock, Performed())
            rig.host.showControls()
            #expect(Self.dial(rig)?.slots[3]?.id == .recordMeeting)
            clock.now += 1
            rig.update { $0.increaseContrast = true }
            try #require(rig.canvas.acceptsBodyClicks)

            // Option-Cmd-R starts a meeting while the rest dial is open: Pause lands where Start was.
            let swapAt = clock.now
            rig.host.setMeeting(Self.recording)
            #expect(rig.host.committed == .capturingDial)
            #expect(Self.dial(rig)?.slots[0]?.id == .pauseMeeting)
            #expect(!rig.canvas.acceptsBodyClicks, "the controls swapped under the pointer")
            clock.now = swapAt + 0.299
            rig.update { $0.increaseContrast = false }
            #expect(!rig.canvas.acceptsBodyClicks, "no click at 299 ms")
            clock.now = swapAt + 0.301
            rig.update { $0.increaseContrast = true }
            #expect(rig.canvas.acceptsBodyClicks)
        }

        @Test func restOffersRecordMeetingOrTheOfferedCall() throws {
            let clock = Clock()
            let rig = Self.dialRig(clock, Performed())
            rig.update { $0.chords = DialInputs.Chords(recordMeeting: "\u{2325}\u{2318}R") }
            rig.host.showControls()
            let record = try #require(Self.dial(rig)?.slots[3])
            #expect(record.label == "Record meeting")
            #expect(record.chord == "\u{2325}\u{2318}R")
            rig.host.setMeeting(MeetingPresence(offerAppName: "Zoom"))
            let offered = try #require(Self.dial(rig)?.slots[3])
            #expect(offered.label == "Record Zoom call")
            #expect(offered.action == .recordOffer(pid: nil, appName: "Zoom"))

            // Before the library opens there is no Record Meeting.
            let closed = Self.rig(clock)
            closed.host.showControls()
            #expect(Self.dial(closed)?.slots[3] == nil)
        }

        // MARK: The live link (D4, D7)

        /// A link over a dictation that never runs: only the meeting side is exercised, and the link is never started,
        /// so it reads no screen, window or full-screen fact.
        private static func link() -> IslandLiveLink { linkAndBar().link }

        /// The link and its floating bar; `now` is the bar's clock for the hold after Pause and Resume swap.
        private static func linkAndBar(
            now: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
        ) -> (link: IslandLiveLink, bar: FloatingBarController) {
            let defaults = NotchRig.scratchDefaults()
            let board = NSPasteboard.withUniqueName()
            let clock = SystemInsertionClock()
            let ax = LiveAccessibilityClient()
            let inserter = TextInserter(
                accessibility: ax, pasteboard: PasteboardWriter(pasteboard: board, sourceBundleID: "halo.test"),
                snapshotter: ClipboardSnapshotter(name: board.name),
                poster: KeyPoster(flags: { [] }, post: { _, _ in Issue.record("Posted a key") }),
                clock: clock, scope: { .full }, trusted: { _ in true }, pasteKey: { 9 }, inputMode: { false })
            let cleanup = CleanupSettings(defaults: defaults)
            cleanup.enabled = false
            let settings = DictationSettings(defaults: defaults, globe: { .doNothing })
            let dictation = DictationController(
                .init(
                    source: FixtureKeySource(), hotkeys: { _ in G0NoHotkeys() }, shortcuts: .fixed(),
                    settings: settings, capture: FixtureCapture(), microphoneAccess: { .granted },
                    inputs: { .init(defaultInput: nil, devices: [], lidClosed: false) },
                    transcriber: DictationTranscriber(
                        prewarm: { _, _ in }, begin: { _ in .ultra }, append: { _, _ in },
                        finish: { _ in throw CancellationError() }, cancel: { _ in }),
                    cleaner: .passThrough, cleanupSettings: cleanup, lowPower: { false }, inserter: inserter,
                    accessibility: ax, scope: { .full }, trusted: { _ in true }, frontmost: { nil },
                    isActive: { false }, voiceOverRunning: { false }, announcer: .silent(clock: clock), clock: clock,
                    history: .none, personalization: PersonalizationSettings(defaults: defaults),
                    commonWords: SpellCheckerCommonWords()))
            var noticeDeps = NoticeCenter.Dependencies()
            noticeDeps.defaults = defaults
            noticeDeps.announce = { _ in }
            noticeDeps.idleSeconds = { 0 }
            let notices = NoticeCenter(noticeDeps)
            let bar = FloatingBarController(dictation: dictation, notices: notices, now: now)
            let link = IslandLiveLink(
                .init(
                    controller: dictation, settings: settings, bar: bar, status: nil, speech: { nil },
                    keepsDictations: { false }, shortcuts: .fixed(), perform: { _ in false }, notices: notices,
                    silenceClock: clock, microphoneAllowed: { true }))
            return (link, bar)
        }

        /// Runs `checks`, then stops the rig's meeting however they ended, so the bar hides before the next test (a
        /// `defer` cannot await the stop).
        private static func stoppingTheMeeting(
            _ rig: MeetingRig, _ checks: () async throws -> Void
        ) async throws {
            var failure: (any Error)?
            do { try await checks() } catch { failure = error }
            await rig.coordinator.stop(reason: .owner)
            _ = await rig.until { rig.coordinator.postPass.isIdle }
            if let failure { throw failure }
        }

        /// R2-B1: a double-click on the floating bar's Pause (or Resume) acts once. The second click lands after the
        /// coordinator paused and the bar redrew Resume; it is held for 300 ms, and a click after that resumes.
        @Test(arguments: [false, true]) func aDoubleClickOnTheBarsPauseActsOnce(fromPaused: Bool) async throws {
            Self.clearCurrentClick()
            let rig = try await MeetingRig()
            defer { rig.remove() }
            let clock = Clock()
            let bar = Self.linkAndBar(now: { clock.now }).bar
            bar.attach(meetings: rig.coordinator)
            await rig.coordinator.start(source: .manual)
            try await Self.stoppingTheMeeting(rig) {
                let id = try #require(rig.coordinator.currentMeetingID)
                if fromPaused { await rig.coordinator.pause() }
                try #require(await eventually { Self.barPaused(bar) == fromPaused })
                let flipped: MeetingActivity = fromPaused ? .recording(id) : .paused(id)
                let original: MeetingActivity = fromPaused ? .paused(id) : .recording(id)
                clock.now += 1  // well past the hold from the setup's own pause

                bar.pauseTapped()
                try #require(
                    await eventually { rig.coordinator.activity == flipped && Self.barPaused(bar) == !fromPaused })
                clock.now += 0.15
                bar.pauseTapped()
                for _ in 0..<10 { await Task.yield() }
                #expect(rig.coordinator.activity == flipped, "the double-click's second click does nothing")

                clock.now += 0.2
                bar.pauseTapped()
                #expect(await eventually { rig.coordinator.activity == original }, "a click after 300 ms acts")
            }
        }

        /// Audit round 3: whether the floating bar draws its meeting paused.
        private static func barPaused(_ bar: FloatingBarController) -> Bool? {
            guard case .meeting(let state) = bar.renderedModel.kind else { return nil }
            if case .paused = state { return true }
            return false
        }

        /// Makes a left mouse-up with `clickCount` the app's current event, as AppKit does while it handles a click
        /// and keeps afterwards. `age` seconds old, in the window numbered `windowNumber` (0 for none).
        private static func makeCurrentMouseUp(clickCount: Int, age: TimeInterval = 0, windowNumber: Int = 0) {
            let event = NSEvent.mouseEvent(
                with: .leftMouseUp, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime - age, windowNumber: windowNumber, context: nil,
                eventNumber: 0, clickCount: clickCount, pressure: 0)
            guard let event else { return }
            NSApp.postEvent(event, atStart: true)
            _ = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true)
        }

        /// Makes an application-defined event current, so no earlier click times the next press (`RepeatClick.pressAge`)
        /// against the test's clock.
        private static func clearCurrentClick() {
            guard
                let event = NSEvent.otherEvent(
                    with: .applicationDefined, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil, subtype: 0,
                    data1: 0, data2: 0)
            else { return }
            NSApp.postEvent(event, atStart: true)
            _ = NSApp.nextEvent(matching: .applicationDefined, until: .distantPast, inMode: .default, dequeue: true)
        }

        /// Audit round 3: VoiceOver's press reaches the button with no event of its own, so `NSApp.currentEvent` is
        /// still the last event Halo handled. After the person double-clicked anywhere in Halo (the bar's Pause
        /// included), a VoiceOver press on Pause must still pause.
        @Test func aVoiceOverPressAfterAnEarlierDoubleClickStillPauses() async throws {
            defer { Self.clearCurrentClick() }
            let rig = try await MeetingRig()
            defer { rig.remove() }
            let clock = Clock()
            let bar = Self.linkAndBar(now: { clock.now }).bar
            bar.attach(meetings: rig.coordinator)
            await rig.coordinator.start(source: .manual)
            try await Self.stoppingTheMeeting(rig) {
                let id = try #require(rig.coordinator.currentMeetingID)
                try #require(await eventually { Self.barPaused(bar) == false })
                clock.now += 1
                Self.makeCurrentMouseUp(clickCount: 2, age: 30)
                bar.pauseTapped()
                #expect(await eventually { rig.coordinator.activity == .paused(id) }, "a VoiceOver press pauses")
            }
        }

        /// Audit round 3: the bar's hold after Pause turns into Resume ends at exactly 300 ms, as the dial's does; a
        /// triple click's third click is held as the second is; and a click that lands after the meeting paused
        /// elsewhere but before the bar redrew stays a pause.
        @Test func theBarsHoldEdgesAndATripleClick() async throws {
            defer { Self.clearCurrentClick() }
            let rig = try await MeetingRig()
            defer { rig.remove() }
            let clock = Clock()
            let bar = Self.linkAndBar(now: { clock.now }).bar
            bar.attach(meetings: rig.coordinator)
            await rig.coordinator.start(source: .manual)
            try await Self.stoppingTheMeeting(rig) {
                let id = try #require(rig.coordinator.currentMeetingID)
                try #require(await eventually { Self.barPaused(bar) == false })
                clock.now += 1

                Self.makeCurrentMouseUp(clickCount: 1)
                bar.pauseTapped()
                try #require(
                    await eventually { rig.coordinator.activity == .paused(id) && Self.barPaused(bar) == true })
                let swapAt = clock.now
                Self.makeCurrentMouseUp(clickCount: 3)
                clock.now = swapAt + 1
                bar.pauseTapped()
                for _ in 0..<10 { await Task.yield() }
                #expect(rig.coordinator.activity == .paused(id), "a triple click's third click does nothing")

                // A press with no click of its own, so the edge is the clock's alone.
                Self.clearCurrentClick()
                clock.now = swapAt + BodyClickGate.swapDelay - 0.001
                bar.pauseTapped()
                for _ in 0..<10 { await Task.yield() }
                #expect(rig.coordinator.activity == .paused(id), "299 ms after the swap the click is held")
                clock.now = swapAt + BodyClickGate.swapDelay
                bar.pauseTapped()
                try #require(
                    await eventually { rig.coordinator.activity == .recording(id) && Self.barPaused(bar) == false })

                // The meeting pauses from the menu; a click on the bar's Pause before it redraws only pauses again.
                clock.now += 1
                await rig.coordinator.pause()
                bar.pauseTapped()
                for _ in 0..<10 { await Task.yield() }
                #expect(rig.coordinator.activity == .paused(id), "a flip during the click never resumes")
            }
        }

        /// Audit round 3: an offer from a relaunched app (same name, new pid) and a second process of the same app.
        @Test func recordOfferWithAStalePidOrAnotherProcessOfTheSameApp() async throws {
            let rig = try await MeetingRig()
            defer { rig.remove() }
            rig.coordinator.callActivityChanged(MeetingRig.zoom())
            #expect(rig.coordinator.offer?.pid == 900)
            // A menu or dial drawn for an earlier Zoom process (pid 899) records nothing.
            await rig.coordinator.recordOffer(pid: 899, appName: "Zoom")
            // The same pid under another app's name (pid reuse) records nothing.
            await rig.coordinator.recordOffer(pid: 900, appName: "zoom")
            #expect(rig.coordinator.currentMeetingID == nil)
            #expect(rig.mics.isEmpty)
            // Twice for the offered call starts one meeting.
            await rig.coordinator.recordOffer(pid: 900, appName: "Zoom")
            await rig.coordinator.recordOffer(pid: 900, appName: "Zoom")
            try #require(await eventually { rig.coordinator.currentMeetingID != nil })
            let id = try #require(rig.coordinator.currentMeetingID)
            #expect(try await rig.store.meetingIDs(in: [.recording]) == [id])
            await rig.coordinator.stop(reason: .owner)
            _ = await rig.until { rig.coordinator.postPass.isIdle }
        }

        /// "Record Zoom call" from the dial or the menu records only the call it named (D9): another process, or
        /// another app's name, records nothing, and the named call records.
        @Test func recordOfferRecordsOnlyTheCallItNamed() async throws {
            let rig = try await MeetingRig()
            defer { rig.remove() }
            rig.coordinator.callActivityChanged(MeetingRig.zoom())
            #expect(rig.coordinator.offer?.pid == 900)
            await rig.coordinator.recordOffer(pid: 901, appName: "Zoom")
            await rig.coordinator.recordOffer(pid: 900, appName: "Teams")
            await rig.coordinator.recordOffer(pid: nil, appName: "Teams")
            #expect(rig.coordinator.currentMeetingID == nil)
            #expect(rig.mics.isEmpty)
            await rig.coordinator.recordOffer(pid: 900, appName: "Zoom")
            try #require(await eventually { rig.coordinator.currentMeetingID != nil })
            let id = try #require(rig.coordinator.currentMeetingID)
            #expect(try await rig.meeting(id)?.sourceApp == "Zoom")
            await rig.coordinator.stop(reason: .owner)
            _ = await rig.until { rig.coordinator.postPass.isIdle }
        }

        /// Without a pid, the app's name decides.
        @Test func recordOfferWithoutAPidMatchesByName() async throws {
            let rig = try await MeetingRig()
            defer { rig.remove() }
            rig.coordinator.callActivityChanged(MeetingRig.zoom())
            await rig.coordinator.recordOffer(pid: nil, appName: "Zoom")
            #expect(await eventually { rig.coordinator.currentMeetingID != nil })
            await rig.coordinator.stop(reason: .owner)
            _ = await rig.until { rig.coordinator.postPass.isIdle }
        }

        @Test func aPhaseChangeChoosesTheSurfaceAndTicksDoNot() async throws {
            let rig = try await MeetingRig()
            defer { rig.remove() }
            let link = Self.link()
            link.attach(meetings: rig.coordinator)
            #expect(link.pushCount == 1, "attaching pushes once, so the rest dial offers Record Meeting")
            #expect(link.host.meeting.phase == nil)

            await rig.coordinator.start(source: .manual)
            let id = try #require(rig.coordinator.currentMeetingID)
            try #require(await eventually { link.host.meeting.phase == .recording })
            let afterStart = link.pushCount
            #expect(afterStart >= 2, "a start is a boundary: the surface is chosen")

            await rig.tick(10)
            // The recorder takes whole seconds half a second behind host time, so ten ticks read 9 s; the renderer
            // must show exactly what the coordinator reads.
            let seconds = rig.coordinator.elapsedMilliseconds / 1_000
            try #require(seconds >= 9)
            try #require(await eventually { link.host.meeting.elapsedSeconds == seconds })
            #expect(link.pushCount == afterStart, "ten ticks reach the renderer without running push()")

            await rig.coordinator.pause()
            #expect(await eventually { link.host.meeting.phase == .paused })
            #expect(link.pushCount > afterStart, "a pause is a boundary")
            await rig.coordinator.stop(reason: .owner)
            #expect(await eventually { link.host.meeting.phase == nil })
            #expect(rig.coordinator.activity != .recording(id))
            try #require(await rig.until { rig.coordinator.activity == .idle && rig.coordinator.postPass.isIdle })
        }

        // MARK: The live mark's meter (task 1.6)

        @Test func theMeetingMarkMetersOnlyWhileRecordingInTheFullForm() {
            NotchWingMark.withSystemReduceMotionOverride(false) {
                weak var hostRef: IslandHost?
                let activity = NotchMeterActivity { hostRef?.meetingMeterOpen == true }
                let canvas = LiveNotchCanvas(
                    metrics: .thisMac, level: { -20 }, actions: NotchContentActions(), meterActivity: activity,
                    sensor: { _ in })
                defer {
                    canvas.orderOut()
                    canvas.sensorActive = false
                    canvas.approachActive = false
                }
                let clock = Clock()
                var notices = NoticeCenter.Dependencies()
                notices.defaults = NotchRig.scratchDefaults()
                notices.announce = { _ in }
                notices.idleSeconds = { 0 }
                var deps = IslandHost.Dependencies(
                    makeCanvas: { _, _ in canvas }, notices: NoticeCenter(notices))
                deps.clock = { clock.now }
                deps.popUpMenuOnScreen = { false }
                let host = IslandHost(deps)
                hostRef = host
                var snapshot = IslandHost.Snapshot()
                snapshot.surface = .island
                snapshot.metrics = .thisMac
                snapshot.reduceMotion = false
                host.update(snapshot)
                let view = canvas.panel.content.host

                host.setMeeting(Self.recording)
                view.layoutSubtreeIfNeeded()
                #expect(host.meetingMeterOpen)
                #expect(NotchWingMark.hasRunningDisplayLink(in: view))

                clock.now += IslandHost.meetingFullSeconds
                host.meetingSettleDue()
                view.layoutSubtreeIfNeeded()
                #expect(!host.meetingMeterOpen)
                #expect(!NotchWingMark.hasRunningDisplayLink(in: view))

                host.setMeeting(MeetingPresence(phase: .paused, elapsedSeconds: 1))
                view.layoutSubtreeIfNeeded()
                activity.wake()
                #expect(host.committed == .meeting)
                #expect(!host.meetingMeterOpen)
                #expect(!NotchWingMark.hasRunningDisplayLink(in: view))
            }
        }

        /// Audit round 4: a real click on the bar's Pause carries the bar's panel as its window. The second click of a
        /// double-click there, after the 300 ms hold, is held by its click count alone.
        @Test func aDoubleClickInTheBarsOwnPanelIsHeld() async throws {
            defer { Self.clearCurrentClick() }
            let rig = try await MeetingRig()
            defer { rig.remove() }
            let clock = Clock()
            let bar = Self.linkAndBar(now: { clock.now }).bar
            bar.attach(meetings: rig.coordinator)
            await rig.coordinator.start(source: .manual)
            try await Self.stoppingTheMeeting(rig) {
                let id = try #require(rig.coordinator.currentMeetingID)
                try #require(await eventually { Self.barPaused(bar) == false })
                let panel = try #require(NSApp.windows.last { $0 is FloatingBarPanel && $0.isVisible })
                clock.now += 1
                Self.makeCurrentMouseUp(clickCount: 1, windowNumber: panel.windowNumber)
                bar.pauseTapped()
                try #require(
                    await eventually { rig.coordinator.activity == .paused(id) && Self.barPaused(bar) == true })
                clock.now += 1
                Self.makeCurrentMouseUp(clickCount: 2, windowNumber: panel.windowNumber)
                try #require(NSApp.currentEvent?.window === panel)
                bar.pauseTapped()
                for _ in 0..<10 { await Task.yield() }
                #expect(rig.coordinator.activity == .paused(id), "the second click in the bar's panel does nothing")
            }
        }

        /// A click on the bar's Pause handled late, behind a busy main thread, is timed when it was made: one made
        /// 100 ms after Pause turned into Resume is held even when the bar gets to it at 400 ms; one made in another
        /// window is not the bar's, so its press is timed now and acts.
        @Test(.enabled(if: NSEvent.doubleClickInterval > 0.35)) func aClickHandledLateIsTimedWhenItWasMade()
            async throws
        {
            defer { Self.clearCurrentClick() }
            let note = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 40, height: 40), styleMask: [.borderless], backing: .buffered,
                defer: false)
            note.isReleasedWhenClosed = false
            defer { note.close() }
            let rig = try await MeetingRig()
            defer { rig.remove() }
            let clock = Clock()
            let bar = Self.linkAndBar(now: { clock.now }).bar
            bar.attach(meetings: rig.coordinator)
            await rig.coordinator.start(source: .manual)
            try await Self.stoppingTheMeeting(rig) {
                let id = try #require(rig.coordinator.currentMeetingID)
                try #require(await eventually { Self.barPaused(bar) == false })
                let panel = try #require(NSApp.windows.last { $0 is FloatingBarPanel && $0.isVisible })
                clock.now += 1
                Self.clearCurrentClick()
                bar.pauseTapped()
                try #require(
                    await eventually { rig.coordinator.activity == .paused(id) && Self.barPaused(bar) == true })
                let swapAt = clock.now
                clock.now = swapAt + 0.4
                Self.makeCurrentMouseUp(clickCount: 1, age: 0.3, windowNumber: panel.windowNumber)
                bar.pauseTapped()
                for _ in 0..<10 { await Task.yield() }
                #expect(rig.coordinator.activity == .paused(id), "a click made 100 ms after the swap is held")
                Self.makeCurrentMouseUp(clickCount: 1, age: 0.3, windowNumber: note.windowNumber)
                try #require(NSApp.currentEvent?.window === note)
                bar.pauseTapped()
                #expect(
                    await eventually { rig.coordinator.activity == .recording(id) },
                    "a click in another window does not time the bar's press")
            }
        }

        /// Audit round 4: a double-click in another Halo window (a word selected in a note) is not the bar's: a press
        /// of the bar's Pause right after it still pauses.
        @Test func aDoubleClickInAnotherWindowNeverHoldsTheBar() async throws {
            defer { Self.clearCurrentClick() }
            let note = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 40, height: 40), styleMask: [.borderless], backing: .buffered,
                defer: false)
            note.isReleasedWhenClosed = false
            defer { note.close() }
            let rig = try await MeetingRig()
            defer { rig.remove() }
            let clock = Clock()
            let bar = Self.linkAndBar(now: { clock.now }).bar
            bar.attach(meetings: rig.coordinator)
            await rig.coordinator.start(source: .manual)
            try await Self.stoppingTheMeeting(rig) {
                let id = try #require(rig.coordinator.currentMeetingID)
                try #require(await eventually { Self.barPaused(bar) == false })
                clock.now += 1
                Self.makeCurrentMouseUp(clickCount: 2, windowNumber: note.windowNumber)
                try #require(NSApp.currentEvent?.window === note)
                bar.pauseTapped()
                #expect(await eventually { rig.coordinator.activity == .paused(id) }, "the bar's Pause pauses")
            }
        }
    }
#endif
