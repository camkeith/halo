import Foundation
import HaloCore
import Testing

@Suite struct WritingStyleTests {
    @Test func eachKindHasItsShippedStyle() {
        #expect(
            WritingStyle.defaults(for: .email) == WritingStyle(preset: .standard, finalPeriod: .keep, lowercase: false))
        #expect(WritingStyle.defaults(for: .workChat).finalPeriod == .longer)
        #expect(
            WritingStyle.defaults(for: .personal)
                == WritingStyle(preset: .casual, finalPeriod: .never, lowercase: false))
        #expect(WritingStyle.defaults(for: .other).finalPeriod == .keep)
        #expect(WritingKind.allCases.allSatisfy { !WritingStyle.defaults(for: $0).lowercase })
    }

    @Test func eachFieldFallsBackOnItsOwn() {
        let choice = StyleChoice(finalPeriod: .never)
        let style = WritingStyle.resolve(kind: .email, choice: choice)
        #expect(style.preset == .standard)
        #expect(style.finalPeriod == .never)
        #expect(style.lowercase == false)
        let lowercased = WritingStyle.resolve(kind: .workChat, choice: StyleChoice(lowercase: true))
        #expect(lowercased.finalPeriod == .longer)
        #expect(lowercased.lowercase)
        #expect(WritingStyle.resolve(kind: .personal, choice: nil) == WritingStyle.defaults(for: .personal))
        #expect(WritingStyle.resolve(kind: .personal, choice: StyleChoice()) == WritingStyle.defaults(for: .personal))
    }

    @Test func veryCasualForcesNoPeriodAndLowercase() {
        let style = WritingStyle.resolve(
            kind: .email, choice: StyleChoice(preset: .veryCasual, finalPeriod: .keep, lowercase: false))
        #expect(style == WritingStyle(preset: .veryCasual, finalPeriod: .never, lowercase: true))
        #expect(WritingStyle.forced(by: .casual) == nil)
        #expect(WritingStyle.forced(by: .standard) == nil)
    }

    @Test func aChoiceOfPresetKeepsTheOtherFieldsOfTheKind() {
        let style = WritingStyle.resolve(kind: .personal, choice: StyleChoice(preset: .standard))
        #expect(style.preset == .standard)
        #expect(style.finalPeriod == .never)
    }

    @Test func noAppIsInTwoKindsOrKeepsItsWording() {
        var seen: Set<String> = []
        for kind in WritingKind.allCases {
            for id in kind.defaultBundleIDs {
                #expect(!seen.contains(id), "\(id) is in two kinds")
                seen.insert(id)
                #expect(!CleanupRouting.defaultRulesOnlyBundleIDs.contains(id), "\(id) keeps its wording")
            }
        }
        #expect(WritingKind.other.defaultBundleIDs.isEmpty)
        #expect(!WritingKind.other.hasApps)
        #expect(WritingKind.allCases.filter(\.hasApps).count == 3)
    }

    @Test func theDefaultKindOfAnApp() {
        #expect(WritingKind.defaultKind(forBundleID: "com.apple.mail") == .email)
        #expect(WritingKind.defaultKind(forBundleID: "com.tinyspeck.slackmacgap") == .workChat)
        #expect(WritingKind.defaultKind(forBundleID: "com.apple.MobileSMS") == .personal)
        #expect(WritingKind.defaultKind(forBundleID: "com.apple.TextEdit") == nil)
        #expect(WritingKind.defaultKind(forBundleID: "io.github.camkeith.halo") == nil)
        // Linear stays out on purpose (lead decision 2).
        #expect(WritingKind.defaultKind(forBundleID: "com.linear") == nil)
    }

    @Test func learningSkipsEverywhereElse() {
        #expect(WritingKind.learning == [.email, .workChat, .personal])
        #expect(!WritingKind.learning.contains(.other))
    }

    @Test func aChoiceRoundTripsThroughJSON() throws {
        let choice = StyleChoice(preset: .casual, finalPeriod: .longer, lowercase: true)
        let data = try JSONEncoder().encode([WritingKind.workChat.rawValue: choice])
        let back = try JSONDecoder().decode([String: StyleChoice].self, from: data)
        #expect(back[WritingKind.workChat.rawValue] == choice)
        let empty = try JSONDecoder().decode(StyleChoice.self, from: Data("{}".utf8))
        #expect(empty.isEmpty)
    }

    @Test func theSummaryNamesWhatChanged() {
        #expect(WritingStyle.defaults(for: .email).summary == "Standard")
        #expect(WritingStyle.defaults(for: .workChat).summary == "Standard, no period on one-liners")
        #expect(WritingStyle.defaults(for: .personal).summary == "Casual, no final period")
        #expect(WritingStyle(preset: .veryCasual, finalPeriod: .never, lowercase: true).summary == "Very casual")
        #expect(WritingStyle(preset: .standard, finalPeriod: .keep, lowercase: true).summary == "Standard, lowercase")
    }

    @Test func titlesAndNamesAreWritten() {
        #expect(WritingKind.allCases.allSatisfy { !$0.title.isEmpty && !$0.sentenceName.isEmpty })
        #expect(FinalPeriod.allCases.allSatisfy { !$0.title.isEmpty })
        #expect(FinalPeriod.keep.summaryPhrase == nil)
    }

    /// The reach Settings names must be what the passes do: a style may only claim what changes the text.
    @Test(arguments: DictationLanguage.allCases)
    func theReachOfALanguageIsWhatThePassesDo(language: DictationLanguage) {
        let email = "Hi Jon, the deck is in. Thanks, Cameron"
        let laidOut = EmailLayout.apply(email, language: language) != email
        let modelRuns =
            CleanupRouting.route(enabled: true, language: language, rulesOnlyApp: false, lowPower: false, words: 5)
            .route == .model
        #expect(laidOut == (StyleReach(language) == .full))
        #expect(modelRuns == (StyleReach(language) == .full))
        #expect((StyleReach(language) == .none) == !language.isUltraLanguage)
    }
}
