import Foundation
import HaloCore
import HaloPlatform
import Testing

@MainActor
struct CleanupSettingsTests {
    /// A fresh suite per test, removed at the end; never the app's real domain.
    private final class Suite {
        let name = "io.github.camkeith.halo.tests.cleanup.\(UUID().uuidString)"
        let defaults: UserDefaults

        init() { defaults = UserDefaults(suiteName: name)! }

        deinit { defaults.removePersistentDomain(forName: name) }
    }

    private let suite = Suite()

    private func settings(defaultList: Set<String> = CleanupRouting.defaultRulesOnlyBundleIDs) -> CleanupSettings {
        CleanupSettings(defaults: suite.defaults, defaultRulesOnly: defaultList)
    }

    @Test func defaults() {
        let settings = settings()
        #expect(settings.enabled)
        #expect(settings.style == .standard)
        #expect(settings.lists)
        #expect(settings.matchContext)
        #expect(settings.rulesOnlyAdded.isEmpty)
        #expect(settings.rulesOnlyRemoved.isEmpty)
        #expect(settings.effectiveRulesOnly == CleanupRouting.defaultRulesOnlyBundleIDs)
        #expect(CleanupSettings(defaults: suite.defaults).effectiveRulesOnly.contains("com.apple.dt.Xcode"))
    }

    @Test func eachKeyPersists() {
        let first = settings()
        first.enabled = false
        first.style = .veryCasual
        first.lists = false
        first.matchContext = false
        first.add("com.apple.Notes")
        first.remove("com.apple.dt.Xcode")
        let second = settings()
        #expect(!second.enabled)
        #expect(second.style == .veryCasual)
        #expect(!second.lists)
        #expect(!second.matchContext)
        #expect(second.rulesOnlyAdded == ["com.apple.Notes"])
        #expect(second.rulesOnlyRemoved == ["com.apple.dt.Xcode"])
        let defaults = suite.defaults
        #expect(defaults.object(forKey: CleanupSettings.Key.enabled) as? Bool == false)
        #expect(defaults.string(forKey: CleanupSettings.Key.style) == "veryCasual")
        #expect(defaults.object(forKey: CleanupSettings.Key.lists) as? Bool == false)
        #expect(defaults.object(forKey: CleanupSettings.Key.matchContext) as? Bool == false)
        #expect(defaults.stringArray(forKey: CleanupSettings.Key.rulesOnlyAdded) == ["com.apple.Notes"])
        #expect(defaults.stringArray(forKey: CleanupSettings.Key.rulesOnlyRemoved) == ["com.apple.dt.Xcode"])
    }

    @Test func unknownStoredValuesFallBackToTheDefaults() {
        suite.defaults.set("formal", forKey: CleanupSettings.Key.style)
        suite.defaults.set("yes", forKey: CleanupSettings.Key.enabled)
        let settings = settings()
        #expect(settings.style == .standard)
        #expect(settings.enabled)
    }

    @Test func addingThenRemovingADefaultApp() {
        let settings = settings()
        settings.remove("com.apple.dt.Xcode")
        #expect(!settings.effectiveRulesOnly.contains("com.apple.dt.Xcode"))
        settings.add("com.apple.dt.Xcode")
        #expect(settings.effectiveRulesOnly.contains("com.apple.dt.Xcode"))
        #expect(settings.rulesOnlyAdded.isEmpty)
        #expect(settings.rulesOnlyRemoved.isEmpty)
        settings.add("com.apple.Notes")
        #expect(settings.effectiveRulesOnly.contains("com.apple.Notes"))
        settings.remove("com.apple.Notes")
        #expect(!settings.effectiveRulesOnly.contains("com.apple.Notes"))
        #expect(settings.rulesOnlyAdded.isEmpty)
        #expect(settings.rulesOnlyRemoved.isEmpty)
    }

    @Test func removingATerminalChangesNothingAndStoresNothing() {
        let settings = settings()
        settings.remove("com.apple.Terminal")
        #expect(settings.effectiveRulesOnly.contains("com.apple.Terminal"))
        #expect(settings.rulesOnlyRemoved.isEmpty)
        #expect(suite.defaults.object(forKey: CleanupSettings.Key.rulesOnlyRemoved) == nil)
        #expect(suite.defaults.object(forKey: CleanupSettings.Key.rulesOnlyAdded) == nil)
    }

    @Test func aStoredTerminalRemovalIsIgnored() {
        suite.defaults.set(["com.apple.Terminal"], forKey: CleanupSettings.Key.rulesOnlyRemoved)
        #expect(settings().effectiveRulesOnly.contains("com.apple.Terminal"))
    }

    @Test func aNewDefaultReachesAChangedListButNotARemoval() {
        let old = CleanupRouting.defaultRulesOnlyBundleIDs
        let newer = old.union(["com.example.NewEditor"])
        // A user who changed the list in an older version.
        settings(defaultList: old).add("com.apple.Notes")
        settings(defaultList: old).remove("com.apple.dt.Xcode")
        let upgraded = settings(defaultList: newer)
        #expect(upgraded.effectiveRulesOnly.contains("com.example.NewEditor"))
        #expect(upgraded.effectiveRulesOnly.contains("com.apple.Notes"))
        #expect(!upgraded.effectiveRulesOnly.contains("com.apple.dt.Xcode"))
        // A user who removed that id keeps it removed when a later version ships it again.
        upgraded.remove("com.example.NewEditor")
        #expect(!settings(defaultList: newer).effectiveRulesOnly.contains("com.example.NewEditor"))
    }

    @Test func restoreDefaults() {
        let settings = settings()
        settings.add("com.apple.Notes")
        settings.remove("com.apple.dt.Xcode")
        settings.style = .casual
        settings.restoreDefaultRulesOnly()
        #expect(settings.effectiveRulesOnly == CleanupRouting.defaultRulesOnlyBundleIDs)
        #expect(settings.style == .casual)
        #expect(self.settings().effectiveRulesOnly == CleanupRouting.defaultRulesOnlyBundleIDs)
    }

    @Test func resetCleanupRestoresEveryKeyAndTheDefaultList() {
        let settings = settings()
        settings.enabled = false
        settings.style = .veryCasual
        settings.lists = false
        settings.matchContext = false
        settings.add("com.apple.Notes")
        settings.remove("com.apple.dt.Xcode")
        settings.resetCleanup()
        for reread in [settings, self.settings()] {
            #expect(reread.enabled)
            #expect(reread.style == .standard)
            #expect(reread.lists)
            #expect(reread.matchContext)
            #expect(reread.effectiveRulesOnly == CleanupRouting.defaultRulesOnlyBundleIDs)
        }
    }
}
