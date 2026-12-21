import Testing

@testable import Halo

/// add-notch-meetings D8: the state Option-Command-R and the app menu read, and the app menu's title decision.
@MainActor struct MeetingCommandStateTests {
    /// Only a recording or paused meeting is open: Option-Command-R and the app menu then stop it, and otherwise they
    /// record. A meeting being written up is not open, so the key records a new one.
    @Test func onlyARecordingOrPausedMeetingIsOpen() {
        #expect(MeetingActivity.recording("m1").isOpen)
        #expect(MeetingActivity.paused("m1").isOpen)
        #expect(!MeetingActivity.processing("m1").isOpen)
        #expect(!MeetingActivity.idle.isOpen)
    }

    /// The app menu acts by the title it showed: Stop Recording Meeting stops, Record Meeting records, and nothing
    /// else stops.
    @Test func theAppMenuActsByTheTitleItShowed() {
        #expect(AppDelegate.meetingMenuItemTitle(open: true) == "Stop Recording Meeting")
        #expect(AppDelegate.meetingMenuItemTitle(open: false) == "Record Meeting")
        #expect(AppDelegate.meetingMenuItemStops(title: AppDelegate.meetingMenuItemTitle(open: true)))
        #expect(!AppDelegate.meetingMenuItemStops(title: AppDelegate.meetingMenuItemTitle(open: false)))
        #expect(!AppDelegate.meetingMenuItemStops(title: "Record Zoom call"))
    }
}
