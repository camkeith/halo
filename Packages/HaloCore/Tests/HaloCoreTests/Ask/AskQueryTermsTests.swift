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

    /// São Paulo's clocks skipped midnight on November 4, 2018.
    @Test func aDayAfterASkippedMidnightEndsAtTheNextMidnight() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Sao_Paulo"))
        let start = try #require(ISO8601DateFormatter().date(from: "2018-11-04T03:00:00Z"))
        let end = try #require(ISO8601DateFormatter().date(from: "2018-11-05T02:00:00Z"))
        for (question, now) in [
            ("today", end.addingTimeInterval(-60)), ("yesterday", end.addingTimeInterval(60)),
            ("cobalt on 2018-11-04", end),
        ] {
            let query = AskQueryTerms.parse(question, now: now, calendar: calendar)
            #expect(query.range == DateInterval(start: start, end: end), "\(question)")
            #expect(query.beforeDay == "2018-11-05")
        }
        let month = AskQueryTerms.parse("this month", now: end.addingTimeInterval(-60), calendar: calendar)
        #expect(month.range?.end == end)
    }

    @Test(arguments: [
        "cobalt on 2026-03-08", "cobalt during March 8, 2026", "what about cobalt from 8 March 2026?",
        "On March 8th, 2026 cobalt",
    ])
    func aFullDateIsItsLocalDay(question: String) {
        let query = parse(question)
        #expect(query.range == DateInterval(start: date(2026, 3, 8, 0), end: date(2026, 3, 9, 0)))
        #expect(query.range?.duration == TimeInterval(23 * 3_600))
        #expect(query.terms.map(\.text) == ["cobalt"])
    }

    @Test func aFullDateInTheCalendarsLanguage() {
        var french = calendar
        french.locale = Locale(identifier: "fr_FR")
        let query = AskQueryTerms.parse("cobalt le 8 mars 2026", now: monday, calendar: french)
        #expect(query.afterDay == "2026-03-08")
        #expect(query.beforeDay == "2026-03-09")
        #expect(query.terms.map(\.text) == ["cobalt"])
        #expect(AskQueryTerms.parse("cobalt le 30 février 2026", now: monday, calendar: french).range == nil)
    }

    @Test(arguments: [
        "cobalt since 2026-03-08", "cobalt before March 8, 2026", "cobalt on 2026-02-30", "cobalt on September 3",
        "cobalt from 2026-03-08 to 2026-03-09", "cobalt on 2027-03-08", "the 2026-03-08 cobalt invoice",
    ])
    func aDateThatNamesNoSingleDayStaysInTheWords(question: String) {
        let query = parse(question)
        #expect(query.range == nil)
        #expect(query.terms.contains { $0.text == "cobalt" })
        #expect(query.terms.count > 1 || question.hasSuffix("September 3"))
    }

    @Test func aRelativeDayWinsOverADateInTheSameQuestion() {
        let query = parse("what did I say yesterday about moving to ship on 2026-03-08")
        #expect(query.afterDay == "2026-12-06")
    }

    @Test func lastMonthIsTheWholeMonthBeforeThisOne() {
        let query = parse("budget last month")
        #expect(query.range == DateInterval(start: date(2026, 11, 1, 0), end: date(2026, 12, 1, 0)))
        #expect(query.terms.map(\.text) == ["budget"])
        #expect(parse("last month", now: date(2027, 1, 5)).afterDay == "2026-12-01")
    }

    /// A question about a longer time must not read one day or month and miss the rest.
    @Test(arguments: [
        "cobalt from March 8, 2026 until now", "cobalt from March 8, 2026 onwards", "cobalt from 2026-03-08 on",
        "cobalt from 8 March 2026 to April", "cobalt from 2026-03-08 through the summer",
        "cobalt ticket on 2026-03-08-17",
        "cobalt since last month", "cobalt before last month", "the last month of the cobalt lease",
        "cobalt first and last month deposit", "every last month of cobalt", "our last month in the cobalt flat",
        "cobalt from March 8, 2026, until now", "cobalt from March 8, 2026 up to now",
        "cobalt on March 8, 2026 or later", "cobalt on March 8, 2026 and after",
        "cobalt from March 8, 2026 until today",
        "cobalt from March 8, 2026 and March 9", "cobalt from March 8, 2026 \u{2014} March 12",
        "cobalt from March 8, 2026 \u{2192} March 12", "anything about cobalt not on 2026-03-08",
        "cobalt between March 8, 2026 and March 12, 2026", "cobalt on or after March 8, 2026",
        "cobalt le 8 mars 2026 au 12 mars", "cobalt from last month until now", "cobalt from last month on",
        "cobalt since the beginning of last month", "cobalt up to last month", "cobalt by last month",
        "cobalt through last month", "cobalt except last month", "cobalt not last month",
        "cobalt older than last month",
        "cobalt prior to last month", "cobalt between last month and now", "cobalt this month and last month",
        "cobalt since yesterday", "cobalt before yesterday", "cobalt until today", "cobalt since Monday",
        "cobalt from Monday to Friday", "cobalt since last week", "cobalt, yesterday or later",
        "how has cobalt moved since the meeting on March 8, 2026", "cobalt after the call on March 8, 2026",
        "cobalt since we met on Monday", "cobalt starting from March 8, 2026", "cobalt on March 8, 2026 & March 11",
        "cobalt from March 8, 2026 all the way to March 12", "cobalt from March 8, 2026 going forward",
        "cobalt in the last week of November",
    ])
    func anOpenOrLongerTimeNamesNoSingleDayOrMonth(question: String) {
        let query = parse(question)
        #expect(query.range == nil)
        #expect(query.terms.contains { $0.text == "cobalt" })
    }

    @Test func aDayFollowedByOtherWordsIsStillThatDay() {
        #expect(parse("what did Jon say on March 8, 2026 on the cobalt call").afterDay == "2026-03-08")
        #expect(parse("what came from 2026-03-08 about cobalt").afterDay == "2026-03-08")
    }

    /// With nothing else to search for, the dates are the whole question, so the whole time is read. Now is Monday
    /// December 7. A nil day is an open end.
    @Test(
        arguments: [
            ("what did I say since yesterday", "2026-12-06", "2026-12-08"),
            ("what did I dictate from yesterday until now", "2026-12-06", "2026-12-08"),
            ("what did I say since Monday", "2026-11-30", "2026-12-08"),
            ("what did I say since the beginning of last month", "2026-11-01", "2026-12-08"),
            ("what did I say yesterday or later", "2026-12-06", "2026-12-08"),
            ("what did I say after March 8, 2026", "2026-03-08", "2026-12-08"),
            ("what did I say from March 8, 2026 onwards", "2026-03-08", "2026-12-08"),
            ("what did I say from March 8, 2026, until today", "2026-03-08", "2026-12-08"),
            ("what did I say between last month and now", "2026-11-01", "2026-12-08"),
            ("what did I do until Tuesday", nil, "2026-12-02"), ("everything up to last month", nil, "2026-12-01"),
            ("everything by March 8, 2026", nil, "2026-03-09"),
            ("what did I say yesterday or earlier", nil, "2026-12-07"),
            ("everything before March 8, 2026", nil, "2026-03-08"), ("everything before yesterday", nil, "2026-12-06"),
            ("everything prior to last month", nil, "2026-11-01"),
            ("everything older than March 8, 2026", nil, "2026-03-08"),
            ("what did I say from Monday to Friday", "2026-11-30", "2026-12-05"),
            ("what did I say from Thursday to Tuesday", "2026-11-26", "2026-12-02"),
            ("what did I say between March 8, 2026 and March 12, 2026", "2026-03-08", "2026-03-13"),
            ("what did I say from March 8, 2026 to last month", "2026-03-08", "2026-12-01"),
            ("what did I say yesterday and today", "2026-12-06", "2026-12-08"),
            ("what did I say Monday to Wednesday", "2026-11-30", "2026-12-03"),
            ("what did I say Monday \u{2013} Wednesday", "2026-11-30", "2026-12-03"),
            ("what did I say from Wednesday to Wednesday", "2026-11-25", "2026-12-03"),
            ("what did I say on Friday and Thursday", "2026-12-03", "2026-12-05"),
            ("what did I say last week and on Monday", "2026-11-29", "2026-12-06"),
            ("what did I say after March 8, 2026 and before March 12, 2026", "2026-03-08", "2026-03-12"),
            ("what did I say since December 1", "2026-12-01", "2026-12-08"),
            ("what did I write since Monday", "2026-11-30", "2026-12-08"),
            ("what did I say since March", "2026-03-01", "2026-12-08"),
            ("what did I say since March 2025", "2025-03-01", "2026-12-08"),
            ("everything before 2026", nil, "2026-01-01"), ("what did I say in December", "2026-12-01", "2026-12-08"),
            ("what did I say on December 20", "2025-12-20", "2025-12-21"),
            ("what did I say from March 8 to March 12", "2026-03-08", "2026-03-13"),
            ("what did I say between March 8 and March 12", "2026-03-08", "2026-03-13"),
            ("what did I say from November 20 to January 5", "2025-11-20", "2026-01-06"),
            ("what did I say from March 8, 2026 all the way to March 12", "2026-03-08", "2026-03-13"),
            ("what did I say starting from March 8, 2026", "2026-03-08", "2026-12-08"),
            ("what did I say from March 8, 2026 going forward", "2026-03-08", "2026-12-08"),
            ("show my March 8, 2026 dictations", "2026-03-08", "2026-03-09"),
            ("what was I up to yesterday", "2026-12-06", "2026-12-07"),
            ("what did I say from yesterday to Wednesday", "2026-12-02", "2026-12-07"),
        ] as [(String, String?, String)])
    func anOpenTimeAloneIsReadWhole(question: String, afterDay: String?, beforeDay: String) {
        let query = parse(question)
        #expect(query.dateOnly)
        #expect(query.afterDay == afterDay)
        #expect(query.beforeDay == beforeDay)
        #expect(!query.searchesEveryDate)
    }

    /// A weekday span asked on its last day ends today.
    @Test func aWeekdaySpanMayEndToday() {
        let query = parse("what did I say from Monday to Friday", now: date(2026, 12, 18, 15))
        #expect(query.afterDay == "2026-12-14")
        #expect(query.beforeDay == "2026-12-19")
    }

    @Test func aTimeThatCannotBeReadSearchesEveryDate() {
        for question in ["what did I say except yesterday", "what did I say except Monday and Tuesday"] {
            let query = parse(question)
            #expect(query.dateOnly && query.searchesEveryDate)
            #expect(query.afterDay == nil && query.beforeDay == nil)
        }
        for question in [
            "cobalt since Monday", "cobalt from March 8, 2026 until now", "cobalt before March 8, 2026",
            "cobalt between March 8 and March 12", "cobalt since March",
        ] {
            let query = parse(question)
            #expect(query.range == nil && query.searchesEveryDate, "\(question)")
        }
        for question in ["cobalt", "cobalt on March 8, 2026", "cobalt on March 8", "the 2026-03-08 cobalt invoice"] {
            #expect(!parse(question).searchesEveryDate, "\(question)")
        }
    }

    @Test func aWordAfterAPlainDateDoesNotOpenIt() {
        #expect(parse("what did I say to him yesterday").afterDay == "2026-12-06")
        #expect(parse("what did I say yesterday to him").beforeDay == "2026-12-07")
        #expect(parse("show my dictations from yesterday").beforeDay == "2026-12-07")
        #expect(parse("show my dictations from March 8, 2026").beforeDay == "2026-03-09")
    }

    /// "To" or "up" that belongs to the verb does not make the day longer.
    @Test(arguments: [
        "who did I talk to about cobalt yesterday", "who did I talk to yesterday about cobalt",
        "what did I agree to yesterday on cobalt", "what came up yesterday on cobalt",
        "what did I say about cobalt yesterday to Jon", "cobalt yesterday after lunch",
    ])
    func aVerbsOwnWordDoesNotOpenTheDay(question: String) {
        #expect(parse(question).afterDay == "2026-12-06")
        #expect(parse(question).beforeDay == "2026-12-07")
    }

    @Test func aWeekdayBesideADateIsPartOfIt() {
        let query = parse("cobalt on Friday, March 6, 2026")
        #expect(query.afterDay == "2026-03-06")
        #expect(query.terms.map(\.text) == ["cobalt"])
        #expect(parse("cobalt on Friday, March 6").range == nil)
    }

    @Test(arguments: [
        ("cobalt on March 8, 2026", "2026-03-08"), ("cobalt from March 8, 2026", "2026-03-08"),
        ("cobalt yesterday", "2026-12-06"), ("cobalt from yesterday", "2026-12-06"), ("cobalt last week", "2026-11-29"),
        ("cobalt on Monday", "2026-11-30"), ("cobalt last month", "2026-11-01"),
    ])
    func aPlainDateNarrows(question: String, afterDay: String) {
        #expect(parse(question).afterDay == afterDay)
        #expect(parse(question).terms.map(\.text) == ["cobalt"])
    }

    @Test func lastWeekStartsWhereMidnightIsSkipped() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Sao_Paulo"))
        let now = try #require(ISO8601DateFormatter().date(from: "2018-11-07T15:00:00Z"))
        let range = try #require(AskQueryTerms.parse("last week", now: now, calendar: calendar).range)
        #expect(range.start == ISO8601DateFormatter().date(from: "2018-10-28T03:00:00Z"))
        #expect(range.end == ISO8601DateFormatter().date(from: "2018-11-04T03:00:00Z"))
    }

    @Test(arguments: ["cobalt in the last month", "cobalt over the last month", "cobalt during the last month"])
    func theLastMonthRunsUpToToday(question: String) {
        let query = parse(question)
        #expect(query.afterDay == "2026-11-07")
        #expect(query.beforeDay == "2026-12-08")
        #expect(query.terms.map(\.text) == ["cobalt"])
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
