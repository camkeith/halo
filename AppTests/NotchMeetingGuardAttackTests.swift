#if DEBUG
    import AppKit
    import HaloCore
    import HaloPlatform
    @_spi(NotchDiagnostics) import HaloUI
    import Testing

    @testable import Halo

    /// Audit round 2 (add-notch-meetings D8, D9): the general Return guard after a swap, a relaunched call app, a hub
    /// open when a meeting starts, and Stop twice. Compiles only on the hosted runner; not run locally.
    @MainActor @Suite(.serialized) struct NotchMeetingGuardAttackTests {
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

        /// Return at 299 ms after a stop's swap does nothing; at exactly 300 ms it runs the control the ring shows
        /// (Start dictation, visible for 300 ms), the same boundary the click gate uses.
        @Test func returnWaitsExactlyTheSwapDelay() throws {
            let clock = Clock()
            let performed = Performed()
            let rig = Self.rig(clock, performed)
            rig.host.setMeeting(Self.recording)
            rig.host.showControls()
            clock.now += 1
            rig.host.dialKey(.right)
            let swapAt = clock.now
            rig.host.setMeeting(MeetingPresence())
            clock.now = swapAt + 0.299
            rig.host.dialKey(.activate)
            #expect(performed.actions.isEmpty)
            clock.now = swapAt + BodyClickGate.swapDelay
            rig.host.dialKey(.activate)
            #expect(performed.actions == [.startDictation])
        }

        /// Pause turns into Resume under the pinned ring: Return inside 300 ms does nothing, after it Resume is a
        /// deliberate Return.
        @Test func pauseToResumeHoldsReturn() throws {
            let clock = Clock()
            let performed = Performed()
            let rig = Self.rig(clock, performed)
            rig.host.setMeeting(Self.recording)
            rig.host.showControls()
            clock.now += 1
            rig.host.dialKey(.activate)
            #expect(performed.actions == [.pauseMeeting])
            let swapAt = clock.now
            rig.host.setMeeting(MeetingPresence(phase: .paused, elapsedSeconds: 60))
            #expect(Self.dial(rig)?.slots[0]?.action == .resumeMeeting)
            clock.now = swapAt + 0.2
            rig.host.dialKey(.activate)
            #expect(performed.actions == [.pauseMeeting])
            clock.now = swapAt + 0.31
            rig.host.dialKey(.activate)
            #expect(performed.actions == [.pauseMeeting, .resumeMeeting])
        }

        /// Zoom quits and relaunches (same name, new process) while the rest dial is open: the old control is not on
        /// the dial any more, so its click does nothing even after the guard; the new one records the new process.
        @Test func aRelaunchedCallAppIsANewOffer() throws {
            let clock = Clock()
            let performed = Performed()
            let rig = Self.rig(clock, performed)
            rig.host.setMeeting(MeetingPresence(offerAppName: "Zoom", offerPID: 900))
            rig.host.showControls()
            clock.now += 1
            let old = try #require(Self.dial(rig)?.slots[3])
            rig.host.setMeeting(MeetingPresence(offerAppName: "Zoom", offerPID: 901))
            let new = try #require(Self.dial(rig)?.slots[3])
            #expect(new.action == .recordOffer(pid: 901, appName: "Zoom"), "a pid-only change redraws the dial")
            rig.host.perform(old.action)
            clock.now += 0.31
            rig.host.perform(old.action)
            #expect(performed.actions.isEmpty)
            rig.host.perform(new.action)
            #expect(performed.actions == [.recordOffer(pid: 901, appName: "Zoom")])
        }

        /// Stop clicked twice: the first closes the dial, so the second names nothing.
        @Test func stopTwiceStopsOnce() throws {
            let clock = Clock()
            let performed = Performed()
            let rig = Self.rig(clock, performed)
            rig.host.setMeeting(Self.recording)
            rig.host.showControls()
            clock.now += 1
            let stop = try #require(Self.dial(rig)?.slots[1])
            rig.host.perform(stop.action)
            clock.now += 0.15
            rig.host.perform(stop.action)
            rig.host.dialKey(.activate)
            #expect(performed.actions == [.stopMeeting])
        }

        /// The hub is pinned with the ring on a shelf row when a meeting starts: the ring moves to Pause and a Return
        /// inside 300 ms neither opens the row nor pauses.
        @Test func aHubRowReturnAcrossAMeetingStartDoesNothing() throws {
            let clock = Clock()
            let performed = Performed()
            let rig = Self.rig(clock, performed)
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
            clock.now += 1
            rig.host.dialKey(.down)
            rig.host.setMeeting(Self.recording)
            #expect(rig.canvas.commits.last?.content.focus == .slot(0))
            clock.now += 0.1
            rig.host.dialKey(.activate)
            #expect(performed.actions.isEmpty)
        }
    }
#endif
