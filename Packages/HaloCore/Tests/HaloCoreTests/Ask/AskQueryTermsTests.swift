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
        "cobalt on 2026-02-30", "cobalt on September 3", "cobalt on 2027-03-08", "the 2026-03-08 cobalt invoice",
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

    /// A question about a longer time must not read one day or month and miss the rest. These name a time that Halo
    /// cannot place, so every date is searched.
    @Test(arguments: [
        "cobalt from 8 March 2026 to April", "cobalt from 2026-03-08 through the summer",
        "cobalt ticket on 2026-03-08-17",
        "the last month of the cobalt lease",
        "cobalt first and last month deposit", "every last month of cobalt", "our last month in the cobalt flat",
        "cobalt on March 8, 2026 and after", "cobalt on or after March 8, 2026",
        "cobalt this month and last month",
        "cobalt from March 8, 2026 and March 9", "cobalt from March 8, 2026 \u{2014} March 12",
        "cobalt from March 8, 2026 \u{2192} March 12", "anything about cobalt not on 2026-03-08",
        "cobalt le 8 mars 2026 au 12 mars",
        "cobalt except last month", "cobalt not last month",
        "cobalt on March 8, 2026 & March 11",
        "cobalt from March 8, 2026 all the way to March 12",
        "cobalt in the last week of November",
    ])
    func anOpenOrLongerTimeNamesNoSingleDayOrMonth(question: String) {
        let query = parse(question)
        #expect(query.range == nil)
        #expect(query.terms.contains { $0.text == "cobalt" })
    }

    /// Any time Halo reads must be a real one: it never ends before it starts, and its days agree with it.
    @Test func everyRangeItReadsIsWellFormed() {
        let leads = [
            "", "cobalt", "what did I say", "what did Jon say about the offer", "\"cobalt lease\"", "summarize",
        ]
        let times = [
            "since Monday", "from March 8 to March 12", "between March 8, 2026 and March 12, 2026",
            "until today", "before yesterday", "from Monday to Friday", "since last month", "up to last month",
            "from March 8, 2026 onwards", "since 2026-03-08", "since March", "since 2025", "after the call on Monday",
            "from December 28 to January 3", "from Friday to Monday", "since Sunday", "between November and January",
            "from 2026-03-08 to 2026-03-09", "since the beginning of last month", "prior to last month",
            "not on 2026-03-08", "except last month", "from 8 March 2026 to April", "on or after March 8, 2026",
            "this month and last month", "yesterday or later", "older than last month", "from Monday for three days",
        ]
        let nows = [monday, date(2026, 12, 18, 15), date(2027, 1, 2), date(2026, 3, 1), date(2026, 12, 31, 23)]
        for lead in leads {
            for time in times {
                for now in nows {
                    let query = parse("\(lead) \(time)".trimmingCharacters(in: .whitespaces), now: now)
                    guard let range = query.range else {
                        #expect(query.afterDay == nil && query.beforeDay == nil, "\(lead) \(time)")
                        continue
                    }
                    #expect(range.start < range.end, "\(lead) \(time) at \(now)")
                    #expect(range.end <= calendar.dateInterval(of: .day, for: now)?.end ?? now, "\(lead) \(time)")
                    #expect(query.beforeDay != nil, "\(lead) \(time) at \(now)")
                    if let after = query.afterDay, let before = query.beforeDay {
                        #expect(after < before, "\(lead) \(time) at \(now)")
                    }
                    // A question that searches every date reads the newest of all of them, from the beginning.
                    if query.searchesEveryDate { #expect(query.afterDay == nil, "\(lead) \(time) at \(now)") }
                }
            }
        }
    }

    /// A time with ends that Halo can read narrows the search, even beside words to search for (D12 follow-up).
    /// Now is Monday, December 7, 2026. A nil day is an open end.
    @Test(
        arguments: [
            ("cobalt since Monday", "2026-11-30", "2026-12-08"),
            ("cobalt since yesterday", "2026-12-06", "2026-12-08"),
            ("cobalt since last week", "2026-11-29", "2026-12-08"),
            ("cobalt since last month", "2026-11-01", "2026-12-08"),
            ("cobalt since the beginning of last month", "2026-11-01", "2026-12-08"),
            ("cobalt since March", "2026-03-01", "2026-12-08"),
            ("cobalt since 2026-03-08", "2026-03-08", "2026-12-08"),
            ("cobalt since we met on Monday", "2026-11-30", "2026-12-08"),
            ("how has cobalt moved since the meeting on March 8, 2026", "2026-03-08", "2026-12-08"),
            ("cobalt after the call on March 8, 2026", "2026-03-08", "2026-12-08"),
            ("cobalt from March 8, 2026 until now", "2026-03-08", "2026-12-08"),
            ("cobalt from March 8, 2026, until now", "2026-03-08", "2026-12-08"),
            ("cobalt from March 8, 2026 up to now", "2026-03-08", "2026-12-08"),
            ("cobalt from March 8, 2026 until today", "2026-03-08", "2026-12-08"),
            ("cobalt from March 8, 2026 onwards", "2026-03-08", "2026-12-08"),
            ("cobalt from March 8, 2026 going forward", "2026-03-08", "2026-12-08"),
            ("cobalt starting from March 8, 2026", "2026-03-08", "2026-12-08"),
            ("cobalt from 2026-03-08 on", "2026-03-08", "2026-12-08"),
            ("cobalt on March 8, 2026 or later", "2026-03-08", "2026-12-08"),
            ("cobalt, yesterday or later", "2026-12-06", "2026-12-08"),
            ("cobalt from last month until now", "2026-11-01", "2026-12-08"),
            ("cobalt from last month on", "2026-11-01", "2026-12-08"),
            ("cobalt between last month and now", "2026-11-01", "2026-12-08"),
            ("cobalt from Monday until yesterday", "2026-11-30", "2026-12-07"),
            ("cobalt from 2026-03-08 to 2026-03-09", "2026-03-08", "2026-03-10"),
            ("cobalt between November 8 and November 12", "2026-11-08", "2026-11-13"),
            ("cobalt between March 8, 2026 and March 12, 2026", "2026-03-08", "2026-03-13"),
            ("cobalt before March 8, 2026", nil, "2026-03-08"),
            ("cobalt before yesterday", nil, "2026-12-06"),
            ("cobalt before last month", nil, "2026-11-01"),
            ("cobalt until today", nil, "2026-12-08"),
            ("cobalt up to last month", nil, "2026-12-01"),
            ("cobalt by last month", nil, "2026-12-01"),
            ("cobalt through last month", nil, "2026-12-01"),
            ("cobalt older than last month", nil, "2026-11-01"),
            ("cobalt prior to last month", nil, "2026-11-01"),
            ("cobalt earlier than last month", nil, "2026-11-01"),
            ("cobalt on March 8, 2026 and later", "2026-03-08", "2026-12-08"),
        ] as [(String, String?, String)])
    func aRealRangeNarrowsASearch(question: String, afterDay: String?, beforeDay: String) {
        let query = parse(question)
        #expect(query.afterDay == afterDay, "\(question)")
        #expect(query.beforeDay == beforeDay, "\(question)")
        #expect(!query.searchesEveryDate, "\(question)")
        #expect(query.terms.contains { $0.text == "cobalt" }, "\(question)")
        // The words of the time, and the words that only say how far it reaches, are nothing to search for.
        let timeWords: Set<String> = [
            "march", "november", "monday", "yesterday", "today", "2026", "week", "month", "going", "forward",
            "starting", "prior", "older", "onwards",
        ]
        #expect(!query.terms.contains { timeWords.contains($0.text) }, "\(question)")
    }

    /// "Before" leaves its day out only when it stands right at the date. An event of that day, or a part of it, ends
    /// inside the day, so the day named is searched too. Now is Monday, December 7, 2026.
    @Test(
        arguments: [
            ("before lunch yesterday", "2026-12-07"), ("before the call yesterday", "2026-12-07"),
            ("before the standup today", "2026-12-08"), ("before we met yesterday", "2026-12-07"),
            ("before noon on December 3, 2026", "2026-12-04"), ("before the call on March 8, 2026", "2026-03-09"),
            ("until the call yesterday", "2026-12-07"),
            ("before yesterday's call", "2026-12-07"), ("before today's meetings", "2026-12-08"),
            ("before last week's standup", "2026-12-06"), ("before this week is over", "2026-12-08"),
            ("before the end of this week", "2026-12-08"), ("before the end of last month", "2026-12-01"),
            ("prior to the end of last month", "2026-12-01"),
            ("before yesterday's 2 pm call", "2026-12-07"), ("prior to today's QA", "2026-12-08"),
            ("before the start of yesterday's QA", "2026-12-07"),
            ("before yesterday at noon", "2026-12-07"), ("before March 8, 2026 at 5 pm", "2026-03-09"),
            // Right at the date, the day itself is out.
            ("before yesterday", "2026-12-06"), ("before the beginning of last month", "2026-11-01"),
            ("before the start of last week", "2026-11-29"), ("right before yesterday", "2026-12-06"),
            ("before yesterday and why", "2026-12-06"), ("before yesterday, who heard it", "2026-12-06"),
            ("before yesterday, where was it", "2026-12-06"), ("before yesterday, how was it", "2026-12-06"),
            ("before yesterday, which one was it", "2026-12-06"),
            // "Late" ends inside the day or the week, and "when" may name an event of it.
            ("before late yesterday", "2026-12-07"), ("before early last week", "2026-12-06"),
            ("prior to late last month", "2026-12-01"), ("before yesterday when we met", "2026-12-07"),
        ] as [(String, String)])
    func anEventBesideTheDayKeepsTheDay(time: String, beforeDay: String) {
        let query = parse("what did Jon say about the gutter \(time)")
        #expect(query.afterDay == nil && query.beforeDay == beforeDay, "\(time)")
        #expect(!query.searchesEveryDate, "\(time)")
        #expect(query.terms.contains { $0.text == "gutter" }, "\(time)")
    }

    /// "Due by Friday" names the Friday to come, and Halo reads a bare weekday or a date without its year as the latest
    /// one. A time that ends there would hide everything since, so every date is searched. So does a date without its
    /// year when the next one is nearer.
    @Test(arguments: [
        "what gutter work is due by Friday", "what did Jon promise about the gutter before Friday",
        "what did Jon say about fixing the gutter by Friday", "is the gutter done until Friday",
        "what gutter work runs through Friday", "the gutter work up to Friday", "the gutter work prior to Friday",
        "what did Jon say about the gutter before the meeting on Monday", "the gutter work until the call on Monday",
        "what gutter work is due by December 20", "what did Jon say about the gutter before March 8",
        "the gutter work until March", "the gutter work from last month until Friday",
        "the gutter work from yesterday to Friday", "the gutter work between last month and Friday",
        "what gutter work is due from Monday to Friday", "what gutter work is planned between Monday and Friday",
        "what did Jon say about the gutter trip from December 10 to December 20",
        "what did Jon say about the gutter from Thursday to Tuesday",
        "what did Jon say about the gutter Monday to Friday",
        "what did Jon say about the gutter trip from January 3 to January 10", "the gutter from March 8 to March 12",
        // What is still ahead, also without an end.
        "what gutter work is due on Monday", "what gutter work is due Friday",
        "what is the plan for the gutter on Friday",
        "what gutter work is planned after Friday", "what gutter work is due from today to tomorrow",
        "what will Jon do about the gutter on Friday", "what gutter work is left to do on Monday",
        "what did Jon promise about the gutter for Friday", "what did Jon say about the gutter work due on Friday",
        "was the gutter work due Friday finished",
        // Two days joined to one time, whichever of them may be ahead.
        "did we say Thursday or Friday for the gutter", "is Jon free for the gutter Thursday or Friday",
        "can Jon fix the gutter on Thursday or Friday", "is Jon free for the gutter Friday or today",
        "is the gutter appointment on December 9 or December 10",
        "is Jon free for the gutter on December 9 and December 10",
        "is the gutter appointment on December 10 or December 5",
        "is the gutter appointment on December 5, 2026 or December 10, 2026",
        "is the gutter appointment on December 10, 2026 or December 5, 2026",
        // A time that starts at the day.
        "who does the gutter from Friday on", "who does the gutter starting Friday", "who does the gutter after Friday",
        "is the gutter shop closed from Friday onwards", "is the gutter shop closed Friday or later",
        "is the gutter shop closed after the holiday on Friday", "who does the gutter after December 10",
        "what did Jon say about the gutter after Friday",
        // A time after a day, a week or a month that is not over.
        "what is left to do on the gutter after this week", "what gutter work is planned after today",
        "who does the gutter after today", "who does the gutter from today on",
        "who does the gutter starting this week",
        "is Jon back for the gutter after this month", "what gutter work is there after today's call",
        "what did Jon promise about the gutter after today", "what did Jon say about the gutter after this week",
        // What is to come after a day that is over, or between two of them.
        "what gutter work is planned after December 1, 2026", "which gutter invoices are due after December 1, 2026",
        "who will do the gutter after December 1, 2026", "what should Jon do about the gutter after last week",
        "what is left to do on the gutter after yesterday",
        "what gutter work is due between December 1, 2026 and December 5, 2026",
        // A span whose end is not over.
        "who does the gutter from Friday until the end of this week",
        "what did Jon say about the gutter from Friday to the end of this week",
        "what did Jon say about the gutter between Friday and the end of this week",
        "what gutter work is there from yesterday until the end of this week",
        "is Jon free for the gutter today or this week",
        "who does the gutter from December 1, 2026 to December 20, 2026",
        "who does the gutter after December 1, 2026 and before December 20, 2026",
        // It runs on to now without saying from when, and "since" can also give a reason.
        "has the gutter leaked since before last week", "has the gutter leaked since before lunch yesterday",
        "since Jon is away Friday who does the gutter", "since Jon is away after Friday who does the gutter",
        // One day, in a question about what is ahead.
        "does Jon come for the gutter on Friday", "when does Jon come for the gutter on Friday",
        "is the gutter done by the meeting on Friday", "what gutter work is needed by the meeting on Friday",
        "what gutter work is due this week", "what should Jon do about the gutter this month",
        "who does the gutter on Friday", "what time does Jon come for the gutter on Friday",
        "where is the gutter meeting on Friday", "when's the gutter appointment on Friday",
        "who\u{2019}s fixing the gutter on Friday", "who does the gutter this week", "is the gutter dry this week",
        // "1:1" looks like more of the date, as in "Monday 12/7".
        "what did Jon say about the gutter before yesterday's 1:1 with Cameron",
    ])
    func aTimeThatMayEndAheadSearchesEveryDate(question: String) {
        let query = parse(question)
        #expect(query.range == nil && query.searchesEveryDate, "\(question)")
        #expect(query.terms.contains { $0.text == "gutter" }, "\(question)")
    }

    /// The words that say the day is over keep the range, and so does a date with its year.
    @Test(
        arguments: [
            ("gutter before last Friday", nil, "2026-12-04"), ("gutter by last Friday", nil, "2026-12-05"),
            ("gutter older than Friday", nil, "2026-12-04"), ("gutter until March 2026", nil, "2026-04-01"),
            ("gutter by yesterday", nil, "2026-12-07"), ("gutter before December 1", nil, "2026-12-01"),
            ("gutter since Monday and before yesterday's call", "2026-11-30", "2026-12-07"),
            ("gutter from November 8 until December 1", "2026-11-08", "2026-12-02"),
            ("gutter plans since Monday", "2026-11-30", "2026-12-08"),
        ] as [(String, String?, String)])
    func aTimeThatIsOverStaysARange(question: String, afterDay: String?, beforeDay: String) {
        let query = parse(question)
        #expect(query.afterDay == afterDay && query.beforeDay == beforeDay, "\(question)")
        let topic = ["gutter"] + ["call", "plans"].filter { question.contains($0) }
        #expect(query.terms.map(\.text) == topic, "\(question)")
    }

    /// What is certainly past stays a range beside the shapes above: "since" and "newer than", an end today, and what
    /// was said after an event of today. A lone day is read as it stands.
    @Test(
        arguments: [
            ("the gutter since today", "2026-12-07", "2026-12-08"),
            ("the gutter since this week", "2026-12-06", "2026-12-08"),
            ("is the gutter dry since Friday", "2026-12-04", "2026-12-08"),
            ("is the gutter dry since we met on Friday", "2026-12-04", "2026-12-08"),
            ("dictations about the gutter newer than Friday", "2026-12-04", "2026-12-08"),
            ("dictations about the gutter more recent than Friday", "2026-12-04", "2026-12-08"),
            ("what did Jon say about the gutter after today's call", "2026-12-07", "2026-12-08"),
            ("what did Jon say about the gutter after lunch today", "2026-12-07", "2026-12-08"),
            ("the gutter from Friday until today", "2026-12-04", "2026-12-08"),
            ("the gutter between Friday and now", "2026-12-04", "2026-12-08"),
            ("the gutter yesterday or today", "2026-12-06", "2026-12-08"),
            ("what did Jon say about the gutter last week and this week", "2026-11-29", "2026-12-08"),
            ("what did Jon say about the gutter from last week until this week", "2026-11-29", "2026-12-08"),
            ("the gutter after December 1, 2026", "2026-12-01", "2026-12-08"),
            ("the gutter after yesterday", "2026-12-06", "2026-12-08"),
            ("is there a note about the gutter from Friday", "2026-12-04", "2026-12-05"),
            ("can you show what was written about the gutter on Friday", "2026-12-04", "2026-12-05"),
            ("what did Jon say about the gutter by the door on Friday", "2026-12-04", "2026-12-05"),
            ("what did Jon say we should do about the gutter this week", "2026-12-06", "2026-12-08"),
            ("who fixed the gutter on Friday", "2026-12-04", "2026-12-05"),
            ("what does the note say about the gutter on Friday", "2026-12-04", "2026-12-05"),
            ("what gutter work is due today", "2026-12-07", "2026-12-08"),
        ] as [(String, String, String)])
    func aTimeBesideWhatIsAheadKeepsItsDays(question: String, afterDay: String, beforeDay: String) {
        let query = parse(question)
        #expect(query.afterDay == afterDay && query.beforeDay == beforeDay, "\(question)")
        #expect(!query.searchesEveryDate && query.terms.contains { $0.text == "gutter" }, "\(question)")
    }

    /// Where one day, week or month may be the next one, the query keeps the one that the question names, so that its
    /// evidence has places among that of every date. A range or a pair names no single day.
    @Test(
        arguments: [
            ("summarize the gutter plan this week", "2026-12-06", "2026-12-08"),
            ("what is due for the gutter this month", "2026-12-01", "2026-12-08"),
            ("is there anything about the gutter on Friday", "2026-12-04", "2026-12-05"),
            ("do my Friday notes mention the gutter", "2026-12-04", "2026-12-05"),
            ("who wrote the gutter plan on Friday", "2026-12-04", "2026-12-05"),
            ("what did Jon promise about the gutter for Friday", "2026-12-04", "2026-12-05"),
            ("is the gutter done by the meeting on Friday", "2026-12-04", "2026-12-05"),
            ("what gutter work is due by Friday", nil, nil),
            ("is Jon free for the gutter Thursday or Friday", nil, nil),
            ("who does the gutter after this week", nil, nil), ("what about the gutter on Friday", nil, nil),
            ("the gutter except this week", nil, nil), ("the gutter", nil, nil),
        ] as [(String, String?, String?)])
    func aDayThatMayBeTheNextOneIsKept(question: String, start: String?, end: String?) throws {
        let query = parse(question)
        guard let start, let end else {
            #expect(query.namedRange == nil && query.inNamedRange == nil, "\(question)")
            return
        }
        #expect(query.range == nil && query.searchesEveryDate, "\(question)")
        let named = try #require(query.inNamedRange, "\(question)")
        #expect(named.range == query.namedRange && named.terms == query.terms, "\(question)")
        #expect(named.range?.start == calendar.startOfDay(for: day(start)), "\(question)")
        #expect(named.range?.end == calendar.startOfDay(for: day(end)), "\(question)")
    }

    private func day(_ name: String) -> Date {
        let parts = name.split(separator: "-").compactMap { Int($0) }
        return date(parts[0], parts[1], parts[2])
    }

    /// The same end in a question with nothing else to search for: what is still to do is not in the weeks before.
    @Test func whatIsLeftToDoByAWeekdayIsNotReadBeforeIt() {
        for question in [
            "what do I have to finish by Friday", "what should I finish by Friday", "what's left to finish by Friday",
        ] {
            let query = parse(question)
            #expect(query.range == nil && query.searchesEveryDate, "\(question)")
            #expect(query.terms.contains { $0.text == "finish" }, "\(question)")
        }
        // With no word at all to search for, the newest of every date are read.
        for question in [
            "what should I do by Friday", "what do I need to do by Friday", "what do I need to do on Friday",
            "what will we do from Monday to Friday",
        ] {
            let query = parse(question)
            #expect(query.dateOnly && query.searchesEveryDate && query.beforeDay == "2026-12-08", "\(question)")
        }
        // The same after a day or a week that is not over. What was done after an event of today is there already.
        for question in [
            "what should I do after today", "what do we do after this week", "what is left after today",
            "what is left to do after this week", "what happened after today",
        ] {
            let query = parse(question)
            #expect(query.dateOnly && query.searchesEveryDate && query.beforeDay == "2026-12-08", "\(question)")
        }
        #expect(parse("what did I do after work today").afterDay == "2026-12-07")
        #expect(parse("what is the plan for Friday").searchesEveryDate)
        #expect(parse("what did Jon say about the plan on Friday").afterDay == "2026-12-04")
        #expect(parse("who left the gutter open on Friday").afterDay == "2026-12-04")
        // What was said or written is what is there already.
        for question in ["what did I finish by Friday", "summarize everything by Friday", "what happened by Friday"] {
            #expect(parse(question).dateOnly && parse(question).beforeDay == "2026-12-05", "\(question)")
        }
        #expect(parse("recap for Friday").afterDay == "2026-12-04")
        #expect(parse("summarize Monday to Friday").afterDay == "2026-11-30")
        #expect(parse("what did I do before work yesterday").beforeDay == "2026-12-07")
    }

    /// Whatever stands around it, a day that the question names is searched, unless a range word right at it leaves it
    /// out.
    @Test func aNamedDayIsInsideTheTime() throws {
        let days = [
            ("yesterday", "2026-12-06"), ("today", "2026-12-07"), ("on December 3, 2026", "2026-12-03"),
            ("on 2026-03-08", "2026-03-08"), ("last Friday", "2026-12-04"),
        ]
        let words = [
            "before", "after", "since", "until", "till", "by", "through", "up to", "prior to", "from", "at", "",
        ]
        for (day, name) in days {
            for word in words {
                for event in ["lunch", "the call", "noon", "we met", "the end of the call", "his visit", "5 pm"] {
                    for tail in ["", " about the invoice"] {
                        let question = "what did Jon say about the gutter \(word) \(event) \(day)\(tail)"
                        let query = parse(question)
                        #expect(query.afterDay ?? "" <= name, "\(question)")
                        #expect(query.beforeDay ?? "9999" > name, "\(question)")
                        #expect(query.range != nil || query.searchesEveryDate, "\(question)")
                    }
                }
            }
        }
    }

    /// Words such as "late" and "date" say how far a time reaches only right beside its date. Elsewhere they are the
    /// topic, as they are beside a single day.
    @Test(
        arguments: [
            ("what did I say about being late since last week", ["late"]),
            ("what did we decide about the record since Monday", ["decide", "record"]),
            ("did we set a date since Monday", ["set", "date"]), ("did we set a date on Monday", ["set", "date"]),
            ("what is the best way since last month", ["best", "way"]),
            ("what did Jon say about the past since Monday", ["jon", "past"]),
            ("the whole roof since Monday", ["whole", "roof"]), ("the recent quote since Monday", ["recent", "quote"]),
            ("the prior quote since Monday", ["prior", "quote"]),
            ("the end of the lease since Monday", ["end", "lease"]),
            ("the older roof from March 8, 2026 going forward", ["older", "roof"]),
            // Right beside the date they belong to the time.
            ("roof older than last month", ["roof"]), ("roof newer than last month", ["roof"]),
            ("roof more recent than last month", ["roof"]), ("roof prior to last month", ["roof"]),
            ("roof starting from March 8, 2026", ["roof"]), ("roof starting last month", ["roof"]),
            ("roof from March 8, 2026 going forward", ["roof"]), ("roof from March 8, 2026 forward", ["roof"]),
            ("roof since Monday so far", ["roof"]),
            ("roof since late last month", ["roof"]), ("roof since the end of last month", ["roof"]),
            ("roof since the past Monday", ["roof"]), ("roof thru yesterday", ["roof"]),
            ("roof from March 8, 2026 all the way to March 12, 2026", ["roof"]),
        ] as [(String, [String])])
    func onlyTheWordsBesideTheDateAreNotSearched(question: String, terms: [String]) {
        let query = parse(question)
        #expect(query.range != nil, "\(question)")
        #expect(query.terms.map(\.text) == terms, "\(question)")
    }

    /// A date in the topic is not the time. It stays a word to search for, and then no range is read, because that range
    /// would drop the word.
    @Test(arguments: [
        "what did Jon say since Monday about the March 8 invoice", "cobalt since Monday about the March 8 invoice",
        "what did Jon say about the March 8 invoice since Monday", "the March 8 cobalt invoice since last month",
    ])
    func aDateInTheTopicStaysASearchWord(question: String) {
        let query = parse(question)
        #expect(query.range == nil && query.searchesEveryDate, "\(question)")
        #expect(Set(query.terms.map(\.text)).isSuperset(of: ["march", "invoice"]), "\(question)")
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
            ("what did I say starting from March 8, 2026", "2026-03-08", "2026-12-08"),
            ("what did I say from March 8, 2026 going forward", "2026-03-08", "2026-12-08"),
            ("show my March 8, 2026 dictations", "2026-03-08", "2026-03-09"),
            ("what was I up to yesterday", "2026-12-06", "2026-12-07"),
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
            #expect(query.afterDay == nil && query.beforeDay == "2026-12-08")
        }
        // Halo does not narrow to these dates, so it says that it looked at every date.
        for question in ["cobalt on March 8", "cobalt in March", "the 2026-03-08 cobalt invoice", "cobalt last night"] {
            let query = parse(question)
            #expect(query.range == nil && query.searchesEveryDate, "\(question)")
        }
        for question in ["cobalt", "cobalt on March 8, 2026", "what did May say about cobalt"] {
            #expect(!parse(question).searchesEveryDate, "\(question)")
        }
    }

    /// Words beside a date change the time in more ways than Halo can list. It then looks at every date and says so,
    /// instead of reading only the part it knows. Now is Friday, December 18.
    @Test(arguments: [
        // a neighbour without its own date
        "yesterday and the day before", "last week and the week before", "this and last week", "last and this week",
        "yesterday and two days ago", "last Monday and the Monday before",
        // the last week, not the calendar week before this one
        "in the last week", "over the last week", "in the last week or two", "in the last week or so",
        "in the last week and a half", "in the last month or two", "in the last week of November",
        // excluding, and turned round
        "apart from yesterday", "aside from yesterday", "excluding yesterday", "without yesterday", "besides yesterday",
        "everything but yesterday", "except for yesterday", "ignoring yesterday",
        "no later than Monday", "not after Monday", "no earlier than Monday", "not before Monday",
        "on or before Monday", "before or on Monday", "before and after Monday", "up to but not including Monday",
        // a shared month, a number and a shared year
        "on March 8 and 9", "on March 8-10", "between 8 and 12 March 2026", "between the 10th and yesterday",
        "between 12/1 and yesterday", "in the last 7 days", "since 12/1",
        "from March 8 to March 12, 2024", "in March and May 2025", "from December 10 to December 20",
        "between November and January", "from yesterday to Monday",
        // more said about a weekday
        "on Monday the 7th", "on Monday two weeks ago", "a week ago yesterday", "the Monday before last",
        "every Monday", "on the first Monday in December", "on Monday last week",
        "the Friday before March 8, 2026", "the Monday before yesterday",
        "from last Monday to last Friday", "this Friday", "on Monday (December 7)",
        // an open time in other words
        "from Monday to date", "from Monday to the present", "from Monday up to the present",
        "yesterday and then on Friday",
        "on March 8, 2026 and then yesterday", "back to Monday", "as far back as Monday",
        "beginning Monday", "beginning on Monday", "Monday and beyond", "the week of March 8, 2026",
        "the week ending Friday", "for the week from March 8, 2026",
        "since the day before March 8", "everything to yesterday", "to May",  // a part that Halo has no date for
        "last night and this morning", "over the weekend and yesterday", "Mon to Wednesday", "on Tues and Wednesday",
        "this week last year", "a year ago today", "a month ago today", "last night", "over the weekend",
        "two days ago", "before Monday evening",  // limits that do not meet, and three dates
        "since Wednesday or before Monday", "since Monday or before December 1", "on Wednesday and by Monday",
    ])
    func wordsThatChangeTheTimeSearchEveryDate(time: String) {
        for question in ["what did I say \(time)", "what did Ana say about the offer \(time)"] {
            let query = parse(question, now: date(2026, 12, 18, 15))
            #expect(query.searchesEveryDate, "\(question)")
            #expect(query.afterDay == nil, "\(question)")
            #expect(query.beforeDay == (query.range == nil ? nil : "2026-12-19"), "\(question)")
        }
    }

    /// "This Monday" is past on a Friday. "This Friday" is today, and not the Friday a week ago.
    @Test func thisWeekdayIsReadOnceItIsOver() {
        let friday = date(2026, 12, 18, 15)
        for question in ["what did I say this Monday", "what did I work on this Monday"] {
            let query = parse(question, now: friday)
            #expect(query.afterDay == "2026-12-14" && query.beforeDay == "2026-12-15", "\(question)")
        }
        for question in ["what did I say this Friday", "what did I work on this Saturday"] {
            #expect(parse(question, now: friday).searchesEveryDate, "\(question)")
        }
    }

    @Test func aYearlessSpanAcrossTheNewYear() {
        #expect(parse("what did I say from December 28 to January 3", now: date(2027, 1, 2)).searchesEveryDate)
        let query = parse("what did I say from December 20 to January 5", now: date(2027, 1, 10))
        #expect(query.afterDay == "2026-12-20" && query.beforeDay == "2027-01-06")
    }

    @Test(
        arguments: [
            "depuis le", "avant le", "apr\u{E8}s le", "d\u{E8}s le", "sauf le", "entre le 5 et le",
        ])
    func frenchWordsThatChangeTheTime(lead: String) {
        var french = calendar
        french.locale = Locale(identifier: "fr_FR")
        let query = AskQueryTerms.parse("cobalt \(lead) 8 mars 2026", now: monday, calendar: french)
        #expect(query.range == nil && query.searchesEveryDate)
    }

    /// Halo reads the whole day and does not search for the word.
    @Test(
        arguments: [
            ("yesterday evening", "2026-12-06", "2026-12-07"), ("early yesterday", "2026-12-06", "2026-12-07"),
            ("yesterday at noon", "2026-12-06", "2026-12-07"), ("at noon yesterday", "2026-12-06", "2026-12-07"),
            ("yesterday at 3 pm", "2026-12-06", "2026-12-07"),
            ("on Friday morning", "2026-12-04", "2026-12-05"), ("late on Friday night", "2026-12-04", "2026-12-05"),
            ("on the evening of March 8, 2026", "2026-03-08", "2026-03-09"),
            ("on March 8, 2026 in the afternoon", "2026-03-08", "2026-03-09"),
            ("late last week", "2026-11-29", "2026-12-06"),
            ("yesterday afternoon and this morning", "2026-12-06", "2026-12-08"),
        ])
    func aTimeOfDayReadsTheWholeDay(time: String, afterDay: String, beforeDay: String) {
        let query = parse("what did I say \(time)")
        #expect(query.dateOnly)
        #expect(query.afterDay == afterDay && query.beforeDay == beforeDay)
        if !time.contains("this") {
            let offer = parse("what did Ana say \(time) about the offer")
            #expect(offer.terms.map(\.text) == ["ana", "offer"])
            #expect(offer.afterDay == afterDay && offer.beforeDay == beforeDay)
        }
    }

    /// Words of the topic, also ones that can name a time, do not touch the date.
    @Test(arguments: [
        "what did I say about the launch date yesterday",
        "what did Ana say yesterday about next week",
        "what did Ana say yesterday about the weekend",
        "what did we say about the 2 offers yesterday",
        "what was the last thing I said yesterday",
        "what did I not finish yesterday",
        "the next steps from yesterday",
        "my notes and dictations from yesterday",
        "what did I say and do yesterday",
        "and yesterday?",
        "summarize yesterday and list the action items",
        "who did I talk to yesterday",
        "who did I get back to yesterday",
        "who did I send it to yesterday",
        "what was I up to yesterday",
        "what did I say about this yesterday",
        "what came up in yesterday's call",
        "what did May say yesterday",
        "what did Ana say about leaving the flat yesterday",
        "how was my day yesterday", "what did I plan yesterday for the weekend",
        "what did Jon promise yesterday for the next two weeks",
        "what did I do all day yesterday",
        "what did I do first yesterday",
        "why did Jon say no yesterday",
        "did I book the two day trip yesterday",
        "what did Ana say yesterday about the March 8 invoice",
        "what did Ana say about the March 8 invoice yesterday",
        "what did Jon say about the Christmas party yesterday",
        "what did we pay for the 3 tickets yesterday",
        "did I skip lunch yesterday",
        "which night shift did Jon take yesterday",
        "what happened yesterday after the call",
        "what did Ana ask for yesterday before lunch",
        "what is the date of the launch Ana named yesterday",
        "what did I say about the month end report yesterday",
        "what did we discuss yesterday for two hours",
        "did Ana mention the year end bonus yesterday",
        "what else did I say besides the offer yesterday",
        "what did I order without a receipt yesterday",
        "what did I note down around noon yesterday",
        "how many days off did I ask for yesterday",
    ])
    func everydayQuestionsKeepTheirDay(question: String) {
        let query = parse(question)
        #expect(query.afterDay == "2026-12-06" && query.beforeDay == "2026-12-07")
        #expect(!query.searchesEveryDate)
    }

    @Test(arguments: [
        ("what did Ana say at lunch on Friday", "2026-12-04", "2026-12-05"),
        ("what are the open points from Friday's meeting", "2026-12-04", "2026-12-05"),
        ("what did I say about my day on Friday", "2026-12-04", "2026-12-05"),
        ("what did I not say on Friday", "2026-12-04", "2026-12-05"),
        ("what did we say about Easter last week", "2026-11-29", "2026-12-06"),
        ("how was my week last week", "2026-11-29", "2026-12-06"),
        ("did I mention the dentist last week", "2026-11-29", "2026-12-06"),
        ("which two books did Jon recommend last month", "2026-11-01", "2026-12-01"),
        ("what did I promise Jon last month", "2026-11-01", "2026-12-01"),
        ("what have I said so far this week", "2026-12-06", "2026-12-08"),
        ("what is left to do from today", "2026-12-07", "2026-12-08"),
        ("what did Ana say on March 8, 2026 about the next two weeks", "2026-03-08", "2026-03-09"),
    ])
    func everydayQuestionsKeepTheirTime(question: String, afterDay: String, beforeDay: String) {
        let query = parse(question)
        #expect(query.afterDay == afterDay && query.beforeDay == beforeDay)
        #expect(!query.searchesEveryDate)
    }

    /// Their ordinary words are nothing to search for, so without the search model the day is still read.
    @Test(arguments: [
        "what was I working on yesterday", "what did I work on yesterday?", "what's new since yesterday",
        "what did I think about yesterday", "what did I get done yesterday", "what happened yesterday",
        "what did we talk about yesterday", "what did I plan yesterday", "what did I finish yesterday",
        "anything new from yesterday", "yesterday, what was I thinking about?", "what did I spend my time on yesterday",
        "where did I leave off yesterday", "what have I started since yesterday", "what kept me busy yesterday",
        "did I make any progress yesterday", "give me the highlights of yesterday", "what was on my mind yesterday",
        "bring me up to speed on yesterday", "Catch me up on yesterday", "fill me in on yesterday",
        "run me through yesterday", "what did I have to finish yesterday",
    ])
    func anOpenQuestionReadsItsDay(question: String) {
        let query = parse(question)
        #expect(query.dateOnly && query.afterDay == "2026-12-06" && !query.searchesEveryDate)
    }

    @Test func runningThroughADayEndsThere() {
        let query = parse("run me through Friday")
        #expect(query.dateOnly && query.afterDay == "2026-12-04" && query.beforeDay == "2026-12-05")
        #expect(parse("what did I finish today").dateOnly && parse("what did I plan on Friday").dateOnly)
    }

    /// Without a time, or with one that only means "of late", the newest of everything is read.
    @Test(arguments: [
        "what have I been working on lately", "what did I talk about recently", "what's new", "What's new?",
        "what have I been thinking about these days", "what have I been planning lately", "anything new",
        "any updates", "what happened", "what am I working on", "what did we talk about", "where did I leave off",
        "what's new lately",
    ])
    func anOpenQuestionWithoutADateReadsTheNewest(question: String) {
        let query = parse(question)
        #expect(query.dateOnly && query.searchesEveryDate)
    }

    @Test(arguments: [
        "help", "hi", "Morning!", "good evening", "hello there", "thanks", "I think so", "try again", "work",
        "what can I ask", "what do you think", "what time is it", "how do I make a note", "what should I work on",
        "what are my plans",
        "what do I have to finish", "what was I working on two weeks ago",
    ])
    func otherMessagesDoNotReadTheNewest(question: String) {
        #expect(parse(question).range == nil)
    }

    @Test(arguments: [
        ("what's the plan for today", ["plan"]), ("what are my plans for today", ["plans"]),
        ("what is my plan today", ["plan"]), ("what did I plan for today", ["plan"]),
        ("what do I have to finish today", ["finish"]), ("what do I need to finish this week", ["finish"]),
        ("what did I say about the budget lately", ["budget"]), ("what's new with cobalt", ["new", "cobalt"]),
        ("any updates on work", ["updates", "work"]), ("bring me up to speed on the budget", ["budget"]),
        ("catch me up on work last week", ["work"]), ("what did I say about work recently", ["work"]),
        ("what did I say about work last week", ["work"]), ("my notes on work from last week", ["work"]),
        ("anything from work yesterday", ["work"]), ("what did I say about the plan yesterday", ["plan"]),
        ("what did I think about the cobalt plan yesterday", ["think", "cobalt", "plan"]),
        ("what was I working on with Ana yesterday", ["working", "ana"]),
        ("did I finish the report yesterday", ["finish", "report"]),
        ("what's new with cobalt today", ["new", "cobalt"]),
        ("what is the plan for Friday", ["plan"]), ("what did we decide yesterday", ["decide"]),
        ("when is the meeting on Monday", ["meeting"]), ("the new york trip last week", ["new", "york", "trip"]),
        ("\"time\" yesterday", ["time"]),
    ])
    func aTopicBesideOrdinaryWordsIsStillSearched(question: String, terms: [String]) {
        #expect(parse(question).terms.map(\.text) == terms)
    }

    @Test func aTopicThatNamesATimeIsStillSearched() {
        #expect(parse("what should I not do?").isEmpty)
        #expect(parse("what have I said so far this week").dateOnly)
        #expect(parse("what did I say about the weekend").terms.map(\.text) == ["weekend"])
        #expect(parse("what did I say yesterday about the weekend").terms.map(\.text) == ["weekend"])
    }

    /// A week before a midnight that the clocks skip is a midnight that they do not.
    @Test func aWeekdaySpanStartsAtMidnight() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Sao_Paulo"))
        let now = try #require(ISO8601DateFormatter().date(from: "2018-11-07T15:00:00Z"))
        let range = AskQueryTerms.parse("what did I say from Sunday to Saturday", now: now, calendar: calendar).range
        #expect(range?.start == ISO8601DateFormatter().date(from: "2018-10-28T03:00:00Z"))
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
