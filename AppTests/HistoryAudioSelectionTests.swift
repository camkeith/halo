import Foundation
import HaloPlatform
import Testing

@testable import Halo

@Suite @MainActor struct HistoryAudioSelectionTests {
    @Test(arguments: [DictationKeep.oneDay, .sevenDays], [DictationKeep.thirtyDays, .forever])
    func submittingTheDisplayedAudioPlaceholderKeepsTheFixedCap(
        short: DictationKeep, long: DictationKeep
    ) async throws {
        let name = "halo.history.audio.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = DictationHistorySettings(defaults: defaults)
        settings.audio = .sevenDays
        let model = HistorySettingsModel(settings: settings)
        model.store = Counts()

        await model.setKeep(short)
        #expect(model.state.audio == DictationAudioKeep.sameAsDictations.rawValue)
        let displayedChoice = try #require(DictationAudioKeep(rawValue: model.state.audio))
        await model.setAudio(displayedChoice)
        #expect(defaults.string(forKey: DictationHistorySettings.Key.audio) == DictationAudioKeep.sevenDays.rawValue)
        #expect(model.state.confirmation == nil)

        await model.setKeep(long)
        #expect(model.state.audio == DictationAudioKeep.sevenDays.rawValue)
        #expect(settings.effectiveAudioSeconds == DictationAudioKeep.sevenDays.seconds)
    }

    @Test(arguments: [DictationKeep.thirtyDays, .forever])
    func selectingSameAsDictationsWhenTheFixedCapIsVisibleSavesIt(keep: DictationKeep) async throws {
        let name = "halo.history.audio.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = DictationHistorySettings(defaults: defaults)
        settings.keep = keep
        let model = HistorySettingsModel(settings: settings)
        model.store = Counts()

        #expect(model.state.audio == DictationAudioKeep.sevenDays.rawValue)
        await model.setAudio(.sameAsDictations)
        #expect(
            defaults.string(forKey: DictationHistorySettings.Key.audio) == DictationAudioKeep.sameAsDictations.rawValue)
        #expect(settings.effectiveAudioSeconds == keep.seconds)
    }

    private final class Counts: HistorySettingsStore {
        func dictationCount(createdBefore date: Date) async throws -> Int { 0 }
        func dictationAudioCount(createdBefore date: Date) async throws -> Int { 12 }
    }
}
