import Foundation
import HaloCore
import Testing

@Suite struct AskStartersTests {
    static let apps = ["Slack", "Safari", "Mail", "Xcode", "Notes", "Messages", "Chrome", "Terminal"]

    @Test func noStarterWithoutItsFact() {
        #expect(AskStarters.starters(AskStarters.Facts()).isEmpty)
        #expect(AskStarters.starters(AskStarters.Facts(yesterdayDictations: 3)) == ["Summarize yesterday's dictations"])
        #expect(
            AskStarters.starters(AskStarters.Facts(thisMorningDictations: 1)) == ["What did I dictate this morning?"])
        #expect(AskStarters.starters(AskStarters.Facts(recentTerm: "pricing")) == ["What did I say about pricing?"])
        #expect(AskStarters.starters(AskStarters.Facts(recentTerm: "")).isEmpty)
    }

    @Test func atMostThree() {
        let all = AskStarters.starters(
            AskStarters.Facts(yesterdayDictations: 2, thisMorningDictations: 1, recentTerm: "roadmap"))
        #expect(all.count == 3)
    }

    @Test func noStarterNamesAnApp() {
        let all = AskStarters.starters(
            AskStarters.Facts(yesterdayDictations: 2, thisMorningDictations: 1, recentTerm: "roadmap"))
        for starter in all {
            for app in Self.apps { #expect(!starter.contains(app), "\(starter)") }
        }
    }

    @Test func everyStarterIsSearchable() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = Date(timeIntervalSince1970: 1_812_420_000)
        let starters = AskStarters.starters(
            AskStarters.Facts(yesterdayDictations: 2, thisMorningDictations: 1, recentTerm: "roadmap"))
        for starter in starters {
            let query = AskQueryTerms.parse(starter, now: now, calendar: calendar)
            #expect(!query.isEmpty, "\(starter)")
        }
        #expect(AskQueryTerms.parse(starters[0], now: now, calendar: calendar).dateOnly)
        #expect(AskQueryTerms.parse(starters[1], now: now, calendar: calendar).dateOnly)
        #expect(AskQueryTerms.parse(starters[2], now: now, calendar: calendar).terms.map(\.text) == ["roadmap"])
    }

    @Test func distinctiveTerm() {
        let recent = "The pricing review moved. Pricing tiers need a decision before the launch."
        let background = ["The launch is close.", "We need a decision on the launch date.", "Lunch with Sam."]
        #expect(AskStarters.distinctiveTerm(in: recent, background: background) == "pricing")
        #expect(AskStarters.distinctiveTerm(in: "Call me yesterday about it", background: []) == nil)
        #expect(AskStarters.distinctiveTerm(in: "", background: background) == nil)
    }
}
