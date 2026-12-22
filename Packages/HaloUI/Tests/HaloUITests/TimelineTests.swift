import CoreGraphics
import Foundation
import Testing

import enum SwiftUI.ColorScheme
import class SwiftUI.ImageRenderer
import protocol SwiftUI.View

@testable import HaloUI

@Suite struct TimelineTests {
    private let losAngeles = LibraryTestSupport.calendar("America/Los_Angeles")
    private let now = LibraryTestSupport.now

    @Test(arguments: [false, true])
    @MainActor func copyConfirmationTakesPrecedenceWhileRetrying(dark: Bool) throws {
        try HaloFonts.registerBundledFonts()
        func rowImage(time: String = "10:00", copied: Bool, transcribing: Bool) throws -> CGImage {
            let row = TimelineRowView(
                time: time, title: "Dictation", caption: nil, copied: copied, label: "Dictation",
                transcribing: transcribing, copy: {})
            let renderer = ImageRenderer(
                content: row.frame(width: 400, height: 48)
                    .environment(\.colorScheme, dark ? .dark : .light))
            renderer.scale = 1
            return try #require(renderer.cgImage)
        }
        func pixels(_ image: CGImage) throws -> Data {
            let context = try #require(
                CGContext(
                    data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                    bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return Data(bytes: try #require(context.data), count: image.width * image.height * 4)
        }
        func gutter(_ image: CGImage) throws -> Data {
            let rect = CGRect(
                x: HaloTokens.Layout.contentInset, y: 0, width: HaloTokens.Layout.transcriptTimestampGutter,
                height: CGFloat(image.height))
            return try pixels(#require(image.cropping(to: rect)))
        }

        let confirmation = try rowImage(copied: true, transcribing: false)
        let retryConfirmation = try rowImage(copied: true, transcribing: true)
        #expect(try pixels(retryConfirmation) == pixels(confirmation))
        let retryWithoutConfirmation = try rowImage(copied: false, transcribing: true)
        #expect(try pixels(retryWithoutConfirmation) != pixels(confirmation))
        let idle = try rowImage(copied: false, transcribing: false)
        #expect(try pixels(retryWithoutConfirmation) != pixels(idle))
        let timestamp = try gutter(idle)
        let blank = try rowImage(time: "", copied: false, transcribing: false)
        #expect(try timestamp != gutter(blank), "The sampled gutter must contain a visible timestamp.")
        let replaced = try rowImage(time: "Copied", copied: true, transcribing: false)
        #expect(try timestamp != gutter(replaced), "The sample must detect replacing the timestamp with Copied.")
        for image in [confirmation, retryConfirmation, retryWithoutConfirmation] {
            #expect(try gutter(image) == timestamp, "Copy and retry must preserve the time gutter.")
        }
    }

    @Test func dayHeadersAtTheFixedInstant() {
        let snapshot = LibrarySnapshot(dictations: [
            dictation("a", local(2026, 12, 4, 6, 30), "Send the pricing deck"),
            dictation("b", local(2026, 12, 3, 21, 0), "Book the venue"),
            dictation("c", local(2026, 12, 1, 9, 15), "Draft the agenda"),
        ])
        let rail = state(.home, snapshot).rail(lens: .allTime, kinds: [.dictation], calendar: losAngeles, now: now)
        #expect(rail.dayHeaders.map(\.header) == ["Tuesday", "Yesterday", "Today"])
        #expect(rail.dayHeaders.map(\.date) == ["Tue, Dec 1", "Thu, Dec 3", "Fri, Dec 4"])
        #expect(rail.rows.map(\.title) == ["Draft the agenda", "Book the venue", "Send the pricing deck"])
        let today = rail.rows[2]
        #expect(today.time == "6:30 AM")
        // One kind is visible, so no row repeats "Dictation"; a dictation with no facts has no second line.
        #expect(today.detail == "")
        #expect(today.accessibilityLabel == "6:30 AM, Send the pricing deck, dictation")
    }

    /// A dictation row carries the facts the Dictations list shows; the kind leads only when kinds are mixed.
    @Test func dictationRowsCarryTheirFacts() {
        let snapshot = LibrarySnapshot(dictations: [
            LibraryItem(
                id: "a", title: "Dictation", createdAt: local(2026, 12, 4, 6, 30), kind: .dictation,
                preview: "Send the pricing deck", appName: "Mail", audioMilliseconds: 12_400, recovered: true),
            LibraryItem(
                id: "b", title: "Dictation", createdAt: local(2026, 12, 4, 6, 0), kind: .dictation,
                preview: "Audio only", audioMilliseconds: 3_000, status: .untranscribed),
        ])
        let alone = state(.home, snapshot).rail(lens: .allTime, kinds: [.dictation], calendar: losAngeles, now: now)
        #expect(alone.rows.map(\.detail) == ["0:03 · Not transcribed", "Mail · 0:12 · Recovered"])
        // The app is the caption; the length and the marker (drawn with its status glyph) are the right-hand column,
        // as the Dictations list draws them.
        #expect(alone.rows.map(\.caption) == ["", "Mail"])
        #expect(alone.rows.map(\.ledger.length) == ["0:03", "0:12"])
        #expect(alone.rows.map(\.ledger.marker) == [.notTranscribed, .recovered])
        let mixed = fixture(.home, snapshot).rail(
            lens: .allTime, kinds: [.note, .dictation], calendar: losAngeles, now: now)
        #expect(mixed.rows.first { $0.itemID == "a" }?.detail == "Dictation · Mail · 0:12 · Recovered")
        let list = state(.home, snapshot).list(
            lens: .allTime, kinds: [.dictation], sort: ListSort(), calendar: losAngeles)
        #expect(list.map(\.details) == ["Mail · 0:12 · Recovered", "0:03 · Not transcribed"])
        #expect(list.map(\.shortDetails) == list.map(\.details), "only the fineness has a short form")
    }

    /// Home words a dictation's fineness exactly as the Dictations list does: only below 1000, only without a
    /// marker, and only while fineness is shown.
    @Test func dictationRowsCarryTheListsFineness() {
        let fineness = DictationFineness(
            perMille: 962, line: "96% your words, 4% cleaned up", compactLine: "96% your words",
            popover: "fineness 962")
        let at = local(2026, 12, 4, 6, 30)
        let item = LibraryItem(
            id: "a", title: "Dictation", createdAt: at, kind: .dictation, preview: "Send the pricing deck",
            appName: "TextEdit", audioMilliseconds: 9_000, outcome: .inserted, fineness: fineness)
        let snapshot = LibrarySnapshot(dictations: [item])
        let home = state(.home, snapshot).rail(lens: .allTime, kinds: [.dictation], calendar: losAngeles, now: now)
        #expect(home.rows[0].detail == "TextEdit · 0:09 · 96% your words")
        let clock = DictationsClock(now: now, locale: Locale(identifier: "en_US"), timeZone: losAngeles.timeZone)
        let listed = DictationsViewState.build(
            rows: [
                DictationRowInput(
                    id: "a", createdAt: at, preview: "Send the pricing deck", appName: "TextEdit",
                    audioMilliseconds: 9_000, fineness: fineness)
            ], selection: nil, detail: nil, clock: clock)
        #expect(listed.sections[0].rows[0].ledger == home.rows[0].ledger)
        // The List's Details column has a form that never cuts the words.
        let row = state(.home, snapshot).list(
            lens: .allTime, kinds: [.dictation], sort: ListSort(), calendar: losAngeles)[0]
        #expect(row.details == "TextEdit · 0:09 · 96% your words" && row.shortDetails == "TextEdit · 0:09 · 96%")
        var hidden = state(.home, snapshot)
        hidden.showFineness = false
        let quiet = hidden.rail(lens: .allTime, kinds: [.dictation], calendar: losAngeles, now: now)
        #expect(quiet.rows[0].detail == "TextEdit · 0:09")
    }

    @Test func daylightSavingDayIsOneDay() {
        let newYork = LibraryTestSupport.calendar("America/New_York")
        let early = LibraryTestSupport.local(newYork, 2026, 11, 1, 0, 30)
        let late = LibraryTestSupport.local(newYork, 2026, 11, 1, 23, 30)
        #expect(late.timeIntervalSince(early) == 24 * 3600)  // 23 wall-clock hours plus the repeated hour
        let snapshot = LibrarySnapshot(dictations: [dictation("a", early, "Early"), dictation("b", late, "Late")])
        let rail = state(.dictations, snapshot).rail(lens: .allTime, kinds: [.dictation], calendar: newYork, now: now)
        // One Sunday, then the Today header that holds the now line.
        #expect(rail.dayHeaders.map(\.header) == ["Sunday", "Today"])
        #expect(rail.rows.map(\.title) == ["Early", "Late"])
    }

    @Test func timelineCallsTheDayBeforeASkippedMidnightYesterday() {
        let calendar = LibraryTestSupport.calendar("America/Sao_Paulo")
        let sunday = LibraryTestSupport.local(calendar, 2018, 11, 4, 12)
        let snapshot = LibrarySnapshot(dictations: [
            dictation("sunday", sunday, "Sunday item"),
            dictation("saturday", LibraryTestSupport.local(calendar, 2018, 11, 3, 12), "Saturday item"),
            dictation("friday", LibraryTestSupport.local(calendar, 2018, 11, 2, 12), "Friday item"),
        ])
        let rail = state(.home, snapshot).rail(lens: .allTime, kinds: [.dictation], calendar: calendar, now: sunday)
        // The rail reads oldest first (improve-timeline D2).
        #expect(rail.dayHeaders.map(\.header) == ["Friday", "Yesterday", "Today"])
    }

    @Test func tagInTheLensMatchesDescendants() {
        let tags = [
            LibraryTag(id: "t1", path: "project"), LibraryTag(id: "t2", path: "project/halo"),
            LibraryTag(id: "t3", path: "projects"), LibraryTag(id: "t4", path: "other"),
        ]
        let snapshot = LibrarySnapshot(
            notes: [
                note("n1", "Root", local(2026, 12, 4, 6), tags: ["t1"]),
                note("n2", "Halo", local(2026, 12, 4, 5), tags: ["t2"]),
                note("n3", "Plural", local(2026, 12, 4, 4), tags: ["t3"]),
                note("n4", "Other", local(2026, 12, 4, 3), tags: ["t4"]),
            ],
            dictations: [dictation("d", local(2026, 12, 4, 2), "Spoken")],
            tags: tags)
        let lens = Lens(tagPaths: ["Project"])
        let rail = fixture(.home, snapshot).rail(
            lens: lens, kinds: [.note, .dictation], calendar: losAngeles, now: now)
        #expect(rail.rows.map(\.title) == ["Halo", "Root"])
    }

    @Test func sharedRangeSurvivesAModeSwitch() {
        let memory = ViewModeMemory(defaults: LibraryTestSupport.defaults())
        let week = LensRangeOption.thisWeek.interval(now: now, calendar: losAngeles)
        let lens = Lens(range: week)
        memory.set(.list, for: .home)
        #expect(memory.mode(for: .home) == .list)
        #expect(lens.range == week)
        #expect(LensRangeOption.option(for: lens.range, now: now, calendar: losAngeles) == .thisWeek)
        #expect(LibraryFormat.relativeRangePhrase(week!, calendar: losAngeles, now: now) == "this week")
    }

    @Test func rangeFiltersList() {
        let snapshot = LibrarySnapshot(dictations: [
            dictation("a", local(2026, 12, 4, 6, 30), "Today one"),
            dictation("b", local(2026, 12, 3, 21, 0), "Yesterday one"),
        ])
        let today = Lens(range: LensRangeOption.today.interval(now: now, calendar: losAngeles))
        #expect(today.showsClear)
        let rows = state(.home, snapshot).list(lens: today, kinds: [.dictation], sort: ListSort(), calendar: losAngeles)
        #expect(rows.map(\.title) == ["Today one"])
        #expect(rows[0].created == "12/04/2026 6:30 AM")
        #expect(rows[0].kindTitle == "Dictation")
    }

    @Test func kindsArePerSection() {
        let registry = LibraryTestSupport.fixtureRegistry
        var selection = KindSelection()
        #expect(selection.kinds(in: .home, registry: registry) == [.note, .dictation])
        #expect(selection.option(in: .home, registry: registry) == .all)
        #expect(KindSelection.options(registry: registry) == [.all, .kind(.note), .kind(.dictation)])
        #expect(KindSelection.options(registry: registry).map(\.title) == ["All kinds", "Notes", "Dictations"])
        selection.choose(.kind(.dictation), in: .home)
        // Going to Notes and back leaves both choices as they were.
        #expect(selection.kinds(in: .notes, registry: registry) == [.note])
        #expect(selection.kinds(in: .home, registry: registry) == [.dictation])
        #expect(selection.option(in: .home, registry: registry) == .kind(.dictation))
        #expect(
            KindSelection.options(registry: .shipping) == [.all, .kind(.note), .kind(.meeting), .kind(.dictation)])
        #expect(KindSelection.options(registry: LibraryTestSupport.dictationsOnly).isEmpty)
    }

    @Test func filteredEmptyNamesTheRange() {
        let snapshot = LibrarySnapshot(dictations: [dictation("b", local(2026, 12, 3, 21, 0), "Yesterday one")])
        let home = state(.home, snapshot)
        let day = LensRangeOption.today.interval(now: now, calendar: losAngeles)
        let content = home.content(lens: Lens(range: day), kinds: [.dictation], calendar: losAngeles, now: now)
        guard case .filteredEmpty(let empty) = content else {
            Issue.record("expected the filtered-empty state, got \(content)")
            return
        }
        #expect(empty.title == "Nothing in this range")
        #expect(empty.sentence == "Nothing on Friday, December 4.")
        #expect(empty.actionTitle == "Show All Time")
        #expect(home.content(lens: .allTime, kinds: [.dictation], calendar: losAngeles, now: now) == .items)

        let week = DateInterval(start: local(2026, 12, 1, 0), end: local(2026, 12, 8, 0))
        #expect(LibraryFormat.rangePhrase(week, calendar: losAngeles, now: now) == "from December 1 to 7")
        let span = DateInterval(start: local(2026, 11, 30, 0), end: local(2026, 12, 7, 0))
        #expect(LibraryFormat.rangePhrase(span, calendar: losAngeles, now: now) == "from November 30 to December 6")
        // English words in the locale's order: day first in en_GB.
        let britain = LibraryTestSupport.calendar("America/Los_Angeles", locale: "en_GB")
        #expect(LibraryFormat.rangePhrase(week, calendar: britain, now: now) == "from 1 to 7 December")
        #expect(LibraryFormat.rangePhrase(span, calendar: britain, now: now) == "from 30 November to 6 December")
        #expect(
            LibraryFormat.dayPhrase(local(2026, 11, 29, 12), calendar: losAngeles, now: now) == "Sunday, November 29")
        let years = DateInterval(start: local(2026, 12, 30, 0), end: local(2027, 1, 3, 0))
        #expect(
            LibraryFormat.rangePhrase(years, calendar: losAngeles, now: now)
                == "from December 30, 2026 to January 2, 2027")

        // The library-empty copy is only for an empty section.
        let emptyHome = state(.home, .empty)
        #expect(
            emptyHome.content(lens: Lens(range: day), kinds: [.dictation], calendar: losAngeles, now: now)
                == .libraryEmpty)
    }

    @Test func filteredEmptyNamesADayTouchedForLessThanASecond() throws {
        let calendar = LibraryTestSupport.calendar("America/Sao_Paulo")
        let start = try #require(calendar.date(from: DateComponents(year: 2018, month: 11, day: 4)))
        let midnight = try #require(calendar.date(from: DateComponents(year: 2018, month: 11, day: 5)))
        #expect(calendar.component(.hour, from: start) == 1)
        let snapshot = LibrarySnapshot(dictations: [dictation("older", start.addingTimeInterval(-1), "Older")])
        let home = state(.home, snapshot)
        let exact = DateInterval(start: start, end: midnight)
        let overrun = DateInterval(start: start, end: midnight.addingTimeInterval(0.25))

        guard
            case .filteredEmpty(let exactEmpty) = home.content(
                lens: Lens(range: exact), kinds: [.dictation], calendar: calendar, now: midnight),
            case .filteredEmpty(let overrunEmpty) = home.content(
                lens: Lens(range: overrun), kinds: [.dictation], calendar: calendar, now: midnight)
        else {
            Issue.record("expected both ranges to exclude the older dictation")
            return
        }
        #expect(exactEmpty.sentence == "Nothing on Sunday, November 4.")
        #expect(overrunEmpty.sentence == "Nothing from November 4 to 5.")
    }

    @Test func sortByCreatedAscendingPutsTheOldestFirst() {
        let snapshot = LibrarySnapshot(dictations: [
            dictation("a", local(2026, 12, 4, 6), "Newest"),
            dictation("b", local(2026, 12, 2, 6), "Oldest"),
            dictation("c", local(2026, 12, 3, 6), "Middle"),
        ])
        let home = state(.home, snapshot)
        let ascending = home.list(
            lens: .allTime, kinds: [.dictation], sort: ListSort(key: .created, ascending: true), calendar: losAngeles)
        #expect(ascending.map(\.title) == ["Oldest", "Middle", "Newest"])
        let byTitle = home.list(
            lens: .allTime, kinds: [.dictation], sort: ListSort(key: .title, ascending: true), calendar: losAngeles)
        #expect(byTitle.map(\.title) == ["Middle", "Newest", "Oldest"])
        #expect(
            home.list(lens: .allTime, kinds: [.dictation], sort: ListSort(), calendar: losAngeles).map(\.title)
                == ["Newest", "Middle", "Oldest"])
    }

    @Test func timesFollowTheHourCycle() {
        let us = LibraryTestSupport.calendar("Europe/London", locale: "en_US")
        let gb = LibraryTestSupport.calendar("Europe/London", locale: "en_GB")
        let instant = LibraryTestSupport.local(us, 2026, 12, 4, 14, 18)
        let morning = LibraryTestSupport.local(us, 2026, 12, 4, 6, 41)
        let lastYear = LibraryTestSupport.local(us, 2025, 11, 27, 9, 0)
        // The locale's own `jmm` pattern: a 12-hour hour is never padded; en_GB's 24-hour clock pads as it writes it.
        #expect(LibraryFormat.time(instant, calendar: us) == "2:18 PM")
        #expect(LibraryFormat.time(morning, calendar: us) == "6:41 AM")
        #expect(LibraryFormat.time(instant, calendar: gb) == "14:18")
        #expect(LibraryFormat.time(morning, calendar: gb) == "06:41")
        // The Mac's 24-hour switch rides on the locale's hour cycle, either way round.
        var us24 = Locale.Components(identifier: "en_US")
        us24.hourCycle = .zeroToTwentyThree
        var gb12 = Locale.Components(identifier: "en_GB")
        gb12.hourCycle = .oneToTwelve
        var usOn24 = us
        usOn24.locale = Locale(components: us24)
        var gbOn12 = gb
        gbOn12.locale = Locale(components: gb12)
        #expect(LibraryFormat.time(instant, calendar: usOn24) == "14:18")
        #expect(LibraryFormat.time(morning, calendar: gbOn12) == "6:41 am")
        #expect(LibraryFormat.numericDate(instant, calendar: gb) == "04/12/2026")
        #expect(LibraryFormat.rowDate(instant, calendar: us, now: instant) == "Dec 4")
        #expect(LibraryFormat.rowDate(instant, calendar: gb, now: instant) == "4 Dec")
        #expect(LibraryFormat.rowDate(lastYear, calendar: us, now: instant) == "Nov 27, 2025")
        #expect(LibraryFormat.headerDate(instant, calendar: us, now: instant) == "Fri, Dec 4")
        #expect(LibraryFormat.headerDate(instant, calendar: gb, now: instant) == "Fri 4 Dec")
        #expect(LibraryFormat.headerDate(lastYear, calendar: us, now: instant) == "Thu, Nov 27, 2025")
        // The calendar's month title comes from the locale's template, not a fixed pattern.
        #expect(LibraryFormat.words(instant, "MMMMyyyy", calendar: us) == "December 2026")
        #expect(LibraryFormat.words(instant, "MMMMyyyy", calendar: gb) == "December 2026")
    }

    @Test func hiddenKindsStayOutOfTheTimeline() {
        let snapshot = LibrarySnapshot(
            notes: [note("n", "Hidden note", local(2026, 12, 4, 6))],
            dictations: [dictation("d", local(2026, 12, 4, 5), "Shown")])
        let hidden = LibraryViewState(section: .home, snapshot: snapshot, registry: LibraryTestSupport.dictationsOnly)
        let rail = hidden.rail(lens: .allTime, kinds: [.note, .dictation], calendar: losAngeles, now: now)
        #expect(rail.rows.map(\.title) == ["Shown"])
    }

    @Test func notesShowTheirFolder() {
        let snapshot = LibrarySnapshot(
            notes: [note("n", "Plan", local(2026, 12, 4, 6), folder: "f")],
            folders: [LibraryFolder(id: "f", name: "Work")])
        let rail = fixture(.notes, snapshot).rail(lens: .allTime, kinds: [.note], calendar: losAngeles, now: now)
        #expect(rail.rows.map(\.detail) == ["Work"])
    }

    private func local(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0) -> Date {
        LibraryTestSupport.local(losAngeles, year, month, day, hour, minute)
    }

    private func state(_ section: LibrarySection, _ snapshot: LibrarySnapshot) -> LibraryViewState {
        LibraryViewState(section: section, snapshot: snapshot, registry: .shipping)
    }

    private func fixture(_ section: LibrarySection, _ snapshot: LibrarySnapshot) -> LibraryViewState {
        LibraryViewState(section: section, snapshot: snapshot, registry: LibraryTestSupport.fixtureRegistry)
    }

    private func dictation(_ id: String, _ date: Date, _ preview: String) -> LibraryItem {
        LibraryItem(id: id, title: "Dictation", createdAt: date, kind: .dictation, preview: preview)
    }

    private func note(_ id: String, _ title: String, _ date: Date, tags: [String] = [], folder: String? = nil)
        -> LibraryItem
    {
        LibraryItem(id: id, title: title, createdAt: date, kind: .note, folderID: folder, tagIDs: tags)
    }
}
