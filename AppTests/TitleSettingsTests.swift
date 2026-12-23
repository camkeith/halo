import Foundation
import Testing

@testable import Halo

/// Settings › General › Write short titles (add-notes-ai D19).
@MainActor @Suite struct TitleSettingsTests {
    /// Off by the lead's decision of 2026-12-22, until title quality is measured.
    @Test func titlesAreOffUntilThePersonTurnsThemOn() throws {
        let suite = "halo.titles.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = TitleSettings(defaults: defaults)
        #expect(!settings.writesTitles)
        settings.set(true)
        #expect(settings.writesTitles)
        #expect(TitleSettings(defaults: defaults).writesTitles)
        settings.set(false)
        #expect(!TitleSettings(defaults: defaults).writesTitles)
    }

    /// A reset leaves no stored choice, so the person follows the default of the build they run.
    @Test func aResetForgetsTheChoice() throws {
        let suite = "halo.titles.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = TitleSettings(defaults: defaults)
        settings.set(true)
        settings.reset()
        #expect(!settings.writesTitles)
        #expect(defaults.object(forKey: TitleSettings.key) == nil)
    }
}
