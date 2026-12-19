import Foundation
import HaloCore
import Synchronization
import Testing

@testable import HaloModels

@Suite struct ModelEgressPolicyTests {
    @MainActor @Test func storePassesSharedAdmissionToItsFileSource() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "halo-egress-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let egress = ModelEgressPolicy(isOffline: false)
        let files = TestModels.contents("forwarded", sizes: [10, 20])
        let source = FakeModelFileSource(files: Dictionary(uniqueKeysWithValues: files))
        let spec = TestModels.spec("forwarded", files)
        let store = ModelStore(root: root, source: source, egress: egress, availableCapacity: { _ in .max })

        _ = try await store.install(spec) { _, _ in }
        let admissions = source.admissions
        #expect(admissions.count == files.count)
        for (policy, permit) in admissions {
            #expect(policy === egress)
            #expect(policy.admits(permit))
        }
        egress.setOffline(true)
        egress.setOffline(false)
        for (policy, permit) in admissions { #expect(!policy.admits(permit)) }
    }

    @MainActor @Test func savedOfflineBlocksLegacyInstallBeforeTheSourceRuns() async throws {
        let name = "halo-egress-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(true, forKey: "network.offline")
        let settings = ModelEgressSettings(defaults: defaults)
        let source = FakeModelFileSource(files: ["weights.bin": Data()])
        let root = FileManager.default.temporaryDirectory.appending(path: name)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ModelStore(root: root, source: source, egress: settings.policy, availableCapacity: { _ in .max })
        let spec = ModelSpec(
            id: "test-model", repo: "test/model", revision: String(repeating: "a", count: 40),
            files: [ModelFile(path: "weights.bin", size: 1, sha256: String(repeating: "0", count: 64))],
            license: "test", attribution: "test")
        let coordinator = ResourceCoordinator(store: store, models: [spec], defaults: defaults)
        let attempt = coordinator.install(spec.id)
        #expect(attempt == nil)
        await attempt?.value
        #expect(source.requests.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: root.path))
        #expect(coordinator.readiness[spec.id] == .failed(.offline))

        settings.setOffline(false)
        #expect(coordinator.readiness[spec.id] == .missing)
        #expect(source.requests.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }

    @MainActor @Test func offlineInstallPreservesAnExistingIntegrityFailure() async throws {
        let name = "halo-egress-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let root = FileManager.default.temporaryDirectory.appending(path: name)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = TestModels.contents("corrupt", sizes: [10])
        let spec = TestModels.spec("corrupt", files)
        let file = try #require(spec.files.first)
        let directory = ModelStoreLocation.installDirectory(for: spec, root: root)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data().write(to: directory.appending(path: file.path))
        let settings = ModelEgressSettings(defaults: defaults)
        let source = FakeModelFileSource(files: Dictionary(uniqueKeysWithValues: files))
        let store = ModelStore(root: root, source: source, egress: settings.policy, availableCapacity: { _ in .max })
        let coordinator = ResourceCoordinator(store: store, models: [spec], defaults: defaults)
        await coordinator.refresh()
        guard case .failed(.integrity) = coordinator.readiness[spec.id] else {
            Issue.record("Expected the real verifier to detect the corrupt fixture")
            return
        }
        let integrityFailure = coordinator.readiness[spec.id]

        settings.setOffline(true)
        #expect(coordinator.install(spec.id) == nil)
        #expect(coordinator.readiness[spec.id] == integrityFailure)
        settings.setOffline(false)
        #expect(coordinator.readiness[spec.id] == integrityFailure)
        #expect(source.requests.isEmpty)

        let retry = try #require(coordinator.install(spec.id))
        await retry.value
        #expect(coordinator.readiness[spec.id] == .ready(directory))
        #expect(source.requestedPaths == [file.path])
    }

    @MainActor @Test func savedOfflineRefusesEnqueueAndLeavesARestoredEntryPaused() throws {
        let name = "halo-egress-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(true, forKey: "network.offline")
        defaults.set(Data(#"[{"id":"restored","paused":false}]"#.utf8), forKey: ResourceCoordinator.queueKey)
        let settings = ModelEgressSettings(defaults: defaults)
        let source = FakeModelFileSource(files: [:])
        let root = FileManager.default.temporaryDirectory.appending(path: name)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ModelStore(root: root, source: source, egress: settings.policy, availableCapacity: { _ in .max })
        let restored = TestModels.spec("restored", TestModels.contents("a", sizes: [1]))
        let fresh = TestModels.spec("fresh", TestModels.contents("b", sizes: [1]))
        let coordinator = ResourceCoordinator(store: store, models: [restored, fresh], defaults: defaults)
        let saved = defaults.data(forKey: ResourceCoordinator.queueKey)
        let paused = ModelReadiness.paused(completedBytes: 0, totalBytes: restored.totalBytes)
        try #require(coordinator.readiness[restored.id] == paused)

        #expect(coordinator.enqueue(fresh.id) == .offline)
        #expect(coordinator.resume(restored.id) == .offline)
        #expect(coordinator.readiness[restored.id] == paused)
        #expect(coordinator.readiness[fresh.id] == .missing)
        #expect(defaults.data(forKey: ResourceCoordinator.queueKey) == saved)
        settings.setOffline(false)
        #expect(coordinator.readiness[restored.id] == paused)
        #expect(defaults.data(forKey: ResourceCoordinator.queueKey) == saved)
        #expect(source.requests.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }

    @MainActor @Test func goingOfflineParksActiveAndWaitingDownloadsUntilExplicitResume() async throws {
        let name = "halo-egress-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let root = FileManager.default.temporaryDirectory.appending(path: name)
        defer { try? FileManager.default.removeItem(at: root) }
        let activeFiles = TestModels.contents("active", sizes: [10, 20])
        let waitingFiles = TestModels.contents("waiting", sizes: [10])
        let active = TestModels.spec("active", activeFiles)
        let waiting = TestModels.spec("waiting", waitingFiles)
        let source = FakeModelFileSource(files: Dictionary(uniqueKeysWithValues: activeFiles + waitingFiles))
        let held = active.files[1].path
        source.suspend(held)
        let settings = ModelEgressSettings(defaults: defaults)
        let store = ModelStore(root: root, source: source, egress: settings.policy, availableCapacity: { _ in .max })
        let coordinator = ResourceCoordinator(store: store, models: [active, waiting], defaults: defaults)
        try #require(coordinator.enqueue(active.id) == nil)
        try await source.waitUntilSuspended(held)
        try #require(coordinator.enqueue(waiting.id) == nil)

        settings.setOffline(true)
        let parked = try #require(defaults.data(forKey: ResourceCoordinator.queueKey))
        let entries = try JSONSerialization.jsonObject(with: parked) as? [[String: Any]]
        #expect(entries?.compactMap { $0["id"] as? String } == [active.id, waiting.id])
        #expect(entries?.compactMap { $0["paused"] as? Bool } == [true, true])
        settings.setOffline(false)
        let waitingPaused = ModelReadiness.paused(completedBytes: 0, totalBytes: waiting.totalBytes)
        let kept = active.files[0].size + active.files[1].size / 2
        let activePaused = ModelReadiness.paused(completedBytes: kept, totalBytes: active.totalBytes)
        try await waitUntil { coordinator.readiness[active.id] == activePaused }
        #expect(coordinator.readiness[waiting.id] == waitingPaused)
        #expect(source.requestedPaths == active.files.map(\.path))

        source.release(held)
        try #require(coordinator.resume(active.id) == nil)
        let install = ModelStoreLocation.installDirectory(for: active, root: root)
        try await waitUntil { coordinator.readiness[active.id] == .ready(install) }
        #expect(coordinator.readiness[waiting.id] == waitingPaused)
        #expect(source.requestedPaths == active.files.map(\.path) + [held])
    }

    @MainActor @Test func stalePermitsAreCancelledWhileNewOfflineRequestsAreRefused() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "halo-egress-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let spec = TestModels.spec("stale", TestModels.contents("stale", sizes: [10]))
        let egress = ModelEgressPolicy(isOffline: false)
        let source = FakeModelFileSource(files: [:])
        let store = ModelStore(root: root, source: source, egress: egress)
        let active = egress.permit()
        egress.setOffline(true)
        // The worker has seen the new generation before its cancellation handler has run.
        await #expect(throws: CancellationError.self) {
            try await store.install(spec, permit: active, shouldPause: { false }, onProgress: { _, _ in })
        }
        await #expect(throws: CancellationError.self) {
            try await egress.request(active) { Issue.record("Stale request dispatched") }
        }
        let denied = egress.permit()
        #expect(throws: CancellationError.self) { try egress.check(denied) }
        await #expect(throws: ModelEgressPolicy.Refusal.offline) {
            try await egress.request(denied) { Issue.record("Offline request dispatched") }
        }
        await #expect(throws: ModelStoreFailure.offline) {
            try await store.install(spec) { _, _ in }
        }
        #expect(source.requests.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }

    @MainActor @Test func goingOfflineBeforePromotionKeepsVerifiedBytesPaused() async throws {
        let name = "halo-egress-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let root = FileManager.default.temporaryDirectory.appending(path: name)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = TestModels.contents("staged", sizes: [10])
        let spec = TestModels.spec("staged", files)
        let staging = ModelStoreLocation.stagingDirectory(for: spec, root: root)
        let installed = ModelStoreLocation.installDirectory(for: spec, root: root)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        for (path, bytes) in files { try bytes.write(to: staging.appending(path: path)) }
        let source = FakeModelFileSource(files: [:])
        let settings = ModelEgressSettings(defaults: defaults)
        let (checks, checked) = AsyncStream<Void>.makeStream()
        let release = DispatchSemaphore(value: 0)
        var store = ModelStore(root: root, source: source, egress: settings.policy, availableCapacity: { _ in .max })
        store.createInstallParent = { parent in
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            checked.yield()
            guard release.wait(timeout: .now() + waitLimit(.seconds(5)) / .seconds(1)) == .success else {
                throw CocoaError(.fileReadUnknown)
            }
        }
        let coordinator = ResourceCoordinator(store: store, models: [spec], defaults: defaults)
        try #require(coordinator.enqueue(spec.id) == nil)
        let attempt = try #require(coordinator.install(spec.id))
        Task {
            await attempt.value
            checked.finish()
        }
        var checkpoints = checks.makeAsyncIterator()
        try #require(await checkpoints.next() != nil)
        settings.setOffline(true)
        settings.setOffline(false)
        release.signal()
        await attempt.value

        let paused = ModelReadiness.paused(completedBytes: spec.totalBytes, totalBytes: spec.totalBytes)
        #expect(coordinator.readiness[spec.id] == paused)
        #expect(!FileManager.default.fileExists(atPath: installed.path))
        for (path, bytes) in files { #expect(try Data(contentsOf: staging.appending(path: path)) == bytes) }
        #expect(source.requests.isEmpty)

        release.signal()  // Permit the fresh action's parent-directory preparation.
        try #require(coordinator.resume(spec.id) == nil)
        try await waitUntil { coordinator.readiness[spec.id] == .ready(installed) }
        #expect(source.requests.isEmpty)
    }

    @Test(arguments: [false, true]) func promotionNeverReplacesACompetingInstall(valid: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "halo-egress-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let files = TestModels.contents("winner", sizes: [10])
        let spec = TestModels.spec("winner", files)
        let directory = ModelStoreLocation.installDirectory(for: spec, root: root)
        let source = FakeModelFileSource(files: Dictionary(uniqueKeysWithValues: files))
        var store = ModelStore(
            root: root, source: source, egress: ModelEgressPolicy(isOffline: false), availableCapacity: { _ in .max })
        store.createInstallParent = { _ in
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if valid {
                for (path, bytes) in files { try bytes.write(to: directory.appending(path: path)) }
            }
        }
        if valid {
            #expect(try await store.install(spec) { _, _ in } == directory)
        } else {
            do {
                _ = try await store.install(spec) { _, _ in }
                Issue.record("A competing empty directory was replaced")
            } catch ModelStoreFailure.fileSystem {}
        }
        // In both cases our verified files remain in staging because the exclusive rename lost.
        let staging = ModelStoreLocation.stagingDirectory(for: spec, root: root)
        for (path, bytes) in files {
            #expect(try Data(contentsOf: staging.appending(path: path)) == bytes)
            #expect(FileManager.default.fileExists(atPath: directory.appending(path: path).path) == valid)
        }
    }

    @MainActor @Test func sharingAdmissionDoesNotDisableTheFirstQueue() async throws {
        let name = "halo-egress-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let root = FileManager.default.temporaryDirectory.appending(path: name)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = TestModels.contents("active", sizes: [20])
        let active = TestModels.spec("active", files)
        let waiting = TestModels.spec("waiting", TestModels.contents("waiting", sizes: [10]))
        let legacy = TestModels.spec("legacy", TestModels.contents("legacy", sizes: [10]))
        let source = FakeModelFileSource(files: Dictionary(uniqueKeysWithValues: files))
        let held = try #require(active.files.first?.path)
        source.suspend(held)
        defer { source.release(held) }
        let settings = ModelEgressSettings(defaults: defaults)
        let store = ModelStore(root: root, source: source, egress: settings.policy, availableCapacity: { _ in .max })
        let first = ResourceCoordinator(store: store, models: [active, waiting], defaults: defaults)
        let second = ResourceCoordinator(store: store, models: [legacy])
        try #require(first.enqueue(active.id) == nil)
        try await source.waitUntilSuspended(held)
        let running = try #require(first.install(active.id))
        try #require(first.enqueue(waiting.id) == nil)

        settings.setOffline(true)
        let waitingPaused = ModelReadiness.paused(completedBytes: 0, totalBytes: waiting.totalBytes)
        #expect(first.readiness[waiting.id] == waitingPaused)
        let parked = try #require(defaults.data(forKey: ResourceCoordinator.queueKey))
        let entries = try JSONSerialization.jsonObject(with: parked) as? [[String: Any]]
        #expect(entries?.compactMap { $0["paused"] as? Bool } == [true, true])
        #expect(second.install(legacy.id) == nil)
        #expect(second.readiness[legacy.id] == .failed(.offline))

        settings.setOffline(false)
        #expect(second.readiness[legacy.id] == .missing)
        let activePaused = ModelReadiness.paused(completedBytes: active.totalBytes / 2, totalBytes: active.totalBytes)
        try await waitUntil { first.readiness[active.id] == activePaused }
        await running.value
        #expect(first.readiness[waiting.id] == waitingPaused)
        #expect(source.requestedPaths == [held])
    }

    @MainActor private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + waitLimit(.seconds(2))
        while !condition() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(condition())
    }

    @MainActor @Test func offlineRedownloadPreservesTheInstalledRevision() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "halo-egress-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let spec = ModelRegistry.s1MiniQ4KM
        let directory = ModelStoreLocation.installDirectory(for: spec, root: root)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let source = FakeModelFileSource(files: [:])
        let store = ModelStore(
            root: root, source: source, egress: ModelEgressPolicy(isOffline: true), availableCapacity: { _ in .max })
        let suite = "halo-egress-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let coordinator = ResourceCoordinator(store: store, models: [spec], defaults: defaults)
        await coordinator.redownload(spec.id)?.value
        #expect(FileManager.default.fileExists(atPath: directory.path))
        #expect(source.requests.isEmpty)
    }

    @MainActor @Test func reopeningAdmissionDoesNotReviveAQueuedRedownload() async throws {
        let name = "halo-egress-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let root = FileManager.default.temporaryDirectory.appending(path: name)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = TestModels.contents("installed", sizes: [10])
        let spec = TestModels.spec("installed", files)
        let source = FakeModelFileSource(files: Dictionary(uniqueKeysWithValues: files))
        let settings = ModelEgressSettings(defaults: defaults)
        let store = ModelStore(root: root, source: source, egress: settings.policy, availableCapacity: { _ in .max })
        let directory = ModelStoreLocation.installDirectory(for: spec, root: root)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for (path, bytes) in files { try bytes.write(to: directory.appending(path: path)) }
        let marker = directory.appending(path: "original-copy")
        try Data([1]).write(to: marker)
        let coordinator = ResourceCoordinator(store: store, models: [spec], defaults: defaults)

        await coordinator.refresh()
        try #require(coordinator.readiness[spec.id] == .ready(directory))
        let permit = settings.policy.permit()
        let stale = try #require(coordinator.redownload(spec.id))
        // The task cannot run on the main actor until this test yields.
        settings.setOffline(true)
        settings.setOffline(false)
        await stale.value
        await #expect(throws: CancellationError.self) { try await store.remove(spec, forRedownload: permit) }

        #expect(FileManager.default.fileExists(atPath: marker.path))
        #expect(source.requests.isEmpty)

        let fresh = try #require(coordinator.redownload(spec.id))
        await fresh.value
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        #expect(source.requestedPaths == spec.files.map(\.path))
        #expect(coordinator.readiness[spec.id] == .ready(directory))

        settings.setOffline(true)
        await coordinator.remove(spec.id)
        #expect(coordinator.readiness[spec.id] == .missing)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
        #expect(source.requestedPaths == spec.files.map(\.path))
    }

    @MainActor @Test func revokingRedownloadDuringRemovalPreventsTheReplacementUntilAFreshAction() async throws {
        let name = "halo-egress-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let root = FileManager.default.temporaryDirectory.appending(path: name)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = TestModels.contents("installed", sizes: [10])
        let spec = TestModels.spec("installed", files)
        let directory = ModelStoreLocation.installDirectory(for: spec, root: root)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for (path, bytes) in files { try bytes.write(to: directory.appending(path: path)) }

        let discardReached = Mutex(false)
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let source = FakeModelFileSource(
            files: Dictionary(uniqueKeysWithValues: files),
            holdDiscard: {
                let firstDiscard = discardReached.withLock { reached in
                    if reached { return false }
                    reached = true
                    return true
                }
                if firstDiscard, release.wait(timeout: .now() + waitLimit(.seconds(5)) / .seconds(1)) != .success {
                    throw CocoaError(.fileWriteUnknown)
                }
            })
        defaults.set(true, forKey: "network.offline")
        let settings = ModelEgressSettings(defaults: defaults)
        let store = ModelStore(root: root, source: source, egress: settings.policy, availableCapacity: { _ in .max })
        let coordinator = ResourceCoordinator(store: store, models: [spec], defaults: defaults)
        #expect(settings.isOffline)
        await coordinator.verify(spec.id)
        try #require(coordinator.readiness[spec.id] == .ready(directory))
        #expect(source.requests.isEmpty)

        settings.setOffline(false)
        let revoked = try #require(coordinator.redownload(spec.id))
        // The source discards cache data after the installed files have been removed.
        try await waitUntil { discardReached.withLock { $0 } }
        #expect(source.discardedRepos == [spec.repo])
        #expect(!FileManager.default.fileExists(atPath: directory.path))
        settings.setOffline(true)
        settings.setOffline(false)
        release.signal()
        await revoked.value
        #expect(coordinator.readiness[spec.id] == .missing)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
        #expect(source.requests.isEmpty)

        let fresh = try #require(coordinator.redownload(spec.id))
        await fresh.value
        #expect(coordinator.readiness[spec.id] == .ready(directory))
        #expect(source.requestedPaths == spec.files.map(\.path))
    }

    @MainActor @Test(arguments: [false, true])
    func freshRemovalCanFollowARevokedRedownload(redownloadOnline: Bool) async throws {
        let name = "halo-egress-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let root = FileManager.default.temporaryDirectory.appending(path: name)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = TestModels.contents("staged", sizes: [20])
        let spec = TestModels.spec("staged", files)
        let file = try #require(spec.files.first)
        let (cancelled, signalCancellation) = AsyncStream<Void>.makeStream()
        let (released, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        let source = FakeModelFileSource(
            files: Dictionary(uniqueKeysWithValues: files),
            pauseCancellation: {
                signalCancellation.yield(())
                await Task.detached {
                    for await _ in released { break }
                }.value
            })
        source.suspend(file.path)
        let settings = ModelEgressSettings(defaults: defaults)
        let store = ModelStore(root: root, source: source, egress: settings.policy, availableCapacity: { _ in .max })
        let coordinator = ResourceCoordinator(store: store, models: [spec])
        let install = try #require(coordinator.install(spec.id))
        try await source.waitUntilSuspended(file.path)
        let staging = ModelStoreLocation.stagingDirectory(for: spec, root: root)
        #expect(FileManager.default.fileExists(atPath: staging.path))

        let redownload = try #require(coordinator.redownload(spec.id))
        var cancellation = cancelled.makeAsyncIterator()
        _ = await cancellation.next()
        settings.setOffline(true)
        if redownloadOnline { settings.setOffline(false) }
        // The call below joins the pending removal before this main-actor task can release the first install.
        Task { @MainActor in
            source.release(file.path)
            release.finish()
        }
        if redownloadOnline {
            await coordinator.redownload(spec.id, permit: settings.policy.permit())
        } else {
            await coordinator.remove(spec.id)
        }

        await install.value
        await redownload.value
        #expect(!FileManager.default.fileExists(atPath: staging.path))
        if redownloadOnline {
            let directory = ModelStoreLocation.installDirectory(for: spec, root: root)
            #expect(coordinator.readiness[spec.id] == .ready(directory))
            #expect(source.requestedPaths == [file.path, file.path])
            // Remove discarded the old model first. Promotion discarded its own download cache a second time.
            #expect(source.discardedRepos == [spec.repo, spec.repo])
        } else {
            #expect(coordinator.readiness[spec.id] == .missing)
            #expect(source.requestedPaths == [file.path])
        }
    }
}
