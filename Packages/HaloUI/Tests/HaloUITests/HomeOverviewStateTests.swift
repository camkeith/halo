import Foundation
import HaloCore
import Testing

@testable import HaloUI

/// Home's Overview as one pure value (add-home-dashboard D3, D4, D5): every figure counted from the snapshot, every
/// part absent when it has nothing to say.
@Suite struct HomeOverviewStateTests {
    private let calendar = LibraryTestSupport.calendar("America/Los_Angeles")
    private let registry = LibrarySectionRegistry(shipped: [.home, .notes, .meetings, .dictations])

    /// 2026-12-04, 14:18 in Los Angeles: the afternoon, so Since yesterday is past.
    private var afternoon: Date { LibraryTestSupport.local(calendar, 2026, 12, 4, 14, 18) }
    /// The same Friday at 9:05, inside the morning window.
    private var morning: Date { LibraryTestSupport.local(calendar, 2026, 12, 4, 9, 5) }

    private func header() -> HomeHeader {
        HomeHeader(keyName: "fn", dictations: [], calendar: calendar, now: afternoon)
    }

    private func dictation(
        _ id: String, at date: Date, milliseconds: Int = 12_000, recovered: Bool = false
    ) -> LibraryItem {
        LibraryItem(
            id: id, title: "Dictation", createdAt: date, kind: .dictation, preview: "Send the deck",
            hasCopyText: true, audioMilliseconds: milliseconds, recovered: recovered)
    }

    private func meeting(_ id: String, at date: Date, milliseconds: Int = 1_800_000) -> LibraryItem {
        LibraryItem(
            id: id, title: "Pricing sync", createdAt: date, kind: .meeting, audioMilliseconds: milliseconds,
            meetingPhase: .done)
    }

    private func make(
        _ snapshot: LibrarySnapshot, now: Date? = nil, attention: [HomeOverviewState.AttentionRow] = [],
        live: HomeOverviewState.LiveMeeting? = nil, calendarLine: Bool = false,
        actions: [ActionItemsViewState.Row] = [], yesterdayHidden: Bool = false,
        registry: LibrarySectionRegistry? = nil
    ) -> HomeOverviewState {
        HomeOverviewState.make(
            snapshot: snapshot, registry: registry ?? self.registry, header: header(), attention: attention,
            liveMeeting: live, hasCalendarLine: calendarLine, actions: actions, yesterdayHidden: yesterdayHidden,
            now: now ?? afternoon, calendar: calendar)
    }

    // MARK: Today and the figure lines

    @Test func todayCountsEveryVisibleKindAndNamesNoneWithNothing() {
        let state = make(
            LibrarySnapshot(
                meetings: [meeting("m1", at: afternoon.addingTimeInterval(-7_200), milliseconds: 3_900_000)],
                dictations: [
                    dictation("d1", at: afternoon.addingTimeInterval(-600), milliseconds: 600_000),
                    dictation("d2", at: afternoon.addingTimeInterval(-900), milliseconds: 492_000),
                ]))
        // 18 min 12 s of dictation reads "18 min", never "18:12" (owner, 2026-12-19).
        #expect(state.today?.figures == "1 meeting \u{00B7} 1 hr 5 min \u{00B7} 2 dictations \u{00B7} 18 min")
        #expect(state.today?.latest.map(\.id) == ["d1", "d2", "m1"])
        #expect(state.today?.remaining == 0)
        #expect(state.quiet == nil)
    }

    @Test func onlyDictationsTodayDoesNotMentionMeetings() {
        let state = make(
            LibrarySnapshot(
                dictations: (0..<3).map {
                    dictation("d\($0)", at: afternoon.addingTimeInterval(-60 * Double($0 + 1)), milliseconds: 20_000)
                }))
        #expect(state.today?.figures == "3 dictations \u{00B7} 1 min")
        #expect(state.today?.figures.contains("meeting") == false)
    }

    @Test func latestIsCappedAtFiveAndCountsTheRest() {
        let items = (0..<8).map { dictation("d\($0)", at: afternoon.addingTimeInterval(-60 * Double($0 + 1))) }
        let state = make(LibrarySnapshot(dictations: items))
        #expect(state.today?.latest.count == HomeOverviewState.rowCap)
        #expect(state.today?.latest.map(\.id) == ["d0", "d1", "d2", "d3", "d4"])
        #expect(state.today?.remaining == 3)
    }

    @Test func yesterdayAndTodayAreSplitAtTheCivilMidnightOfTheWindowsZone() {
        let midnight = calendar.startOfDay(for: afternoon)
        let state = make(
            LibrarySnapshot(dictations: [
                dictation("justAfter", at: midnight, milliseconds: 30_000),
                dictation("justBefore", at: midnight.addingTimeInterval(-1), milliseconds: 90_000),
            ]),
            now: morning)
        #expect(state.today?.latest.map(\.id) == ["justAfter"])
        #expect(state.today?.figures == "1 dictation \u{00B7} 30 sec")
        #expect(state.yesterday?.figures == "1 dictation \u{00B7} 2 min")
    }

    /// A kind the registry does not show is never counted, even when the snapshot holds it.
    @Test func hiddenKindsAreNotCounted() {
        let snapshot = LibrarySnapshot(
            meetings: [meeting("m1", at: afternoon.addingTimeInterval(-600))],
            dictations: [dictation("d1", at: afternoon.addingTimeInterval(-300))])
        let state = make(snapshot, registry: LibrarySectionRegistry(shipped: [.home, .dictations]))
        #expect(state.today?.latest.map(\.id) == ["d1"])
        #expect(state.today?.figures == "1 dictation \u{00B7} 12 sec")
    }

    // MARK: Now

    @Test func theLiveMeetingNamesWhenItBeganAndIsNotRepeatedInLatest() {
        let startedAt = afternoon.addingTimeInterval(-800)
        let live = HomeOverviewState.LiveMeeting(id: "m1", title: "Pricing sync", startedAt: startedAt, isPaused: false)
        let state = make(
            LibrarySnapshot(
                meetings: [meeting("m1", at: startedAt)],
                dictations: [dictation("d1", at: afternoon.addingTimeInterval(-60))]),
            live: live)
        #expect(state.showsNow)
        #expect(state.liveMeeting?.line(calendar: calendar) == "Recording since 2:04 PM")
        #expect(state.today?.latest.map(\.id) == ["d1"])
        #expect(state.today?.figures == "1 dictation \u{00B7} 12 sec")
    }

    @Test func aPausedMeetingSaysWhenItStarted() {
        let live = HomeOverviewState.LiveMeeting(
            id: "m1", title: "Pricing sync", startedAt: LibraryTestSupport.local(calendar, 2026, 12, 4, 14, 5),
            isPaused: true)
        #expect(live.line(calendar: calendar) == "Paused, started at 2:05 PM")
    }

    @Test func nowIsDrawnForACalendarLineAlone() {
        #expect(make(LibrarySnapshot(), calendarLine: true).showsNow)
        #expect(!make(LibrarySnapshot()).showsNow)
    }

    // MARK: Due

    private func action(_ id: String, due: String?, status: MeetingActionStatus = .open) -> ActionItemsViewState.Row {
        ActionItemsViewState.Row(
            action: MeetingActionState(
                line: MeetingSummaryLineState(id: id, text: "Send the pricing deck", anchors: []), status: status,
                dueDay: due),
            meetingID: "m1", meeting: "Weekly planning \u{00B7} Dec 1")
    }

    @Test func dueListsTodayAndEarlierOldestFirst() {
        let state = make(
            LibrarySnapshot(),
            actions: [
                action("a", due: "2026-12-04"), action("b", due: "2026-12-01"), action("c", due: "2026-12-05"),
                action("d", due: nil), action("e", due: "2026-11-30", status: .waiting),
                action("f", due: "2026-12-02", status: .done),
            ])
        #expect(state.due.map(\.id) == ["e", "b", "a"])
        #expect(state.due.last?.due == "today")
        #expect(state.due.first?.due == "Mon, Nov 30")
        // The meeting's own day is in the row too: the word says which one is due.
        #expect(state.due.first?.caption == "\(state.due[0].row.meeting) \u{00B7} due Mon, Nov 30")
        #expect(state.dueRemaining == 0)
    }

    /// The stored day is Gregorian whatever calendar the Mac shows: 2026 is year 2569 in the Buddhist calendar and 8
    /// in the Japanese one, which would call every item due, or none.
    @Test(arguments: [Calendar.Identifier.buddhist, .japanese, .islamicUmmAlQura])
    func dueComparesGregorianDaysOnEveryCalendar(identifier: Calendar.Identifier) {
        var other = Calendar(identifier: identifier)
        other.timeZone = calendar.timeZone
        other.locale = calendar.locale
        let state = HomeOverviewState.make(
            snapshot: LibrarySnapshot(), registry: registry, header: header(),
            actions: [action("late", due: "2026-12-01"), action("next", due: "2026-12-05")], now: afternoon,
            calendar: other)
        #expect(state.due.map(\.id) == ["late"])
    }

    @Test func dueIsCappedAtFiveWithTheRestCounted() {
        let rows = (1...8).map { action("a\($0)", due: String(format: "2026-11-%02d", $0 + 10)) }
        let state = make(LibrarySnapshot(), actions: rows)
        #expect(state.due.count == HomeOverviewState.rowCap)
        #expect(state.dueRemaining == 3)
    }

    @Test func spokenDueWordsWithNoDayAreNotDue() {
        var row = action("a", due: nil)
        row.action.duePhrase = "next week"
        #expect(make(LibrarySnapshot(), actions: [row]).due.isEmpty)
    }

    // MARK: Since yesterday

    @Test func sinceYesterdayShowsOnlyInTheMorningAndCanBeHidden() {
        let snapshot = LibrarySnapshot(dictations: [
            dictation("y1", at: morning.addingTimeInterval(-24 * 3_600), milliseconds: 60_000)
        ])
        #expect(make(snapshot, now: morning).yesterday?.figures == "1 dictation \u{00B7} 1 min")
        #expect(make(snapshot, now: morning, yesterdayHidden: true).yesterday == nil)
        #expect(make(snapshot, now: afternoon).yesterday == nil)
        // Noon ends the morning.
        let noon = LibraryTestSupport.local(calendar, 2026, 12, 4, 12, 0)
        #expect(make(snapshot, now: noon).yesterday == nil)
    }

    @Test func sinceYesterdayListsRecoveredDictations() {
        let yesterday = morning.addingTimeInterval(-24 * 3_600)
        let state = make(
            LibrarySnapshot(dictations: [
                dictation("y1", at: yesterday, recovered: true),
                dictation("y2", at: yesterday.addingTimeInterval(-60)),
            ]),
            now: morning)
        #expect(state.yesterday?.recovered.map(\.id) == ["y1"])
    }

    @Test func aMorningWithNothingYesterdayDrawsNoPart() {
        #expect(make(LibrarySnapshot(), now: morning).yesterday == nil)
    }

    // MARK: Quiet and first run

    @Test func anEmptyLibraryIsFirstRun() {
        let state = make(LibrarySnapshot())
        #expect(state.isFirstRun)
        #expect(state.today == nil)
        #expect(state.quiet == nil)
    }

    @Test func aQuietDayNamesTheLastDictation() {
        let state = make(
            LibrarySnapshot(dictations: [
                dictation("old", at: afternoon.addingTimeInterval(-26 * 3_600))
            ]))
        #expect(!state.isFirstRun)
        #expect(state.quiet == "Nothing yet today. Your last dictation was yesterday at 12:18 PM.")
    }

    /// A part with something to say replaces the quiet line: the page never says nothing happened over a row.
    @Test func aQuietDayWithSomethingDueSaysNothingAboutBeingQuiet() {
        let snapshot = LibrarySnapshot(dictations: [dictation("old", at: afternoon.addingTimeInterval(-26 * 3_600))])
        #expect(make(snapshot, actions: [action("a", due: "2026-12-04")]).quiet == nil)
        #expect(make(snapshot, calendarLine: true).quiet == nil)
        #expect(
            make(
                snapshot,
                attention: [
                    .init(
                        id: "microphone", title: "Halo lost microphone access.", detail: nil, status: .problem,
                        actionTitle: "Open")
                ]
            ).quiet == nil)
    }

    @Test func aLibraryWithOnlyMeetingsAndNothingTodayStillAnswers() {
        let state = make(
            LibrarySnapshot(meetings: [meeting("m1", at: afternoon.addingTimeInterval(-50 * 3_600))]))
        #expect(state.quiet == "Nothing yet today.")
    }

    // MARK: Figures

    @Test func durationsAreWrittenWithTheirUnits() {
        #expect(HomeFigures.duration(500, calendar: calendar) == "0 sec")
        #expect(HomeFigures.duration(42_000, calendar: calendar) == "42 sec")
        #expect(HomeFigures.duration(1_092_000, calendar: calendar) == "18 min")
        #expect(HomeFigures.duration(11_160_000, calendar: calendar) == "3 hr 6 min")
        #expect(HomeFigures.duration(3_600_000, calendar: calendar) == "1 hr")
        for milliseconds in [500, 42_000, 1_092_000, 11_160_000] {
            #expect(!HomeFigures.duration(milliseconds, calendar: calendar).contains(":"))
        }
    }

    @Test func aKindWithNoTimedItemsKeepsItsCount() {
        let note = LibraryItem(id: "n1", title: "Plan", createdAt: afternoon, kind: .note)
        #expect(HomeFigures.figure(.note, [note], calendar: calendar) == "1 note")
        #expect(HomeFigures.figure(.note, [], calendar: calendar) == nil)
    }

    // MARK: The seam for later work

    /// Today's library tracks neither organize work nor listening, so neither part claims anything (D8).
    @Test func untrackedWorkDrawsNoLineAndNoZero() {
        let state = make(
            LibrarySnapshot(dictations: [dictation("d1", at: morning.addingTimeInterval(-86_400))]), now: morning)
        #expect(state.yesterday?.changes == [])
        #expect(state.listening.isEmpty && !state.showsNow)
    }

    @Test func aSourceThatTracksItsWorkFillsNowAndSinceYesterday() {
        struct Tracking: HomeOverviewSource {
            func recovered(in items: [LibraryItem], during interval: DateInterval) -> [LibraryItem] { [] }
            func unattendedChanges(during interval: DateInterval) -> HomeReport { .lines(["Filed 2 notes"]) }
            func listening(now: Date) -> HomeReport { .lines(["Always-on is paused"]) }
        }
        let state = HomeOverviewState.make(
            snapshot: .empty, registry: registry, header: header(), now: morning, calendar: calendar,
            source: Tracking())
        #expect(state.yesterday?.changes == ["Filed 2 notes"])
        #expect(state.listening == ["Always-on is paused"] && state.showsNow)
    }

}
