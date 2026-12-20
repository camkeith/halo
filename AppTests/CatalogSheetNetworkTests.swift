import AppKit
import Foundation
import HaloCore
import HaloModels
import HaloUI
import SwiftUI
import Synchronization
import Testing

@testable import Halo

/// A file source that counts requests and never answers one, so no byte leaves the test.
final class CountingFileSource: ModelFileSource {
    let requests = Mutex(0)

    var count: Int { requests.withLock { $0 } }

    func download(
        repo: String, revision: String, path: String, to destination: URL, progress: Progress,
        egress: ModelEgressPolicy, permit: ModelEgressPolicy.Permit
    ) async throws {
        try egress.check(permit)
        requests.withLock { $0 += 1 }
        throw URLError(.notConnectedToInternet)
    }

    func discardPartialData(repo: String) throws {}
}

/// A service that is never reached: opening the sheet must not launch `HaloLLM.xpc` either.
final class UnusedService: LanguageModelService {
    var hasLiveConnection: Bool { false }
    func status() async throws -> LLMServiceStatus { throw LLMServiceError.cancelled }
    func activate(_ activation: ActivateRequest) async throws -> SwitchOutcome { .refused(.cancelled) }
    func quickCheck(_ spec: ModelSpec) async throws -> QuickCheckResult { throw LLMServiceError.cancelled }
    func speedCheck(_ spec: ModelSpec) async throws -> SpeedMeasurement { throw LLMServiceError.cancelled }
    func setGuard(held: Bool) async {}
}

/// See All lists every catalog entry and makes no network request until Download (add-llm-service D16).
@MainActor @Suite struct CatalogSheetNetworkTests {
    @Test func openingTheCatalogListRequestsNothingUntilDownload() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("catalog-sheet-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let source = CountingFileSource()
        let suite = "io.github.camkeith.halo.tests.catalog-sheet"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ModelStore(
            root: root, source: source, egress: ModelEgressSettings(defaults: defaults).policy,
            availableCapacity: { _ in 1_000_000_000_000 })
        let resources = ResourceCoordinator(store: store, models: [], defaults: defaults)
        let llm = LanguageModelCoordinator(client: UnusedService(), installs: resources, defaults: defaults)

        var facts = LanguageModelFacts.live(llm, resources: resources)
        facts.offerEnabled = true
        let state = LanguageModelsViewState.make(facts.input)
        let ids = state.catalogRows.map(\.id)
        let downloadable = state.catalogRows.allSatisfy(\.canDownload)
        #expect(ids == ModelRegistry.languageModels.map(\.id))
        #expect(downloadable)

        let sheet = CatalogListView(
            rows: state.catalogRows, labLine: nil,
            download: { LanguageModelActions.perform(.download, $0, llm: llm, resources: resources) }, done: {})
        let host = NSHostingView(rootView: sheet)
        host.frame = NSRect(origin: .zero, size: CatalogListView.size)
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try await Task.sleep(for: .milliseconds(200))
        #expect(source.count == 0)

        LanguageModelActions.perform(.download, ModelRegistry.qwen35_4B.id, llm: llm, resources: resources)
        let deadline = ContinuousClock.now + waitLimit(.seconds(5))
        while source.count == 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(source.count > 0)
    }
}
