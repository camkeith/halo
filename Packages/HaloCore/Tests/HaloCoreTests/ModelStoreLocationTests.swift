import Foundation
import HaloCore
import Testing

@Suite struct ModelStoreLocationTests {
    private let ultra = ModelRegistry.parakeetUltra
    private let ultraDirectory = "FluidInference/parakeet-ultra-coreml@95eaa59a39d4394f047a4dc5cce480388a60d1b6"

    @Test func defaultRootIsTheInterimApplicationSupportFolder() {
        #expect(
            ModelStoreLocation.defaultRoot().path.hasSuffix(
                "Library/Application Support/io.github.camkeith.halo/Models"))
    }

    @Test func pathsUnderAGivenRoot() {
        let root = URL(filePath: "/tmp/r", directoryHint: .isDirectory)
        #expect(ModelStoreLocation.installDirectory(for: ultra, root: root).path == "/tmp/r/\(ultraDirectory)")
        #expect(ModelStoreLocation.stagingDirectory(for: ultra, root: root).path == "/tmp/r/.staging/\(ultraDirectory)")
        #expect(ModelStoreLocation.hubCacheDirectory(root: root).path == "/tmp/r/.hub")
    }

    @Test func noFunctionCreatesADirectory() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appending(path: "halo-location-\(UUID().uuidString)")
        defer { try? manager.removeItem(at: root) }
        let defaultRootExisted = manager.fileExists(atPath: ModelStoreLocation.defaultRoot().path)

        let urls = [
            ModelStoreLocation.defaultRoot(),
            ModelStoreLocation.installDirectory(for: ultra, root: root),
            ModelStoreLocation.stagingDirectory(for: ultra, root: root),
            ModelStoreLocation.hubCacheDirectory(root: root),
        ]

        #expect(!manager.fileExists(atPath: root.path))
        #expect(manager.fileExists(atPath: urls[0].path) == defaultRootExisted)
    }
}
