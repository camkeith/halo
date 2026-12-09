import CryptoKit
import Foundation
import HaloCore
import Synchronization
import Testing

@testable import HaloLLMEngine

/// The service's stamp check before every load (add-llm-service D6 step 7, D11, task 6.4), in a temporary store.
@Suite(.timeLimit(.minutes(1))) final class ServiceVerifierTests {
    let root: URL
    let hashed = Recorder<Int64>()

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "ServiceVerifierTests-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    var verifier: ServiceVerifier {
        let hashed = hashed
        return ServiceVerifier(
            root: root,
            hash: { spec, directory, shouldPause throws(ModelIntegrityError) in
                hashed.append(spec.totalBytes)
                try ModelVerifier.verify(spec, in: directory, shouldPause: shouldPause)
            })
    }

    /// Installs a one-file model with `bytes` and writes its stamp, as the app does after a full verification.
    func install(_ name: String, bytes: Data) throws -> ModelSpec {
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let spec = ModelSpec(
            id: "test/\(name)", repo: "test/\(name)", revision: String(repeating: "b", count: 40),
            files: [ModelFile(path: "model.safetensors", size: Int64(bytes.count), sha256: digest)],
            license: "Apache-2.0", attribution: "test")
        let directory = ModelStoreLocation.installDirectory(for: spec, root: root)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try bytes.write(to: directory.appending(path: "model.safetensors"))
        try VerifiedStamp.capture(spec: spec, directory: directory)
            .write(to: ModelStoreLocation.stampFile(for: spec, root: root))
        return spec
    }

    func touch(_ spec: ModelSpec) throws {
        let file = ModelStoreLocation.installDirectory(for: spec, root: root).appending(path: "model.safetensors")
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: 60)], ofItemAtPath: file.path(percentEncoded: false))
    }

    func flipFirstByte(_ spec: ModelSpec) throws {
        let file = ModelStoreLocation.installDirectory(for: spec, root: root).appending(path: "model.safetensors")
        var data = try Data(contentsOf: file)
        data[0] ^= 0xFF
        try data.write(to: file)
    }

    @Test func aMatchingStampLoadsWithoutHashing() async throws {
        let spec = try install("a", bytes: Data(repeating: 7, count: 4_096))
        let directory = try await verifier.verifiedDirectory(for: spec)
        #expect(directory == ModelStoreLocation.installDirectory(for: spec, root: root))
        #expect(hashed.all.reduce(0, +) == 0)
    }

    @Test func aTouchedFileWithTheRightBytesIsHashedThenLoads() async throws {
        let spec = try install("a", bytes: Data(repeating: 7, count: 4_096))
        try touch(spec)
        _ = try await verifier.verifiedDirectory(for: spec)
        #expect(hashed.all.reduce(0, +) == 4_096)
    }

    @Test func aFlippedByteIsRefusedAndAFailedSwitchKeepsThePreviousModel() async throws {
        let good = try install("good", bytes: Data(repeating: 1, count: 2_048))
        let bad = try install("bad", bytes: Data(repeating: 2, count: 2_048))
        try flipFirstByte(bad)
        try touch(bad)
        await #expect(throws: LLMServiceError.integrity("model.safetensors")) {
            try await self.verifier.verifiedDirectory(for: bad)
        }

        let h = try await Harness(verifier: verifier)
        #expect(await h.manager.activate(ActivateRequest(spec: good, loadNow: true)) != .selected)
        let outcome = await h.manager.activate(ActivateRequest(spec: bad, loadNow: true))
        #expect(outcome == .refused(.integrity("model.safetensors")))
        #expect(await h.residency() == [good.id: .main])
        #expect(h.loader.loads.withLock { $0 } == [good.id, good.id])
    }
}
