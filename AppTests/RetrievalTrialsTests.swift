import Foundation
import Testing

@testable import Halo

/// Rules that change what a model answers from are off until they are scored (add-context-retrieval O5).
@Suite struct RetrievalTrialsTests {
    @Test func everyRuleIsOffUntilItsSwitchIsSet() throws {
        let suite = "RetrievalTrialsTests-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(RetrievalTrials(defaults: defaults) == RetrievalTrials())
        #expect(RetrievalTrials(names: []) == RetrievalTrials())
        let rules: [(String, KeyPath<RetrievalTrials, Bool>)] = [
            ("scopedStatistics", \.scopedStatistics), ("fullDates", \.fullDates),
            ("newestWhenUnmatched", \.newestWhenUnmatched),
        ]
        for (name, rule) in rules {
            #expect(!RetrievalTrials()[keyPath: rule])
            let named = try #require(RetrievalTrials(names: [name]))
            defaults.set(true, forKey: "retrieval.\(name)")
            #expect(RetrievalTrials(defaults: defaults) == named)
            defaults.removeObject(forKey: "retrieval.\(name)")
            #expect(rules.filter { named[keyPath: $0.1] }.map(\.0) == [name])
        }
    }

    @Test func aMistypedRuleIsNoMeasurement() throws {
        #expect(RetrievalTrials(names: ["fullDate"]) == nil && RetrievalTrials(names: [""]) == nil)
        let arms = try #require(AnswerArm.list("words,words+fullDates,hybrid+fullDates+newestWhenUnmatched"))
        #expect(arms.map(\.byMeaning) == [false, false, true])
        #expect(arms[0].trials == RetrievalTrials())
        #expect(arms[1].trials == RetrievalTrials(names: ["fullDates"]))
        #expect(arms[2].trials == RetrievalTrials(names: ["newestWhenUnmatched", "fullDates"]))
        for wrong in ["", "words,", "word", "words+fulldates", "words+", "words,words", "hybrid fullDates"] {
            #expect(AnswerArm.list(wrong) == nil, "\(wrong)")
        }
    }
}
