import AppKit
import HaloCore
import HaloData
import HaloPlatform
import HaloUI
import Testing

@testable import Halo

/// When the live captions card shows and what it keeps (add-notch-meetings D13), on the meeting coordinator over fakes
/// and a card that only records what it was told.
@MainActor @Suite(.serialized) struct MeetingCaptionsControllerTests {
    typealias Place = MeetingCaptionsController.Place

    private final class Card: MeetingCaptionsSurface {
        private(set) var state: MeetingCaptionsState?
        private(set) var place: Place?
        private(set) var shows = 0
        private(set) var hides = 0

        func show(_ state: MeetingCaptionsState, at place: Place) {
            self.state = state
            self.place = place
            shows += 1
        }

        func hide() {
            state = nil
            place = nil
            hides += 1
        }
    }

    private static let bar = Place(
        anchor: .bar(CGRect(x: 600, y: 92, width: 312, height: 36)),
        visible: CGRect(x: 0, y: 80, width: 1_512, height: 860))

    @MainActor private final class Rig {
        let meetings: MeetingRig
        let card = Card()
        var place: Place? = MeetingCaptionsControllerTests.bar
        var support = MeetingLanguageSupport.live
        private(set) var reads = 0
        private(set) var controller: MeetingCaptionsController!

        init(captionsOn: Bool = true) async throws {
            meetings = try await MeetingRig()
            meetings.settings.showLiveCaptions = captionsOn
            meetings.speech.script { state in
                state.live[.others] = [2: [LiveTranscriptSegmentFixture.make("hello from the call")]]
                state.volatile = [.me: "I think"]
            }
            controller = MeetingCaptionsController(
                .init(
                    coordinator: meetings.coordinator, place: { [unowned self] in place },
                    meeting: { [unowned self] id in
                        reads += 1
                        return try? await meetings.temporary.store.meeting(id: id)
                    },
                    languageSupport: { [unowned self] _ in support }, makeSurface: { [card] in card },
                    locale: Locale(identifier: "en_US")))
        }

        func startCall() async throws -> String {
            meetings.coordinator.callActivityChanged(MeetingRig.zoom())
            await meetings.coordinator.perform(.record)
            return try #require(meetings.coordinator.currentMeetingID)
        }

        /// Ticks until the card shows both sides' words.
        func hear() async -> Bool {
            await meetings.tick(3)
            return await meetings.until { self.card.state?.rows.count == 2 }
        }

        func finish() async {
            await meetings.coordinator.stop(reason: .owner)
            _ = await meetings.until { self.meetings.coordinator.postPass.isIdle }
            meetings.remove()
        }
    }

    @Test func theCardShowsBothSidesWhileAMeetingIsOpen() async throws {
        let rig = try await Rig()
        #expect(rig.card.shows == 0, "no meeting, no card")
        _ = try await rig.startCall()
        #expect(await rig.meetings.until { rig.card.state == .init(message: MeetingCaptionsState.waiting) })
        #expect(await rig.hear())
        #expect(
            rig.card.state?.rows.sorted { $0.name < $1.name } == [
                .init(speaker: .me, name: "Me", text: "I think"),
                .init(speaker: .others, name: "Others", text: "hello from the call"),
            ])
        #expect(rig.card.place == Self.bar)
        #expect(rig.reads == 1, "the meeting is read once, not on every caption")
        // Nothing is spoken for a caption.
        #expect(!rig.meetings.announcements.contains { $0.text.contains("hello") })

        // The bar moved: the card follows with the same words.
        let moved = Place(anchor: .notch(.thisMac), visible: NotchMetrics.thisMac.visibleFrame)
        rig.place = moved
        rig.controller.refresh()
        #expect(rig.card.place == moved && rig.card.state?.rows.count == 2)
        let shows = rig.card.shows
        rig.controller.refresh()
        #expect(rig.card.shows == shows, "nothing changed, nothing drawn")
        await rig.finish()
    }

    enum Hiding: CaseIterable { case switchedOff, notDrawn, stopped }

    /// Every way the card goes away: the words are gone, and the coordinator hands no more over.
    @Test(arguments: Hiding.allCases) func aHiddenCardKeepsNothing(hiding: Hiding) async throws {
        let rig = try await Rig()
        _ = try await rig.startCall()
        #expect(await rig.hear())
        #expect(rig.meetings.coordinator.onCaption != nil)
        switch hiding {
        case .switchedOff: rig.meetings.coordinator.showsLiveCaptions = false
        case .notDrawn:
            // Hidden for an hour, presenting or a locked screen (`theCardFollowsTheMeetingsSurface`).
            rig.place = nil
            rig.controller.refresh()
        case .stopped: await rig.meetings.coordinator.stop(reason: .owner)
        }
        #expect(await rig.meetings.until { rig.card.state == nil })
        #expect(rig.card.hides == 1)
        #expect(rig.meetings.coordinator.onCaption == nil)
        #expect(rig.controller.keptRows.isEmpty)
        #expect(rig.controller.meetingID == nil)

        if hiding != .stopped {
            // Shown again: it starts empty, never with old words.
            rig.meetings.speech.script { $0.volatile = [:] }
            rig.meetings.coordinator.showsLiveCaptions = true
            rig.place = Self.bar
            rig.controller.refresh()
            #expect(await rig.meetings.until { rig.card.state == .init(message: MeetingCaptionsState.waiting) })
        }
        await rig.finish()
    }

    @Test func switchedOffNothingIsCollected() async throws {
        let rig = try await Rig(captionsOn: false)
        _ = try await rig.startCall()
        await rig.meetings.tick(4)
        #expect(rig.meetings.coordinator.onCaption == nil)
        #expect(rig.controller.keptRows.isEmpty)
        #expect(rig.card.shows == 0 && rig.reads == 0)
        await rig.finish()
    }

    @Test func aPauseSaysSoAndResumeGoesOn() async throws {
        let rig = try await Rig()
        _ = try await rig.startCall()
        #expect(await rig.hear())
        await rig.meetings.coordinator.pause()
        #expect(await rig.meetings.until { rig.card.state == .init(message: "Recording paused") })
        await rig.meetings.coordinator.resume()
        #expect(await rig.meetings.until { rig.card.state?.rows.count == 2 })
        await rig.finish()
    }

    /// A new language: the words in the old one go, and a language without captions says so.
    @Test func aNewLanguageClearsTheWords() async throws {
        let rig = try await Rig()
        let id = try await rig.startCall()
        #expect(await rig.hear())
        rig.support = .afterMeeting
        rig.meetings.speech.script { $0.volatile = [:] }
        await rig.meetings.coordinator.setLanguage(.ja, meetingID: id)
        #expect(rig.controller.keptRows.isEmpty)
        #expect(
            await rig.meetings.until {
                rig.card.state == .init(message: MeetingViewState.liveCaptionsUnavailable("Japanese"))
            })
        await rig.finish()
    }

    /// Another answer to In person changes whose words the microphone's are, so the card starts over.
    @Test func turningInPersonOnClearsTheWords() async throws {
        let rig = try await Rig()
        let id = try await rig.startCall()
        #expect(await rig.hear())
        rig.meetings.speech.script { $0.volatile = [:] }
        await rig.meetings.coordinator.setInPerson(true, meetingID: id)
        #expect(rig.controller.keptRows.isEmpty)
        #expect(await rig.meetings.until { rig.card.state == .init(message: MeetingCaptionsState.waiting) })
        await rig.finish()
    }

    @Test func onSpeakersWithoutTheCallsAudioItSaysWhy() async throws {
        let rig = try await Rig()
        rig.meetings.route = .speakers
        rig.meetings.settings.lastProbe = .notGranted
        _ = try await rig.startCall()
        #expect(
            await rig.meetings.until { rig.card.state == .init(message: MeetingCaptionsState.needsCallAudio) })
        await rig.finish()
    }

    @Test func aRenamedCallShowsItsNameAtOnce() async throws {
        let rig = try await Rig()
        let id = try await rig.startCall()
        #expect(await rig.hear())
        _ = try await rig.meetings.temporary.store.renameOthersSpeaker(id: id, label: "Jon", at: Date())
        rig.controller.detailsChanged()
        #expect(await rig.meetings.until { rig.card.state?.rows.contains { $0.name == "Jon" } == true })
        #expect(rig.card.state?.rows.count == 2, "a rename keeps the words")
        #expect(rig.reads == 2)
        await rig.finish()
    }

    /// D6: under the notch or beside the bar, whichever draws the meeting, and nowhere while Halo is hidden for an
    /// hour, hidden for presenting or behind a locked screen.
    @Test func theCardFollowsTheMeetingsSurface() {
        let bar = CGRect(x: 600, y: 92, width: 312, height: 36)
        let usable = CGRect(x: 0, y: 80, width: 1_512, height: 860)
        func place(_ env: NotchEnvironment, bar: (bar: CGRect, usable: CGRect)?) -> Place? {
            MeetingCaptionsController.place(
                presentation: env.bar, meetingOnNotch: env.meetingOnNotch, metrics: .thisMac, bar: bar)
        }
        func environment(
            _ surface: HaloSurface, _ hide: CaptureHideState = .shown, locked: Bool = false, buried: Bool = false
        ) -> NotchEnvironment {
            NotchEnvironment(
                surface: surface, hide: hide, locked: locked, statusItemHidden: buried, capturing: buried)
        }
        #expect(
            place(environment(.island), bar: nil)
                == Place(anchor: .notch(.thisMac), visible: NotchMetrics.thisMac.visibleFrame))
        #expect(place(environment(.floatingBar), bar: (bar, usable)) == Place(anchor: .bar(bar), visible: usable))
        #expect(place(environment(.floatingBar), bar: nil) == nil, "no bar on screen to sit beside")
        for surface in [HaloSurface.island, .floatingBar] {
            for buried in [false, true] {
                for hide in [CaptureHideState.hiddenForOneHour, .hiddenUntilNextLaunch, .hiddenWhilePresenting] {
                    #expect(place(environment(surface, hide, buried: buried), bar: (bar, usable)) == nil, "\(hide)")
                }
                #expect(place(environment(surface, locked: true, buried: buried), bar: (bar, usable)) == nil)
            }
        }
        #expect(
            MeetingCaptionsController.place(
                presentation: .yieldsToIsland, meetingOnNotch: true, metrics: nil, bar: nil) == nil)
    }

    /// The panel takes no click and no focus, sits under every toast and the notch, and asks not to be captured.
    @Test func thePanelStaysOutOfTheWay() throws {
        let panel = MeetingCaptionsPanel()
        #expect(panel.ignoresMouseEvents)
        #expect(!panel.canBecomeKey && !panel.canBecomeMain)
        #expect(panel.level.rawValue == 24)
        #expect(panel.level < .statusBar)
        #expect(panel.level.rawValue < IslandPanelSpec.level)
        #expect(panel.sharingType == .none)
        #expect(panel.collectionBehavior.isSuperset(of: [.canJoinAllSpaces, .fullScreenAuxiliary]))
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        panel.render(.init(message: MeetingCaptionsState.waiting), at: Self.bar)
        let card = panel.frame.insetBy(dx: FloatingBarFrame.shadowMargin, dy: FloatingBarFrame.shadowMargin)
        #expect(card.width == MeetingCaptionsFrame.width)
        #expect(card.minY == 92 + 36 + MeetingCaptionsFrame.gap)
        // The material lies under the card only, not under the room for its shadow.
        let container = try #require(panel.contentView)
        container.layoutSubtreeIfNeeded()
        let material = try #require(container.subviews.compactMap { $0 as? NSVisualEffectView }.first)
        #expect(
            material.frame
                == container.bounds.insetBy(dx: FloatingBarFrame.shadowMargin, dy: FloatingBarFrame.shadowMargin))
        #expect(!panel.isVisible)
    }
}
