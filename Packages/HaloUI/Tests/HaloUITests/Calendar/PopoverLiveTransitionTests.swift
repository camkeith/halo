import Foundation
import Testing

@testable import HaloUI

/// add-calendar-views D33: the event popover's caption, Join and call line as time passes while it is open.
@Suite struct PopoverLiveTransitionTests {
    private let la = CalendarTestSupport.losAngeles
    private var start: Date { CalendarTestSupport.at(la, 2026, 12, 7, 15, 0) }
    private var end: Date { CalendarTestSupport.at(la, 2026, 12, 7, 15, 30) }

    private func at(minutesFromStart offset: Int) -> Date { start.addingTimeInterval(TimeInterval(offset * 60)) }

    private func live(_ offset: Int, call: Bool = true, recording: Bool = false) -> PopoverLiveTransition {
        PopoverLiveTransition(
            start: start, end: end, now: at(minutesFromStart: offset), hasCallLink: call, recordingLive: recording)
    }

    @Test func beforeTenMinutesJoinIsPlainWithNoCaption() {
        let early = live(-11)
        #expect(early.phase == .upcoming)
        #expect(early.caption == nil)
        #expect(early.join == .plain)
        #expect(early.showsCallLine)
        #expect(early.allowsRecordSwitch)
    }

    @Test func atTenMinutesBeforeTheCaptionAppearsAndJoinBecomesPrimary() {
        let soon = live(-10)
        #expect(soon.phase == .startingSoon)
        #expect(soon.caption == "Starts in 10 min")
        #expect(soon.join == .primary)
        #expect(soon.changesHeight(from: live(-11)))
        #expect(soon.announcement(from: live(-11)) == nil)
    }

    @Test func eachMinuteChangesTheNumberWithNoHeightChange() {
        #expect(live(-6).caption == "Starts in 6 min")
        #expect(live(-1).caption == "Starts in 1 min")
        for minute in -9 ... -1 {
            #expect(!live(minute).changesHeight(from: live(minute - 1)), "minute \(minute)")
        }
        #expect(live(12).caption == "In progress · 18 min left")
        for minute in 1...29 {
            #expect(!live(minute).changesHeight(from: live(minute - 1)), "minute \(minute)")
        }
    }

    @Test func atTheStartTheCaptionChangesTheRecordSwitchLeavesAndVoiceOverHearsStartsNow() {
        let started = live(0)
        #expect(started.phase == .inProgress)
        #expect(started.caption == "In progress · 30 min left")
        #expect(!started.allowsRecordSwitch)
        #expect(!started.showsLiveRecording)
        #expect(started.announcement(from: live(-1)) == "Starts now")
        #expect(started.changesHeight(from: live(-1)))
        #expect(live(0, recording: true).showsLiveRecording)
        #expect(!live(-1, recording: true).showsLiveRecording)
    }

    @Test func atTheEndCaptionCallLineCopyLinkAndJoinLeave() {
        let ended = live(30)
        #expect(ended.phase == .ended)
        #expect(ended.caption == nil)
        #expect(!ended.showsCallLine)
        #expect(ended.join == .hidden)
        #expect(ended.announcement(from: live(29)) == "Ended")
    }

    @Test func atMostOneHeightChangePerTransition() {
        var changes = 0
        for minute in -20...40 where live(minute).changesHeight(from: live(minute - 1)) {
            changes += 1
        }
        // Upcoming to starting soon, starting soon to in progress, in progress to ended.
        #expect(changes == 3)
    }

    @Test func canceledAndAllDayHaveNoJoinCaptionOrRecord() {
        let canceled = PopoverLiveTransition(
            start: start, end: end, now: at(minutesFromStart: -5), isCanceled: true, hasCallLink: true)
        #expect(canceled.join == .hidden && canceled.caption == nil && !canceled.allowsRecordSwitch)
        #expect(!canceled.showsCallLine)
        let allDay = PopoverLiveTransition(
            start: start, end: end, now: at(minutesFromStart: 5), isAllDay: true, hasCallLink: true)
        #expect(allDay.join == .hidden && allDay.caption == nil && !allDay.allowsRecordSwitch)
    }

    @Test func withoutACallLinkThereIsNoJoinButTheCaptionStays() {
        let plain = live(-3, call: false)
        #expect(plain.join == .hidden)
        #expect(!plain.showsCallLine)
        #expect(plain.caption == "Starts in 3 min")
    }
}
