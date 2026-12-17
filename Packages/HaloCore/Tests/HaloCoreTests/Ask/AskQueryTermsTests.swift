import Foundation
import HaloCore
import Testing

@Suite struct AskQueryTermsTests {
    static let newYork = TimeZone(identifier: "America/New_York")!

    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = Self.newYork
        return calendar
    }

    func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 10) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    /// Monday, December 7, 2026, 10:00 in New York.
    var monday: Date { date(2026, 12, 7) }

    func parse(_ question: String, now: Date? = nil) -> AskQuery {
        AskQueryTerms.parse(question, now: now ?? monday, calendar: calendar)
    }

    @Test func promiseDevThisWeek() {
        let query = parse("what did I promise Dev this week?")
        #expect(
            query.terms == [AskQuery.Term(text: "promise", prefix: "promis"), AskQuery.Term(text: "dev", prefix: nil)])
        #expect(query.afterDay == "2026-12-06")
        #expect(query.beforeDay == "2026-12-08")
        #expect(!query.terms.contains { $0.text == "week" || $0.text == "this" })
        #expect(!query.dateOnly)
    }

    @Test func yesterdaysDictationsIsDateOnly() {
        let query = parse("Summarize yesterday's dictations")
        #expect(query.dateOnly)
        #expect(query.terms.isEmpty)
        #expect(query.afterDay == "2026-12-06")
        #expect(query.beforeDay == "2026-12-07")
        #expect(query.range == DateInterval(start: date(2026, 12, 6, 0), end: date(2026, 12, 7, 0)))
    }

    @Test func thisMorningIsDateOnly() {
        let query = parse("What did I dictate this morning?")
        #expect(query.dateOnly)
        #expect(query.range == DateInterval(start: date(2026, 12, 7, 0), end: date(2026, 12, 7, 12)))
        #expect(query.afterDay == "2026-12-07")
        #expect(query.beforeDay == "2026-12-08")
    }

    @Test func stems() {
        #expect(AskQueryTerms.stem("promised") == "promis")
        #expect(AskQueryTerms.stem("promise") == "promis")
        #expect(AskQueryTerms.stem("meeting") == "meet")
        #expect(AskQueryTerms.stem("uses") == "uses")
        #expect(AskQueryTerms.stem("notes") == "note")
        #expect(parse("promised").terms == [AskQuery.Term(text: "promised", prefix: "promis")])
        #expect(parse("meeting").terms == [AskQuery.Term(text: "meeting", prefix: "meet")])
        #expect(parse("uses").terms == [AskQuery.Term(text: "uses", prefix: "uses")])
    }

    @Test func shortAndStopWordsAreDropped() {
        let query = parse("is it on the Q3 roadmap or not")
        #expect(query.terms.map(\.text) == ["roadmap"])
        #expect(parse("what did you say?").isEmpty)
    }

    @Test func quotedPhrasesSurvive() {
        let query = parse("where did I say \u{201C}launch plan\u{201D} and \"go to market\"?")
        #expect(query.terms.filter(\.isPhrase).map(\.text) == ["launch plan", "go to market"])
        #expect(query.terms.allSatisfy { $0.isPhrase || !["launch", "plan"].contains($0.text) })
    }

    @Test func weekdaysResolveToTheMostRecentOneBeforeToday() {
        let onMonday = parse("what did I say to Priya on Monday")
        #expect(onMonday.afterDay == "2026-11-30")
        #expect(onMonday.beforeDay == "2026-12-01")
        #expect(onMonday.terms.map(\.text) == ["priya"])
        let friday = parse("Friday's standup")
        #expect(friday.afterDay == "2026-12-04")
        #expect(friday.terms.map(\.text) == ["standup"])
    }

    @Test func otherRanges() {
        #expect(parse("budget today").afterDay == "2026-12-07")
        let lastWeek = parse("budget last week")
        #expect(lastWeek.afterDay == "2026-11-29")
        #expect(lastWeek.beforeDay == "2026-12-06")
        let month = parse("budget this month")
        #expect(month.afterDay == "2026-12-01")
        #expect(month.beforeDay == "2026-12-08")
        let afternoon = parse("budget this afternoon")
        #expect(afternoon.range == DateInterval(start: date(2026, 12, 7, 12), end: date(2026, 12, 7, 18)))
        #expect(parse("budget this quarter").range == nil)
        #expect(parse("budget this quarter").terms.map(\.text) == ["budget", "quarter"])
    }

    @Test func daylightSavingDays() {
        // Sunday, November 1, 2026 has 25 hours in New York; Sunday, March 8, 2026 has 23.
        let fallBack = parse("yesterday", now: date(2026, 11, 2))
        #expect(fallBack.range?.duration == TimeInterval(25 * 3_600))
        #expect(fallBack.afterDay == "2026-11-01")
        #expect(fallBack.beforeDay == "2026-11-02")
        let springForward = parse("yesterday", now: date(2026, 3, 9))
        #expect(springForward.range?.duration == TimeInterval(23 * 3_600))
        #expect(springForward.afterDay == "2026-03-08")
        #expect(springForward.beforeDay == "2026-03-09")
        let lateNight = parse("today", now: date(2026, 11, 1, 23))
        #expect(lateNight.afterDay == "2026-11-01")
        #expect(lateNight.beforeDay == "2026-11-02")
    }

    @Test func historyCuesPreserveScopeTermsAndTime() {
        let query = parse("What did the earlier versions say about Juniper yesterday?")
        #expect(query.includesEarlierVersions)
        #expect(query.terms.map(\.text) == ["juniper"])
        #expect(query.afterDay == "2026-12-06")

        let quoted = parse("Find \"earlier versions\" in Juniper")
        #expect(!quoted.includesEarlierVersions)
        #expect(quoted.terms.filter(\.isPhrase).map(\.text) == ["earlier versions"])
        #expect(!parse("What is the change in the Juniper plan?").includesEarlierVersions)
    }

    @Test func asOfResolvesAnExactInstantSeparatelyFromTheEvidenceWindow() {
        let expected = date(2026, 12, 6, 15).addingTimeInterval(7 * 60)
        let query = parse("Juniper from last week as of yesterday at 3:07 PM?")
        #expect(query.snapshot == .at(expected))
        #expect(query.terms.map(\.text) == ["juniper"])
        #expect(query.beforeDay == "2026-12-06")

        let prefixed = parse("As of December 6, 2026 at 3:07 PM, what about Juniper?")
        #expect(prefixed.snapshot == .at(expected))
        #expect(prefixed.terms.map(\.text) == ["juniper"])
        #expect(prefixed.range == nil)

        let quoted = parse("Find \"as of yesterday\"")
        #expect(quoted.snapshot == nil)
        #expect(quoted.terms == [.init(text: "as of yesterday", isPhrase: true)])
    }

    @Test func asOfResolvesDayPrecisionAndRejectsUnresolvedEventReferences() {
        let january = date(2027, 1, 1, 0)
        #expect(parse("As of yesterday", now: january).snapshot == .at(january.addingTimeInterval(-0.001)))
        #expect(!parse("As of yesterday", now: january).isEmpty)
        #expect(parse("Juniper as of today", now: monday).snapshot == .at(monday))

        // The day ends in the new offset after the fall-back transition.
        let afterFallBack = date(2026, 11, 2, 0)
        #expect(
            parse("Juniper as of yesterday", now: afterFallBack).snapshot
                == .at(afterFallBack.addingTimeInterval(-0.001)))
        #expect(parse("Juniper as of the recurring planning meeting").snapshot == .needsDate)
        #expect(parse("Juniper as of February 30").snapshot == .needsDate)
        #expect(parse("Juniper as of 2026-02-30T10:00:00Z").snapshot == .needsDate)
        #expect(
            parse("Juniper as of 2026-12-06T15:07:00.999-05:00").snapshot
                == .at(date(2026, 12, 6, 15).addingTimeInterval(7 * 60 + 0.999)))
        #expect(parse("Juniper as of").snapshot == .needsDate)
    }

    @Test func nothingToSearch() {
        let query = parse("what is it?")
        #expect(query.isEmpty)
        #expect(!query.dateOnly)
    }
}
