import Foundation
import HaloCore
import HaloPlatform
import Testing

/// Which text may teach a habit of writing style, and what a habit does (add-writing-styles-and-languages D8).
@MainActor
struct StyleLearningTests {
    /// A fresh suite per test, removed at the end; never the app's real domain.
    private final class Suite {
        let name = "io.github.camkeith.halo.tests.stylelearning.\(UUID().uuidString)"
        let defaults: UserDefaults

        init() { defaults = UserDefaults(suiteName: name)! }

        deinit { defaults.removePersistentDomain(forName: name) }
    }

    @MainActor private final class Reports {
        var all: [(id: UUID, kind: WritingKind, signs: [StyleSign])] = []
    }

    private let suite = Suite()
    private let settings: CleanupSettings
    private let reports = Reports()
    private static let slack = "com.tinyspeck.slackmacgap"
    private static let keep = StyleSign(trait: .finalPeriod, value: .keep)

    init() {
        settings = CleanupSettings(defaults: suite.defaults)
        settings.onStyleSigns = { [reports] in reports.all.append(($0, $1, $2)) }
    }

    private func cleaned(
        _ kind: WritingKind = .workChat, route: CleanupRoute = .model, reason: CleanupReason = .none
    ) -> CleanedTranscript {
        CleanedTranscript(
            transcript: "on my way", text: "On my way", route: route, reason: reason, trip: nil, modelID: nil,
            milliseconds: 10, kind: kind, droppedFinalPeriod: true)
    }

    private func style(_ cleaned: CleanedTranscript?, snippets: Int = 0) -> InsertedStyle? {
        settings.insertedStyle(cleaned, language: .en, snippets: snippets)
    }

    /// Three agreeing signs on two days, newest first.
    private static func habit(_ kind: WritingKind, _ sign: StyleSign) -> StyleHabits {
        StyleHabits(
            signs: ["2", "2", "1"].map {
                RecordedStyleSign(kind: kind, trait: sign.trait, value: sign.value, day: $0)
            })
    }

    @Test func onlyAStyledInsertionInANamedKindTeaches() {
        #expect(
            style(cleaned())
                == InsertedStyle(kind: .workChat, style: .defaults(for: .workChat), language: .en))
        #expect(style(cleaned(route: .rules, reason: .tooLong)) != nil)
        #expect(style(cleaned(.other)) == nil)
        #expect(style(cleaned(route: .none, reason: .off)) == nil)
        #expect(style(cleaned(route: .rules, reason: .rulesOnlyApp)) == nil)
        #expect(style(cleaned(), snippets: 1) == nil)
        #expect(style(nil) == nil)
    }

    @Test func anEditIsReportedWithItsDictationAndKind() throws {
        let id = UUID()
        settings.reportStyle(of: id, inserted: "Jon has the deck", edited: "Jon has the deck.", style: style(cleaned()))
        let report = try #require(reports.all.first)
        #expect(report.id == id && report.kind == .workChat)
        #expect(report.signs == [Self.keep])
        #expect(reports.all.count == 1)
    }

    /// The part left alone speaks for the style in use, beside the part that changed.
    @Test func anUntouchedTraitIsReportedBesideAnEditedOne() {
        settings.reportStyle(of: UUID(), inserted: "On my way", edited: "On my way.", style: style(cleaned()))
        #expect(reports.all.map(\.signs) == [[Self.keep, StyleSign(trait: .lowercase, value: .off)]])
    }

    @Test func aTraitTheOwnerSetReportsNothing() {
        let inserted = style(cleaned())
        settings.setFinalPeriod(.never, for: .workChat)
        settings.reportStyle(of: UUID(), inserted: "Jon has the deck", edited: "Jon has the deck.", style: inserted)
        #expect(reports.all.isEmpty)
        // The other trait is still open.
        settings.reportStyle(of: UUID(), inserted: "The deck is in", edited: "the deck is in", style: inserted)
        #expect(reports.all.map(\.signs) == [[StyleSign(trait: .lowercase, value: .on)]])
    }

    @Test func veryCasualAndCleanupOffReportNothing() {
        let inserted = style(cleaned())
        settings.setPreset(.veryCasual, for: .workChat)
        settings.reportStyle(of: UUID(), inserted: "Jon has the deck", edited: "Jon has the deck.", style: inserted)
        settings.setPreset(.standard, for: .workChat)
        settings.enabled = false
        settings.reportStyle(of: UUID(), inserted: "Jon has the deck", edited: "Jon has the deck.", style: inserted)
        #expect(reports.all.isEmpty)
    }

    @Test func aRewordingReportsNothing() {
        settings.reportStyle(
            of: UUID(), inserted: "On my way", edited: "I will be there soon.", style: style(cleaned()))
        #expect(reports.all.isEmpty)
    }

    @Test func aCorrectionGivesSignsForTheAppsKind() throws {
        func signs(_ bundleID: String?, _ corrected: String) -> (kind: WritingKind, signs: [StyleSign])? {
            settings.correctionSigns(
                bundleID: bundleID, cleaned: "On my way", corrected: corrected, language: .en)
        }
        let found = try #require(signs(Self.slack, "On my way."))
        #expect(found.kind == .workChat && found.signs == [Self.keep])
        // Left as it was, in Everywhere else, or in an app that keeps its wording: nothing.
        #expect(signs(Self.slack, "On my way") == nil)
        #expect(signs("com.apple.Notes", "On my way.") == nil)
        #expect(signs(nil, "On my way.") == nil)
        settings.enabled = false
        #expect(signs(Self.slack, "On my way.") == nil)
        settings.enabled = true
        settings.add(Self.slack)
        #expect(signs(Self.slack, "On my way.") == nil)
    }

    @Test func aHabitChangesTheStyleUntilTheOwnerChooses() throws {
        settings.habits = Self.habit(.workChat, Self.keep)
        #expect(settings.writingStyle(for: .workChat).finalPeriod == .keep)
        #expect(settings.writingStyle(for: .email) == .defaults(for: .email))
        let used = try #require(settings.habitsInUse(for: .workChat).first)
        #expect(used.trait == .finalPeriod && used.habit == .init(value: .keep, count: 3, of: 3))
        // Undo makes the earlier value the owner's choice.
        settings.choose(.finalPeriod, from: .defaults(for: .workChat), for: .workChat)
        #expect(settings.writingStyle(for: .workChat).finalPeriod == .longer)
        #expect(settings.habitsInUse(for: .workChat).isEmpty)
        #expect(settings.choice(for: .workChat) == StyleChoice(finalPeriod: .longer))
    }

    @Test func aHabitIsNotStoredAndResetSettingsLeavesIt() {
        settings.habits = Self.habit(.workChat, Self.keep)
        #expect(!settings.isCustomized(.workChat))
        settings.resetCleanup()
        #expect(settings.writingStyle(for: .workChat).finalPeriod == .keep)
        #expect(CleanupSettings(defaults: suite.defaults).habits.isEmpty)
    }

    @Test func lowercaseIsLearnedToo() {
        settings.habits = Self.habit(.personal, StyleSign(trait: .lowercase, value: .on))
        #expect(settings.writingStyle(for: .personal).lowercase)
        settings.choose(.lowercase, from: .defaults(for: .personal), for: .personal)
        #expect(!settings.writingStyle(for: .personal).lowercase)
    }
}
