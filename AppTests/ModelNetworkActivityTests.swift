import Foundation
import HaloCore
import HaloModels
import HaloPlatform
import Synchronization
import Testing

@testable import Halo

@Suite @MainActor struct ModelNetworkActivityTests {
    @Test func appReadsPersistedOfflinePreference() throws {
        let suite = "halo-network-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "network.offline")

        let app = AppDelegate(networkDefaults: defaults)
        let policy = app.modelEgressSettings.policy
        #expect(policy.isOffline)
        app.modelEgressSettings.setOffline(false)
        #expect(!policy.isOffline)
        #expect(!defaults.bool(forKey: "network.offline"))
    }

    @Test func privacyOfflineControlReadsAndWritesTheAppPolicy() throws {
        let suite = "halo-network-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "network.offline")

        let app = AppDelegate(networkDefaults: defaults)
        let policy = app.modelEgressSettings.policy
        var sources = SettingsWindowTests.sources(.init())
        sources.network = app.modelEgressSettings
        let control = try #require(PrivacyHost(sources: sources).offline)
        #expect(control.wrappedValue)

        control.wrappedValue = false
        #expect(!policy.isOffline)
        #expect(!defaults.bool(forKey: "network.offline"))
        #expect(!control.wrappedValue)

        control.wrappedValue = true
        #expect(policy.isOffline)
        #expect(defaults.bool(forKey: "network.offline"))
        #expect(control.wrappedValue)
    }

    @Test func savedOfflineBlocksLaunchAndExplicitDownloadsUntilFreshActions() async throws {
        let suite = "halo-network-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let scratch = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        let root = scratch.appendingPathComponent(suite)
        defer { try? FileManager.default.removeItem(at: root) }
        let startup = ModelRegistry.parakeetUltra
        let legacy = ModelRegistry.s1MiniQ4KM
        let meeting = ModelRegistry.localVqe
        let queued = ModelRegistry.qwen35_4B
        let progress = OnboardingProgress(defaults: defaults)
        progress.completed = true
        progress.downloadConsent = true
        defaults.set(true, forKey: "network.offline")
        defaults.set(Data("[{\"id\":\"\(queued.id)\",\"paused\":false}]".utf8), forKey: ResourceCoordinator.queueKey)
        let source = StartupFileSource()
        func producers(_ defaults: UserDefaults) -> ModelDownloadProducers {
            ModelDownloadProducers(
                settings: ModelEgressSettings(defaults: defaults), defaults: defaults,
                progress: OnboardingProgress(defaults: defaults),
                makeStore: { ModelStore(root: root, source: source, egress: $0, availableCapacity: { _ in Int64.max }) }
            )
        }

        let boot = producers(defaults)
        boot.resources.register([queued])
        try #require(boot.settings.isOffline)
        #expect(boot.launch.route == .mainWindow)
        #expect(!boot.launch.resumeInstalls)
        await boot.resources.refresh()
        boot.resumeSavedChecklist([startup.id])
        #expect(boot.resources.install(legacy.id) == nil)
        #expect(boot.resources.readiness[legacy.id] == .failed(.offline))
        #expect(boot.resources.install(meeting.id) == nil)
        #expect(boot.resources.readiness[meeting.id] == .failed(.offline))
        LanguageModelActions.perform(.resume, queued.id, llm: nil, resources: boot.resources)
        #expect(boot.resources.readiness[queued.id] == .paused(completedBytes: 0, totalBytes: queued.totalBytes))
        #expect(source.repos.isEmpty)
        #expect(progress.downloadInterrupted)

        var sources = SettingsWindowTests.sources(.init())
        sources.network = boot.settings
        let control = try #require(PrivacyHost(sources: sources).offline)
        #expect(control.wrappedValue)
        control.wrappedValue = false
        #expect(boot.resources.readiness[legacy.id] == .missing)
        #expect(boot.resources.readiness[queued.id] == .paused(completedBytes: 0, totalBytes: queued.totalBytes))
        #expect(!defaults.bool(forKey: "network.offline"))

        let reopenedDefaults = try #require(UserDefaults(suiteName: suite))
        let reopened = producers(reopenedDefaults)
        reopened.resources.register([queued])
        try #require(!reopened.settings.isOffline)
        #expect(!reopened.launch.resumeInstalls)
        await reopened.resources.refresh()
        reopened.resumeSavedChecklist([startup.id])
        #expect(reopened.resources.readiness[startup.id] == .missing)
        #expect(reopened.resources.readiness[queued.id] == .paused(completedBytes: 0, totalBytes: queued.totalBytes))
        #expect(source.repos.isEmpty)

        let install = try #require(reopened.resources.install(legacy.id))
        await install.value
        let meetingInstall = try #require(reopened.resources.install(meeting.id))
        await meetingInstall.value
        LanguageModelActions.perform(.resume, queued.id, llm: nil, resources: reopened.resources)
        let failed = await eventually {
            if case .failed = reopened.resources.readiness[queued.id] { return true }
            return false
        }
        try #require(failed)
        #expect(source.repos == [legacy.repo, meeting.repo, queued.repo])
    }

    @Test func diagnosticsDownloadRequiresAFreshActionAfterOffline() async throws {
        let suite = "halo-network-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "network.offline")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = StartupFileSource()
        let settings = ModelEgressSettings(defaults: defaults)
        let producers = ModelDownloadProducers(
            settings: settings, defaults: defaults, progress: OnboardingProgress(defaults: defaults),
            makeStore: { ModelStore(root: root, source: source, egress: $0, availableCapacity: { _ in Int64.max }) })
        let monitor = HealthMonitor(
            probes: OnboardingModelTests.FakeSystem().probes,
            facts: SystemFacts(
                osVersion: OperatingSystemVersion(majorVersion: 26, minorVersion: 1, patchVersion: 0),
                signature: .certificate))
        let diagnostics = DiagnosticsWindowController(
            monitor: monitor, coordinator: producers.resources, speech: nil, dictation: nil)
        let model = ModelRegistry.s1MiniQ4KM
        func inputs() -> DiagnosticsInputs {
            DiagnosticsInputs(
                report: monitor.report, readiness: producers.resources.readiness, checkedAt: monitor.checkedAt)
        }

        #expect(producers.settings.isOffline)
        let offlineFix = try #require(DiagnosticsReportTests.row("model.\(model.id)", inputs())?.fix)
        #expect(offlineFix.title == "Download")
        diagnostics.actions.fix(offlineFix.id)
        #expect(producers.resources.readiness[model.id] == .failed(.offline))
        #expect(source.repos.isEmpty)
        #expect(DiagnosticsReportTests.row("model.\(model.id)", inputs())?.fix?.title == "Try Again")

        producers.settings.setOffline(false)
        for _ in 0..<30 { await Task.yield() }
        #expect(producers.resources.readiness[model.id] == .missing)
        #expect(source.repos.isEmpty)
        let onlineFix = try #require(DiagnosticsReportTests.row("model.\(model.id)", inputs())?.fix)
        #expect(onlineFix.title == "Download")
        diagnostics.actions.fix(onlineFix.id)
        let attempted = await eventually {
            if case .failed(.download) = producers.resources.readiness[model.id] { return true }
            return false
        }
        try #require(attempted)
        #expect(source.repos == [model.repo])
    }

    #if DEBUG
        @Test(arguments: [
            (["-HaloInstallOnboardingModels", "YES"], ModelRegistry.onboarding.map(\.repo)),
            (["-HaloInstallModel", ModelRegistry.parakeetUltra.id], [ModelRegistry.parakeetUltra.repo]),
            (["-HaloInstallModel", ModelRegistry.sileroVad.id], [ModelRegistry.sileroVad.repo]),
            (["-HaloInstallModel", ModelRegistry.localVqe.id], [ModelRegistry.localVqe.repo]),
        ]) func debugInstallRejectsTheOldLaunchGrant(arguments: [String], expectedRepositories: [String]) async throws {
            let suite = "halo-network-\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
            defer { try? FileManager.default.removeItem(at: root) }
            let source = StartupFileSource()
            let settings = ModelEgressSettings(defaults: defaults)
            func producers() -> ModelDownloadProducers {
                ModelDownloadProducers(
                    settings: settings, defaults: defaults, progress: OnboardingProgress(defaults: defaults),
                    makeStore: {
                        ModelStore(root: root, source: source, egress: $0, availableCapacity: { _ in Int64.max })
                    })
            }

            let initial = producers()
            settings.setOffline(true)
            settings.setOffline(false)
            await initial.runDebugInstalls(arguments: arguments)
            #expect(source.repos.isEmpty)

            let fresh = producers()
            await fresh.runDebugInstalls(arguments: arguments)
            #expect(source.repos == expectedRepositories)
        }
    #endif

    @Test func refusedSettingsDownloadCannotGrantLaunchConsent() throws {
        let suite = "halo-network-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let progress = OnboardingProgress(defaults: defaults)
        progress.completed = true
        let settings = ModelEgressSettings(defaults: defaults)
        settings.setOffline(true)
        let installer = HeldInstall(holdFirst: false)
        let installs = OnboardingInstalls(installer: installer, egress: settings.policy, progress: progress)

        let cleanup = ModelRegistry.s1MiniQ4KM.id
        let startup = ModelRegistry.parakeetUltra.id
        #expect(!installs.download([cleanup, startup]))
        #expect(!installs.download([cleanup], resumesChecklist: false))
        #expect(installer.started.isEmpty)
        #expect(!progress.downloadConsent)
        #expect(!progress.downloadInterrupted)

        settings.setOffline(false)
        let reopened = try #require(UserDefaults(suiteName: suite))
        #expect(!LaunchRoute.decide(progress: OnboardingProgress(defaults: reopened)).resumeInstalls)
        #expect(installer.started.isEmpty)
    }

    @Test func explicitOnboardingDownloadWhileInterruptedInstallDrainsIsNotLost() async throws {
        let suite = "halo-network-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let network = ModelEgressSettings(defaults: defaults)
        let installer = HeldInstall()
        let installs = OnboardingInstalls(installer: installer, egress: network.policy)
        let ultra = ModelRegistry.parakeetUltra.id
        let cleanup = ModelRegistry.s1MiniQ4KM.id
        installs.download([ultra, cleanup])
        try #require(await eventually { installer.release != nil })
        defer { installer.finish() }

        network.setOffline(true)
        network.setOffline(false)
        installs.download([cleanup])
        #expect(installer.started == [ultra])
        installer.finish()

        try #require(await eventually { installer.started.count == 2 })
        #expect(installer.started == [ultra, cleanup])
        #expect(!installs.isPaused)
    }

    @Test func resumingChecklistQueuesRemainingModelsBehindSingleInstall() async throws {
        let suite = "halo-network-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = ModelEgressSettings(defaults: defaults)
        let progress = OnboardingProgress(defaults: defaults)
        progress.downloadConsent = true
        progress.downloadInterrupted = true
        let installer = HeldInstall()
        let installs = OnboardingInstalls(installer: installer, egress: settings.policy, progress: progress)
        let ultra = ModelRegistry.parakeetUltra.id
        let cleanup = ModelRegistry.s1MiniQ4KM.id

        #expect(installs.download([ultra], resumesChecklist: false))
        try #require(await eventually { installer.release != nil })
        defer { installer.finish() }
        #expect(installs.isPaused)

        #expect(installs.download([ultra, cleanup]))
        #expect(installer.started == [ultra])
        installer.finish()

        try #require(await eventually { installer.started.contains(cleanup) })
        #expect(installer.started == [ultra, cleanup])
        #expect(!progress.downloadInterrupted)
    }

    @Test func relaunchDoesNotResumeAnOfflineInterruptedChecklist() async throws {
        let suite = "halo-network-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let network = ModelEgressSettings(defaults: defaults)
        let progress = OnboardingProgress(defaults: defaults)
        progress.downloadConsent = true
        progress.completed = true
        let installer = HeldInstall()
        let installs = OnboardingInstalls(installer: installer, egress: network.policy, progress: progress)
        let ultra = ModelRegistry.parakeetUltra.id
        let cleanup = ModelRegistry.s1MiniQ4KM.id
        let selection = [ultra, cleanup]
        if LaunchRoute.decide(progress: progress).resumeInstalls { installs.start(selection) }
        try #require(await eventually { installer.release != nil })
        defer { installer.finish() }

        network.setOffline(true)
        network.setOffline(false)
        // Relaunch before the old transfer has even acknowledged cancellation.
        let relaunchedDefaults = try #require(UserDefaults(suiteName: suite))
        let saved = OnboardingProgress(defaults: relaunchedDefaults)
        let online = ModelEgressSettings(defaults: relaunchedDefaults)
        let relaunchedInstaller = HeldInstall(holdFirst: false)
        let relaunched = OnboardingInstalls(installer: relaunchedInstaller, egress: online.policy, progress: saved)
        #expect(saved.downloadConsent)
        #expect(!online.isOffline)
        let launch = LaunchRoute.decide(progress: saved)
        #expect(!launch.resumeInstalls)
        if launch.resumeInstalls { relaunched.start(selection) }
        #expect(relaunched.isPaused)
        for _ in 0..<30 { await Task.yield() }
        #expect(relaunchedInstaller.started.isEmpty)

        relaunched.download([cleanup], resumesChecklist: false)
        try #require(await eventually { relaunchedInstaller.started.contains(cleanup) })
        #expect(relaunchedInstaller.started == [cleanup])
        #expect(relaunched.isPaused)
        #expect(saved.downloadInterrupted)
        #expect(!LaunchRoute.decide(progress: saved).resumeInstalls)

        let nextInstaller = HeldInstall(holdFirst: false)
        let nextLaunch = OnboardingInstalls(installer: nextInstaller, egress: online.policy, progress: saved)
        #expect(nextLaunch.isPaused)
        #expect(nextInstaller.started.isEmpty)
        nextLaunch.download(selection)
        try #require(await eventually { nextInstaller.started == selection })
        #expect(!nextLaunch.isPaused)
        #expect(!saved.downloadInterrupted)
    }

    @Test func offlineChecklistClickKeepsRemovalMarks() async throws {
        let suite = "halo-network-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let network = ModelEgressSettings(defaults: defaults)
        let progress = OnboardingProgress(defaults: defaults)
        let cleanup = ModelRegistry.s1MiniQ4KM.id
        progress.removedModels = [cleanup]
        let installer = HeldInstall(holdFirst: false)
        let installs = OnboardingInstalls(installer: installer, egress: network.policy, progress: progress)

        network.setOffline(true)
        installs.download([cleanup])
        #expect(progress.removedModels == [cleanup])
        network.setOffline(false)
        for _ in 0..<30 { await Task.yield() }
        #expect(installer.started.isEmpty)

        installs.download([cleanup])
        try #require(await eventually { installer.started.contains(cleanup) })
        #expect(installer.started == [cleanup])
        #expect(progress.removedModels.isEmpty)
    }

    @Test func reopeningAdmissionDoesNotContinueAnInterruptedOnboardingSequence() async throws {
        let suite = "halo-network-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let network = ModelEgressSettings(defaults: defaults)
        let installer = HeldInstall()
        let installs = OnboardingInstalls(installer: installer, egress: network.policy)
        let ultra = ModelRegistry.parakeetUltra.id
        let cleanup = ModelRegistry.s1MiniQ4KM.id
        installs.download([ultra, cleanup])
        try #require(await eventually { installer.release != nil })

        network.setOffline(true)
        network.setOffline(false)
        installer.finish()
        try #require(await eventually { installs.isPaused })
        #expect(installer.started == [ultra])

        // A fresh explicit action starts the waiting model, rather than replaying the sequence.
        installs.download([cleanup])
        try #require(await eventually { installer.started.count == 2 })
        #expect(installer.started == [ultra, cleanup])
        #expect(!installs.isPaused)
    }
}

final class StartupFileSource: ModelFileSource {
    private let requests = Mutex<[String]>([])
    var repos: [String] { requests.withLock { $0 } }

    func download(
        repo: String, revision: String, path: String, to destination: URL, progress: Progress,
        egress: ModelEgressPolicy, permit: ModelEgressPolicy.Permit
    ) async throws {
        requests.withLock { $0.append(repo) }
        throw URLError(.notConnectedToInternet)
    }

    func discardPartialData(repo: String) throws {}
}

@MainActor private final class HeldInstall: ModelInstalling {
    var readiness: [ModelSpec.ID: ModelReadiness] { [:] }
    private(set) var started: [ModelSpec.ID] = []
    private(set) var release: CheckedContinuation<Void, Never>?
    private let holdFirst: Bool

    init(holdFirst: Bool = true) { self.holdFirst = holdFirst }

    func install(_ id: ModelSpec.ID) -> Task<Void, Never>? {
        started.append(id)
        guard holdFirst, started.count == 1 else { return nil }
        return Task { await withCheckedContinuation { release = $0 } }
    }

    func remove(_ id: ModelSpec.ID) async {}

    func finish() {
        release?.resume()
        release = nil
    }
}
