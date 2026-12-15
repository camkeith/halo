import Foundation
import HaloCore
import HaloModels
import Testing

@testable import Halo

/// A model removed in Settings › Models or with Delete Downloaded Models stays out of the next launch's resume
/// (update-legal-terms task 6.2), as onboarding's own removal does; the Privacy Policy relies on it.
@Suite @MainActor struct SettingsModelRemovalTests {
    @Test(arguments: [false, true])
    func removedModelsStayOutOfTheNextLaunch(all: Bool) async throws {
        let name = "halo.settings.model-removal.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let progress = OnboardingProgress(defaults: defaults)
        // The launch resume covers the first-run models; word boosting is never resumed (add-personalization D6).
        let selected = DownloadChoice.firstRunModels.map(\.id)
        let removed = all ? selected : [ModelRegistry.parakeetV2.id]
        let expected = selected.filter { !removed.contains($0) }
        progress.completed = true
        progress.downloadConsent = true
        progress.downloadSelection = selected
        let installer = OnboardingModelTests.FakeInstaller()
        let installs = OnboardingInstalls(
            installer: installer, egress: ModelEgressSettings(defaults: defaults).policy, progress: progress)

        await SettingsWindowController.removeModels(removed, using: installs, coordinator: nil)
        #expect(installer.log == removed.map { "remove \($0)" })

        let relaunched = OnboardingProgress(defaults: try #require(UserDefaults(suiteName: name)))
        #expect(relaunched.removedModels == Set(removed))
        try #require(LaunchRoute.decide(progress: relaunched).resumeInstalls)
        let choice = DownloadChoice(progress: relaunched, memoryBytes: nil)
        #expect(choice.installOrder == selected)
        let resumedInstaller = OnboardingModelTests.FakeInstaller()
        let resumed = OnboardingInstalls(
            installer: resumedInstaller, egress: ModelEgressSettings(defaults: defaults).policy,
            progress: relaunched)
        resumed.start(choice.installOrder)
        if expected.isEmpty {
            for _ in 0..<30 { await Task.yield() }
        } else {
            #expect(await eventually { resumedInstaller.installed == expected })
        }
        #expect(resumedInstaller.installed == expected)

        // Settings' own Download clears the removed mark for that model only.
        let requested = ModelRegistry.parakeetV2.id
        resumed.unskip(requested)
        #expect(relaunched.removedModels == Set(removed).subtracting([requested]))
    }
}
