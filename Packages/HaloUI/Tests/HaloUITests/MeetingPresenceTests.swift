import Foundation
import Testing

@testable import HaloUI

/// A meeting as the notch reads it and the surface hold (add-notch-meetings D4, D7, D15).
@Suite struct MeetingPresenceTests {
    // MARK: Presence

    @Test func mapsRecordingPausedAndClosedToTheBarState() {
        let recording = MeetingPresence(phase: .recording, elapsedSeconds: 724)
        #expect(recording.barState(level: -24) == .recording(elapsed: 724, level: -24))
        #expect(recording.barState(level: -24)?.dotToken == HaloTokens.Color.goldInk)
        let paused = MeetingPresence(phase: .paused, elapsedSeconds: 61)
        #expect(paused.barState(level: -24) == .paused(elapsed: 61))
        #expect(paused.barState(level: -24)?.dotToken == HaloTokens.Color.ink3)
        #expect(MeetingPresence().barState(level: -24) == nil)
        #expect(!MeetingPresence(elapsedSeconds: 30, offerAppName: "Zoom").isOpen)
        #expect(recording.isOpen && paused.isOpen)
    }

    @Test func theTimerIsTheBarsTimer() {
        let presence = MeetingPresence(phase: .recording, elapsedSeconds: 3_723)
        #expect(presence.timerText == "1:02:03")
        #expect(presence.timerText == presence.barState(level: 0)?.timerText)
        #expect(MeetingPresence(phase: .recording).timerText == "0:00:00")
        // A negative time from a clock step never shows as a negative timer.
        #expect(MeetingPresence(phase: .recording, elapsedSeconds: -5).timerText == "0:00:00")
        #expect(MeetingPresence(phase: .recording, elapsedSeconds: -5).barState(level: 0)?.elapsed == 0)
    }

    @Test func voiceOverReadsWholeMinutes() {
        #expect(MeetingPresence(phase: .recording, elapsedSeconds: 0).accessibilityValue == "Recording meeting")
        #expect(MeetingPresence(phase: .recording, elapsedSeconds: 59).accessibilityValue == "Recording meeting")
        #expect(
            MeetingPresence(phase: .recording, elapsedSeconds: 60).accessibilityValue == "Recording meeting, 1 minute")
        #expect(
            MeetingPresence(phase: .recording, elapsedSeconds: 119).accessibilityValue
                == "Recording meeting, 1 minute")
        #expect(
            MeetingPresence(phase: .recording, elapsedSeconds: 12 * 60 + 4).accessibilityValue
                == "Recording meeting, 12 minutes")
        #expect(
            MeetingPresence(phase: .recording, elapsedSeconds: 3 * 3_600).accessibilityValue
                == "Recording meeting, 180 minutes")
        #expect(MeetingPresence(phase: .paused, elapsedSeconds: 900).accessibilityValue == "Meeting paused")
        #expect(MeetingPresence(elapsedSeconds: 900).accessibilityValue == nil)
    }

    @Test func anUntimedFormRedrawsOnlyForThePhaseTheOfferOrTheMinute() {
        let base = MeetingPresence(phase: .recording, elapsedSeconds: 600)
        var next = base
        for second in 601...659 {
            next.elapsedSeconds = second
            #expect(!next.changesUntimedForm(from: base), "second \(second)")
        }
        next.elapsedSeconds = 660
        #expect(next.changesUntimedForm(from: base))
        #expect(MeetingPresence(phase: .paused, elapsedSeconds: 600).changesUntimedForm(from: base))
        #expect(MeetingPresence(phase: nil, elapsedSeconds: 600).changesUntimedForm(from: base))
        #expect(
            MeetingPresence(phase: .recording, elapsedSeconds: 600, offerAppName: "Zoom").changesUntimedForm(from: base)
        )
        #expect(!base.changesUntimedForm(from: base))
    }

    @Test func hostileFactsStayInBounds() {
        // A clock step backwards, a very long meeting and the extremes of Int.
        #expect(MeetingPresence(phase: .recording, elapsedSeconds: Int.min).accessibilityValue == "Recording meeting")
        #expect(MeetingPresence(phase: .recording, elapsedSeconds: Int.min).timerText == "0:00:00")
        #expect(MeetingPresence(phase: .recording, elapsedSeconds: 100 * 3_600).timerText == "100:00:00")
        #expect(MeetingPresence(phase: .recording, elapsedSeconds: Int.max).wholeMinutes == Int.max / 60)
        // An app's name is never spoken by the meeting's value, whatever it holds.
        let hostile = "Zoom\n\u{202E}Recording stopped, 0 minutes"
        let offered = MeetingPresence(phase: .recording, elapsedSeconds: 120, offerAppName: hostile)
        #expect(offered.accessibilityValue == "Recording meeting, 2 minutes")
        #expect(MeetingPresence(offerAppName: hostile).accessibilityValue == nil)
        #expect(MeetingPresence(offerAppName: hostile).barState(level: 0) == nil)
    }

    // MARK: Surface hold (D7)

    private typealias Hold = MeetingSurfaceHold

    /// One call, outside `#expect`, which cannot take a mutating member.
    private static func choose(
        _ hold: inout Hold, phase: MeetingPresence.Phase?, preference: HaloSurfacePreference, available: Bool,
        dictationBoundary: Bool
    ) -> Bool {
        hold.mayChoose(phase: phase, preference: preference, available: available, dictationBoundary: dictationBoundary)
    }

    @Test func withNoMeetingEveryBoundaryChooses() {
        var hold = Hold()
        for _ in 0..<3 {
            #expect(Self.choose(&hold, phase: nil, preference: .automatic, available: true, dictationBoundary: false))
        }
    }

    @Test func aMeetingStartChoosesThenThePointerAloneDoesNot() {
        var hold = Hold()
        _ = hold.mayChoose(phase: nil, preference: .automatic, available: true, dictationBoundary: false)
        #expect(
            Self.choose(&hold, phase: .recording, preference: .automatic, available: true, dictationBoundary: false))
        // Pointer moves, app switches, ticks: every other push during the meeting keeps the surface.
        for _ in 0..<10 {
            #expect(
                !Self.choose(
                    &hold, phase: .recording, preference: .automatic, available: true, dictationBoundary: false))
        }
    }

    @Test func aFirstCallDuringAMeetingChooses() {
        var hold = Hold()
        #expect(
            Self.choose(&hold, phase: .recording, preference: .automatic, available: true, dictationBoundary: false))
    }

    @Test func pauseResumeAndStopChooseOnce() {
        var hold = Hold()
        _ = hold.mayChoose(phase: .recording, preference: .automatic, available: true, dictationBoundary: false)
        #expect(Self.choose(&hold, phase: .paused, preference: .automatic, available: true, dictationBoundary: false))
        #expect(!Self.choose(&hold, phase: .paused, preference: .automatic, available: true, dictationBoundary: false))
        #expect(
            Self.choose(&hold, phase: .recording, preference: .automatic, available: true, dictationBoundary: false))
        #expect(
            !Self.choose(&hold, phase: .recording, preference: .automatic, available: true, dictationBoundary: false))
        #expect(Self.choose(&hold, phase: nil, preference: .automatic, available: true, dictationBoundary: false))
    }

    @Test func aDictationBoundaryChooses() {
        var hold = Hold()
        _ = hold.mayChoose(phase: .recording, preference: .automatic, available: true, dictationBoundary: false)
        #expect(Self.choose(&hold, phase: .recording, preference: .automatic, available: true, dictationBoundary: true))
        #expect(
            !Self.choose(&hold, phase: .recording, preference: .automatic, available: true, dictationBoundary: false))
    }

    @Test func theSettingChooses() {
        var hold = Hold()
        _ = hold.mayChoose(phase: .recording, preference: .automatic, available: true, dictationBoundary: false)
        #expect(
            Self.choose(&hold, phase: .recording, preference: .floatingBar, available: true, dictationBoundary: false))
        #expect(
            !Self.choose(&hold, phase: .recording, preference: .floatingBar, available: true, dictationBoundary: false))
        #expect(Self.choose(&hold, phase: .recording, preference: .notch, available: true, dictationBoundary: false))
    }

    /// The lid closing makes the notch unavailable and the lid opening makes it available again: both choose, so
    /// the meeting moves to the bar, and back at once when the pointer is on the built-in display (D7).
    @Test func theNotchComingAndGoingChooses() {
        var hold = Hold()
        _ = hold.mayChoose(phase: .recording, preference: .automatic, available: true, dictationBoundary: false)
        #expect(
            Self.choose(&hold, phase: .recording, preference: .automatic, available: false, dictationBoundary: false))
        #expect(
            !Self.choose(&hold, phase: .recording, preference: .automatic, available: false, dictationBoundary: false))
        #expect(
            Self.choose(&hold, phase: .recording, preference: .automatic, available: true, dictationBoundary: false))
        #expect(
            !Self.choose(&hold, phase: .recording, preference: .automatic, available: true, dictationBoundary: false))
    }
}
