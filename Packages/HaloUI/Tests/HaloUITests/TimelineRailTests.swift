import Foundation
import Testing

@testable import HaloUI

/// The chronological rail (improve-timeline D2, D3, D5, D6, D10).
@Suite struct TimelineRailTests {
    private let losAngeles = LibraryTestSupport.calendar("America/Los_Angeles")
    /// 07:00 on Friday, December 4, in Los Angeles.
    private let now = LibraryTestSupport.now

    @Test func ascendingAcrossDaysAndWithinADayWithAnIdTie() {
        let tie = local(2026, 12, 4, 6, 0)
        let snapshot = LibrarySnapshot(dictations: [
            dictation("b", tie, "Tie b"),
            dictation("a", tie, "Tie a"),
            dictation("c", local(2026, 12, 4, 5, 0), "Earlier today"),
            dictation("d", local(2026, 12, 2, 9, 0), "Wednesday one"),
            dictation("e", local(2026, 12, 3, 9, 0), "Yesterday one"),
        ])
        let rail = home(snapshot).rail(lens: .allTime, kinds: [.dictation], calendar: losAngeles, now: now)
        #expect(
            outline(rail) == [
                "Wednesday", "Wednesday one", "Yesterday", "Yesterday one", "Today", "Earlier today", "Tie a", "Tie b",
                "now", "runway",
            ])
        #expect(rail.rowIDs == ["dictation:d", "dictation:e", "dictation:c", "dictation:a", "dictation:b"])
        #expect(rail.containsNow)
        #expect(!rail.hasOlder)
    }

    /// Spec scenario "Older above, newer below".
    @Test func olderAboveNewerBelow() {
        let snapshot = LibrarySnapshot(dictations: [
            dictation("t2", local(2026, 12, 4, 10, 30), "10:30 today"),
            dictation("y", local(2026, 12, 3, 9, 0), "09:00 yesterday"),
            dictation("t1", local(2026, 12, 4, 8, 0), "08:00 today"),
        ])
        let noon = local(2026, 12, 4, 12, 0)
        let rail = home(snapshot).rail(lens: .allTime, kinds: [.dictation], calendar: losAngeles, now: noon)
        #expect(rail.rows.map(\.title) == ["09:00 yesterday", "08:00 today", "10:30 today"])
        // 08:00 to 10:30 is more than two hours, so the gap rule (D10) adds its marker between the two rows.
        #expect(
            outline(rail) == [
                "Yesterday", "09:00 yesterday", "Today", "08:00 today", "2 hours later", "10:30 today", "now", "runway",
            ])
    }

    @Test func nowFollowsTheLastItemAtOrBeforeNowAndTheRunwayIsLast() {
        let snapshot = LibrarySnapshot(dictations: [
            dictation("later", local(2026, 12, 4, 9, 0), "After now"),
            dictation("at", now, "At now"),
            dictation("early", local(2026, 12, 4, 6, 0), "Before now"),
        ])
        let rail = home(snapshot).rail(lens: .allTime, kinds: [.dictation], calendar: losAngeles, now: now)
        #expect(outline(rail) == ["Today", "Before now", "At now", "now", "After now", "runway"])
        #expect(rail.entries.last?.id == RailEntry.runwayID)
        guard case .now(let instant) = rail.entries.first(where: { $0.id == RailEntry.nowID })?.kind else {
            Issue.record("expected a now entry")
            return
        }
        #expect(instant == now)
        // The rail ends at now: the row after now does not link above.
        #expect(cell("dictation:later", rail)?.linksAbove == false)
        #expect(cell("dictation:at", rail)?.linksBelow == true)
    }

    @Test func todayHeaderAndNowWithNoItemToday() {
        let snapshot = LibrarySnapshot(dictations: [dictation("y", local(2026, 12, 3, 9, 0), "Yesterday one")])
        let rail = home(snapshot).rail(lens: .allTime, kinds: [.dictation], calendar: losAngeles, now: now)
        #expect(outline(rail) == ["Yesterday", "Yesterday one", "Today", "now", "runway"])
        #expect(cell("dictation:y", rail)?.linksBelow == false)
        let week = Lens(range: LensRangeOption.thisWeek.interval(now: now, calendar: losAngeles))
        let thisWeek = home(snapshot).rail(lens: week, kinds: [.dictation], calendar: losAngeles, now: now)
        #expect(outline(thisWeek) == ["Yesterday", "Yesterday one", "Today", "now", "runway"])
    }

    @Test func aRangeThatEndsBeforeNowHasNoNowAndNoRunway() {
        let snapshot = LibrarySnapshot(dictations: [
            dictation("old", local(2026, 11, 24, 9, 0), "Last week"),
            dictation("new", local(2026, 12, 4, 6, 0), "Today"),
        ])
        let lastWeek = Lens(range: DateInterval(start: local(2026, 11, 22, 0), end: local(2026, 11, 29, 0)))
        let rail = home(snapshot).rail(lens: lastWeek, kinds: [.dictation], calendar: losAngeles, now: now)
        #expect(outline(rail) == ["Tuesday", "Last week"])
        #expect(!rail.containsNow)
        #expect(!rail.entries.contains { $0.id == RailEntry.runwayID })
    }

    @Test func noRailWhenTheRangeAdmitsNothing() {
        let snapshot = LibrarySnapshot(dictations: [dictation("y", local(2026, 12, 3, 9, 0), "Yesterday one")])
        let today = Lens(range: LensRangeOption.today.interval(now: now, calendar: losAngeles))
        let rail = home(snapshot).rail(lens: today, kinds: [.dictation], calendar: losAngeles, now: now)
        #expect(rail.entries.isEmpty)
        #expect(rail.rowIDs.isEmpty)
        #expect(!rail.containsNow)
        #expect(home(.empty).rail(lens: .allTime, kinds: [.dictation], calendar: losAngeles, now: now).entries.isEmpty)
    }

    @Test func linksJoinADayAndBreakAtDayHeaders() {
        let snapshot = LibrarySnapshot(dictations: [
            dictation("y1", local(2026, 12, 3, 9, 0), "Y1"),
            dictation("y2", local(2026, 12, 3, 10, 0), "Y2"),
            dictation("t1", local(2026, 12, 4, 5, 0), "T1"),
            dictation("t2", local(2026, 12, 4, 6, 0), "T2"),
        ])
        let rail = home(snapshot).rail(lens: .allTime, kinds: [.dictation], calendar: losAngeles, now: now)
        #expect(cell("dictation:y1", rail) == RailCell(mark: .dot, linksAbove: false, linksBelow: true))
        #expect(cell("dictation:y2", rail) == RailCell(mark: .dot, linksAbove: true, linksBelow: false))
        #expect(cell("dictation:t1", rail) == RailCell(mark: .dot, linksAbove: false, linksBelow: true))
        // The last item at or before now on today links down to the now line.
        #expect(cell("dictation:t2", rail) == RailCell(mark: .dot, linksAbove: true, linksBelow: true))
    }

    @Test func gapsWithinADay() {
        let afternoon = local(2026, 12, 4, 13, 0)
        let three = home(
            LibrarySnapshot(dictations: [
                dictation("a", local(2026, 12, 4, 9, 0), "Nine"), dictation("b", local(2026, 12, 4, 12, 30), "Half"),
            ])
        ).rail(lens: .allTime, kinds: [.dictation], calendar: losAngeles, now: afternoon)
        #expect(outline(three) == ["Today", "Nine", "3 hours later", "Half", "now", "runway"])
        #expect(three.entries.first { $0.gapText != nil }?.id == "gap:dictation:b")
        // The rail runs on through a gap (dotted by the view).
        #expect(cell("dictation:a", three)?.linksBelow == true)
        #expect(cell("dictation:b", three)?.linksAbove == true)

        let exactly = home(
            LibrarySnapshot(dictations: [
                dictation("a", local(2026, 12, 4, 9, 0), "Nine"), dictation("b", local(2026, 12, 4, 11, 0), "Eleven"),
            ])
        ).rail(lens: .allTime, kinds: [.dictation], calendar: losAngeles, now: afternoon)
        #expect(outline(exactly) == ["Today", "Nine", "Eleven", "now", "runway"])

        let justOver = home(
            LibrarySnapshot(dictations: [
                dictation("a", local(2026, 12, 4, 9, 0), "Nine"),
                dictation("b", local(2026, 12, 4, 11, 0).addingTimeInterval(1), "Just over"),
            ])
        ).rail(lens: .allTime, kinds: [.dictation], calendar: losAngeles, now: afternoon)
        #expect(outline(justOver) == ["Today", "Nine", "2 hours later", "Just over", "now", "runway"])
    }

    /// Spec scenario "A gap opens while the window is open".
    @Test func aGapBeforeNowOpensAsTheClockMoves() {
        let snapshot = LibrarySnapshot(dictations: [dictation("a", local(2026, 12, 4, 9, 0), "Nine")])
        let early = home(snapshot).rail(
            lens: .allTime, kinds: [.dictation], calendar: losAngeles, now: local(2026, 12, 4, 10, 30))
        #expect(outline(early) == ["Today", "Nine", "now", "runway"])
        let late = home(snapshot).rail(
            lens: .allTime, kinds: [.dictation], calendar: losAngeles, now: local(2026, 12, 4, 12, 30))
        #expect(outline(late) == ["Today", "Nine", "3 hours later", "now", "runway"])
        #expect(late.entries.contains { $0.id == "gap:now" })
    }

    @Test func noGapAcrossDays() {
        let snapshot = LibrarySnapshot(dictations: [
            dictation("y", local(2026, 12, 3, 20, 0), "Evening"),
            dictation("t", local(2026, 12, 4, 6, 0), "Morning"),
        ])
        let rail = home(snapshot).rail(lens: .allTime, kinds: [.dictation], calendar: losAngeles, now: now)
        #expect(!rail.entries.contains { $0.gapText != nil })
    }

    @Test func pagesCutAtWholeDays() {
        // 1,000 dictations, 20 a day over the 50 days ending today, all before now.
        var items: [LibraryItem] = []
        for day in 0..<50 {
            for index in 0..<20 {
                let at = losAngeles.date(byAdding: .day, value: -day, to: local(2026, 12, 4, 5, index))!
                items.append(dictation("d\(day)-\(index)", at, "Day \(day) item \(index)"))
            }
        }
        let state = home(LibrarySnapshot(dictations: items))
        let first = state.rail(lens: .allTime, kinds: [.dictation], calendar: losAngeles, now: now)
        #expect(first.rowIDs.count >= TimelineRail.pageSize)
        #expect(first.hasOlder)
        #expect(rowsPerDay(first).allSatisfy { $0 == 20 })
        #expect(first.entries.last?.id == RailEntry.runwayID)

        let extended = state.rail(lens: .allTime, kinds: [.dictation], calendar: losAngeles, now: now, limit: 210)
        #expect(extended.rowIDs.count == 220)
        #expect(rowsPerDay(extended).allSatisfy { $0 == 20 })

        let second = state.rail(lens: .allTime, kinds: [.dictation], calendar: losAngeles, now: now, limit: 400)
        #expect(second.rowIDs.count == 400)
        #expect(second.hasOlder)
        #expect(Array(second.rowIDs.suffix(first.rowIDs.count)) == first.rowIDs)

        let all = state.rail(lens: .allTime, kinds: [.dictation], calendar: losAngeles, now: now, limit: 1_000)
        #expect(all.rowIDs.count == 1_000)
        #expect(!all.hasOlder)
    }

    @Test func anOversizedDayIsCutInsideTheDay() {
        var items = (0..<500).map { index in
            dictation("t\(index)", local(2026, 12, 4, 0, 0).addingTimeInterval(Double(index) * 8), "Today \(index)")
        }
        items.append(dictation("y", local(2026, 12, 3, 9, 0), "Yesterday one"))
        let rail = home(LibrarySnapshot(dictations: items)).rail(
            lens: .allTime, kinds: [.dictation], calendar: losAngeles, now: now)
        #expect(rail.rowIDs.count == TimelineRail.pageSize)
        #expect(rail.hasOlder)
        #expect(outline(rail).first == "Today")
        #expect(rail.rowIDs.first == "dictation:t300")
    }

    @Test func theMemoReusesUnchangedRowsAndReformatsChangedOnes() {
        let memo = TimelineRowMemo()
        var snapshot = LibrarySnapshot(dictations: [
            dictation("a", local(2026, 12, 4, 5, 0), "First"),
            dictation("b", local(2026, 12, 4, 6, 0), "Second"),
        ])
        let first = home(snapshot).rail(
            lens: .allTime, kinds: [.dictation], calendar: losAngeles, now: now, memo: memo)
        #expect(memo.count == 2)
        let again = home(snapshot).rail(
            lens: .allTime, kinds: [.dictation], calendar: losAngeles, now: now, memo: memo)
        #expect(again == first)
        #expect(memo.count == 2)

        snapshot.dictations[1].preview = "Second, edited"
        let changed = home(snapshot).rail(
            lens: .allTime, kinds: [.dictation], calendar: losAngeles, now: now, memo: memo)
        #expect(outline(changed) == ["Today", "First", "Second, edited", "now", "runway"])
        #expect(memo.count == 2)

        // Turning fineness off reformats the row.
        snapshot.dictations[1].audioMilliseconds = 9_000
        snapshot.dictations[1].outcome = .inserted
        snapshot.dictations[1].fineness = DictationFineness(
            perMille: 962, line: "96% your words, 4% cleaned up", compactLine: "96% your words",
            popover: "fineness 962")
        let shown = home(snapshot).rail(
            lens: .allTime, kinds: [.dictation], calendar: losAngeles, now: now, memo: memo)
        #expect(shown.rows.last?.detail == "0:09 · 96% your words")
        var quiet = home(snapshot)
        quiet.showFineness = false
        let hidden = quiet.rail(lens: .allTime, kinds: [.dictation], calendar: losAngeles, now: now, memo: memo)
        #expect(hidden.rows.last?.detail == "0:09")
    }

    @Test func pinnedDayIsTheTopVisibleEntrysDayUnlessItsHeaderShows() {
        let snapshot = LibrarySnapshot(dictations: [
            dictation("y1", local(2026, 12, 3, 9, 0), "Y1"),
            dictation("y2", local(2026, 12, 3, 10, 0), "Y2"),
            dictation("y3", local(2026, 12, 3, 11, 0), "Y3"),
            dictation("t1", local(2026, 12, 4, 5, 0), "T1"),
        ])
        let rail = home(snapshot).rail(lens: .allTime, kinds: [.dictation], calendar: losAngeles, now: now)
        let pinned = rail.pinnedDay(visible: ["dictation:y2", "dictation:y3", "dictation:t1"])
        #expect(pinned?.header == "Yesterday")
        #expect(pinned?.date == "Thu, Dec 3")
        let yesterdayHeader = rail.entries.first { $0.id.hasPrefix("day:") }!.id
        #expect(rail.pinnedDay(visible: [yesterdayHeader, "dictation:y1", "dictation:y2"]) == nil)
        #expect(rail.pinnedDay(visible: []) == nil)
        let today = rail.pinnedDay(visible: ["dictation:t1", RailEntry.nowID])
        #expect(today?.header == "Today")
    }

    @Test func marksFollowTheKind() {
        #expect(RailMark(kind: .dictation) == .dot)
        #expect(RailMark(kind: .note) == .square)
        #expect(RailMark(kind: .meeting) == .ring)
        let snapshot = LibrarySnapshot(
            meetings: [LibraryItem(id: "m", title: "Standup", createdAt: local(2026, 12, 4, 4, 0), kind: .meeting)],
            notes: [LibraryItem(id: "n", title: "Plan", createdAt: local(2026, 12, 4, 5, 0), kind: .note)],
            dictations: [dictation("d", local(2026, 12, 4, 6, 0), "Spoken")])
        let registry = LibrarySectionRegistry(shipped: [.home, .notes, .meetings, .dictations])
        let state = LibraryViewState(section: .home, snapshot: snapshot, registry: registry)
        let rail = state.rail(
            lens: .allTime, kinds: [.meeting, .note, .dictation], calendar: losAngeles, now: now)
        #expect(cell("meeting:m", rail)?.mark == .ring)
        #expect(cell("note:n", rail)?.mark == .square)
        #expect(cell("dictation:d", rail)?.mark == .dot)
    }

    @Test func rowLabelsAreUnchanged() {
        let snapshot = LibrarySnapshot(dictations: [dictation("a", local(2026, 12, 4, 6, 30), "Send the pricing deck")])
        let rail = home(snapshot).rail(lens: .allTime, kinds: [.dictation], calendar: losAngeles, now: now)
        #expect(rail.rows.map(\.accessibilityLabel) == ["06:30 AM, Send the pricing deck, dictation"])
        #expect(RailEntry(id: "gap:x", kind: .gap(hours: 3)).gapText == "3 hours later")
    }

    // MARK: Helpers

    /// Each entry as text: a day's header, a row's title, a gap's text, "now" and "runway".
    private func outline(_ rail: TimelineRail) -> [String] {
        rail.entries.map { entry in
            switch entry.kind {
            case .day(let header, _, _): header
            case .row(let row, _): row.title
            case .gap: entry.gapText ?? ""
            case .now: "now"
            case .runway: "runway"
            }
        }
    }

    private func cell(_ id: String, _ rail: TimelineRail) -> RailCell? {
        for entry in rail.entries where entry.id == id {
            if case .row(_, let cell) = entry.kind { return cell }
        }
        return nil
    }

    /// Row counts between day headers.
    private func rowsPerDay(_ rail: TimelineRail) -> [Int] {
        var counts: [Int] = []
        for entry in rail.entries {
            switch entry.kind {
            case .day: counts.append(0)
            case .row: counts[counts.count - 1] += 1
            default: break
            }
        }
        return counts.filter { $0 > 0 }
    }

    private func local(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0) -> Date {
        LibraryTestSupport.local(losAngeles, year, month, day, hour, minute)
    }

    private func home(_ snapshot: LibrarySnapshot) -> LibraryViewState {
        LibraryViewState(section: .home, snapshot: snapshot, registry: .shipping)
    }

    private func dictation(_ id: String, _ date: Date, _ preview: String) -> LibraryItem {
        LibraryItem(id: id, title: "Dictation", createdAt: date, kind: .dictation, preview: preview)
    }
}

extension TimelineRail {
    /// The rail's rows in drawing order (tests only).
    var rows: [TimelineRow] {
        entries.compactMap { entry in
            if case .row(let row, _) = entry.kind { return row }
            return nil
        }
    }

    /// The day entries' headers in drawing order (tests only).
    var dayHeaders: [(header: String, date: String)] {
        entries.compactMap { entry in
            if case .day(let header, let date, _) = entry.kind { return (header, date) }
            return nil
        }
    }
}
