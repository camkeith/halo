import Foundation
import HaloCore
import HaloPlatform
import Testing

/// The kind of writing and its style as `CleanupSettings` stores them (add-writing-styles-and-languages D3).
@MainActor
struct WritingStyleSettingsTests {
    /// A fresh suite per test, removed at the end; never the app's real domain.
    private final class Suite {
        let name = "io.github.camkeith.halo.tests.writingstyle.\(UUID().uuidString)"
        let defaults: UserDefaults

        init() { defaults = UserDefaults(suiteName: name)! }

        deinit { defaults.removePersistentDomain(forName: name) }
    }

    private let suite = Suite()
    private static let messages = "com.apple.MobileSMS"
    private static let slack = "com.tinyspeck.slackmacgap"
    private static let notes = "com.apple.Notes"

    private func settings() -> CleanupSettings { CleanupSettings(defaults: suite.defaults) }

    @Test func theDefaultKindOfEachApp() {
        let settings = settings()
        #expect(settings.writingKind(bundleID: "com.apple.mail") == .email)
        #expect(settings.writingKind(bundleID: Self.slack) == .workChat)
        #expect(settings.writingKind(bundleID: Self.messages) == .personal)
        #expect(settings.writingKind(bundleID: Self.notes) == .other)
        #expect(settings.writingKind(bundleID: nil) == .other)
        #expect(settings.writingKind(bundleID: "io.github.camkeith.halo") == .other)
    }

    @Test func theDefaultStyleOfEachKind() {
        let settings = settings()
        #expect(settings.writingStyle(for: .email).finalPeriod == .keep)
        #expect(settings.writingStyle(for: .workChat).finalPeriod == .longer)
        #expect(
            settings.writingStyle(for: .personal)
                == WritingStyle(preset: .casual, finalPeriod: .never, lowercase: false))
        #expect(settings.writingStyle(bundleID: Self.messages).finalPeriod == .never)
        #expect(settings.writingStyle(bundleID: Self.notes).finalPeriod == .keep)
    }

    @Test(arguments: [CleanupStyle.casual, .veryCasual])
    func anExistingChoiceCarriesIntoEveryKind(old: CleanupStyle) {
        suite.defaults.set(old.rawValue, forKey: CleanupSettings.Key.style)
        let first = settings()
        for kind in WritingKind.learning { #expect(first.writingStyle(for: kind).preset == old) }
        #expect(first.writingStyle(for: .other).preset == old)
        // The owner changes one kind back; the carry-over never runs again.
        first.setPreset(.standard, for: .personal)
        let second = settings()
        #expect(second.writingStyle(for: .personal).preset == .standard)
        #expect(second.writingStyle(for: .email).preset == old)
    }

    @Test func standardCarriesNothingAndStillRunsOnce() {
        let first = settings()
        #expect(first.kindStyles.isEmpty)
        #expect(suite.defaults.data(forKey: CleanupSettings.Key.kindStyles) != nil)
        // A style chosen after the first launch stays with Everywhere else alone.
        first.setPreset(.veryCasual, for: .other)
        let second = settings()
        #expect(second.writingStyle(for: .other).preset == .veryCasual)
        #expect(second.writingStyle(for: .email).preset == .standard)
    }

    @Test func eachChoicePersists() {
        let first = settings()
        first.setFinalPeriod(.never, for: .email)
        first.setLowercase(true, for: .workChat)
        first.setPreset(.casual, for: .personal)
        first.move(Self.notes, to: .workChat)
        let second = settings()
        #expect(second.writingStyle(for: .email).finalPeriod == .never)
        #expect(second.writingStyle(for: .workChat).lowercase)
        #expect(second.writingStyle(for: .personal).preset == .casual)
        #expect(second.writingKind(bundleID: Self.notes) == .workChat)
    }

    @Test func everywhereElseKeepsTheOldStyleKey() {
        let settings = settings()
        settings.setPreset(.casual, for: .other)
        #expect(settings.style == .casual)
        #expect(suite.defaults.string(forKey: CleanupSettings.Key.style) == "casual")
        #expect(settings.writingStyle(for: .other).preset == .casual)
        #expect(settings.writingStyle(for: .email).preset == .standard)
    }

    @Test func changingOneKindLeavesTheOthers() {
        let settings = settings()
        settings.setFinalPeriod(.never, for: .workChat)
        #expect(settings.writingStyle(for: .email) == WritingStyle.defaults(for: .email))
        #expect(settings.writingStyle(for: .personal) == WritingStyle.defaults(for: .personal))
    }

    @Test func movingAnAppBackToItsDefaultKindKeepsNoRow() {
        let settings = settings()
        settings.move(Self.messages, to: .workChat)
        #expect(settings.appKinds[Self.messages] == .workChat)
        settings.move(Self.messages, to: .personal)
        #expect(settings.appKinds[Self.messages] == nil)
        #expect(settings.writingKind(bundleID: Self.messages) == .personal)
        settings.move(Self.notes, to: .other)
        #expect(settings.appKinds[Self.notes] == nil)
    }

    @Test func removingADefaultAppMovesItToEverywhereElse() {
        let settings = settings()
        settings.removeApp(Self.messages)
        #expect(settings.writingKind(bundleID: Self.messages) == .other)
        #expect(!settings.apps(in: .personal).contains(Self.messages))
        #expect(settings.writingStyle(bundleID: Self.messages).finalPeriod == .keep)
    }

    @Test func theAppListOfAKind() {
        let settings = settings()
        #expect(settings.apps(in: .personal) == WritingKind.personal.defaultBundleIDs)
        settings.move(Self.notes, to: .personal)
        settings.removeApp(Self.messages)
        #expect(settings.apps(in: .personal).contains(Self.notes))
        #expect(!settings.apps(in: .personal).contains(Self.messages))
        #expect(settings.apps(in: .other).isEmpty)
    }

    @Test func restoreDefaultsClearsTheStyleAndTheMoves() {
        let settings = settings()
        settings.setFinalPeriod(.never, for: .workChat)
        settings.move(Self.notes, to: .workChat)
        settings.removeApp(Self.slack)
        #expect(settings.isCustomized(.workChat))
        settings.restoreDefaults(for: .workChat)
        #expect(!settings.isCustomized(.workChat))
        #expect(settings.writingStyle(for: .workChat) == WritingStyle.defaults(for: .workChat))
        #expect(settings.writingKind(bundleID: Self.notes) == .other)
        #expect(settings.writingKind(bundleID: Self.slack) == .workChat)
    }

    @Test func restoreDefaultsForEverywhereElseClearsTheOldKey() {
        let settings = settings()
        settings.setPreset(.veryCasual, for: .other)
        #expect(settings.isCustomized(.other))
        settings.restoreDefaults(for: .other)
        #expect(settings.style == .standard)
        #expect(!settings.isCustomized(.other))
    }

    /// Everywhere else lists no apps, so its Restore Defaults must not move one back into another kind behind the
    /// owner's back.
    @Test func restoreDefaultsForEverywhereElseLeavesTheRemovedApps() {
        let settings = settings()
        settings.removeApp(Self.slack)
        #expect(!settings.isCustomized(.other))
        settings.setPreset(.casual, for: .other)
        settings.restoreDefaults(for: .other)
        #expect(settings.writingKind(bundleID: Self.slack) == .other)
        #expect(settings.isCustomized(.workChat))
    }

    @Test func anUnknownStoredValueIsIgnored() {
        suite.defaults.set(Data("not json".utf8), forKey: CleanupSettings.Key.kindStyles)
        suite.defaults.set(["com.apple.Notes": "shouting"], forKey: CleanupSettings.Key.appKinds)
        let settings = settings()
        #expect(settings.kindStyles.isEmpty)
        #expect(settings.appKinds.isEmpty)
        #expect(settings.writingKind(bundleID: Self.notes) == .other)
        let encoded = try? JSONEncoder().encode(["email": StyleChoice(), "nonsense": StyleChoice(lowercase: true)])
        suite.defaults.set(encoded, forKey: CleanupSettings.Key.kindStyles)
        let reread = CleanupSettings(defaults: suite.defaults)
        #expect(reread.kindStyles.isEmpty)
    }

    @Test func resetSettingsClearsBothKeys() {
        let settings = settings()
        settings.setFinalPeriod(.never, for: .email)
        settings.move(Self.notes, to: .personal)
        settings.resetCleanup()
        #expect(settings.kindStyles.isEmpty)
        #expect(settings.appKinds.isEmpty)
        #expect(settings.writingStyle(for: .email) == WritingStyle.defaults(for: .email))
    }

    @Test func aVeryCasualKindForcesItsOtherFields() {
        let settings = settings()
        settings.setFinalPeriod(.keep, for: .personal)
        settings.setPreset(.veryCasual, for: .personal)
        let style = settings.writingStyle(for: .personal)
        #expect(style.finalPeriod == .never)
        #expect(style.lowercase)
        // The owner's period choice is still stored, so going back to Casual restores it.
        settings.setPreset(.casual, for: .personal)
        #expect(settings.writingStyle(for: .personal).finalPeriod == .keep)
    }
}
