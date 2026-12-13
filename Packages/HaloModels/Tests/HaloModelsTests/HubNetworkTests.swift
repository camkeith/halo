import Foundation
import HaloCore
import Testing

@testable import HaloModels

/// Opt-in (`HALO_NETWORK_TESTS=1`): a real install of one 507-byte file through `HubModelFileSource` into a
/// temporary root (add-model-store design.md D12). Never run by `make test` or CI.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["HALO_NETWORK_TESTS"] == "1"))
struct HubNetworkTests {
    private static let notice = ModelSpec(
        id: "s1-mini-notice",
        repo: "superwhisper/s1-mini-GGUF",
        revision: "34add00a48a2e5d24e5a4ee5405a99620a3a240c",
        files: [
            ModelFile(
                path: "NOTICE", size: 507, sha256: "6eb1e98a0d0046dd1b71da19d3b64ebccc12622e7d62e5efcad10298b4d66292")
        ],
        license: "Apache-2.0 with an additional naming term",
        attribution: "S1-mini by Superwhisper"
    )

    @Test func installsOneFileFromTheHub() async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appending(path: "halo-hub-network-\(UUID().uuidString)")
        defer { try? manager.removeItem(at: root) }
        let store = ModelStore(
            root: root, source: HubModelFileSource(root: root), egress: ModelEgressPolicy(isOffline: false))

        let directory = try await store.install(Self.notice) { _, _ in }

        #expect(throws: Never.self) { try ModelVerifier.verify(Self.notice, in: directory) }
        let hub = ModelStoreLocation.hubCacheDirectory(root: root)
        #expect(!manager.fileExists(atPath: hub.appending(path: "models--superwhisper--s1-mini-GGUF").path))
    }
}
