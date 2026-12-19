import CryptoKit
import Darwin
import Foundation
import HaloCore
import Testing

@testable import HaloModels

@Suite struct ShippingModelRelocationTests {
    private struct Stop: Error {}
    private static let weights = Data([12, 34, 56, 78])
    private static let config = Data("{\"model\":\"fixture\"}".utf8)
    private static let files = ["weights.bin": weights, "nested/config.json": config]
    private static let spec = ModelSpec(
        id: "shipping-model-fixture", repo: "builtin/model", revision: String(repeating: "a", count: 40),
        files: files.sorted { $0.key < $1.key }.map { path, bytes in
            ModelFile(
                path: path, size: Int64(bytes.count),
                sha256: SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined())
        }, license: "fixture", attribution: "fixture")

    private struct Fixture {
        static let prefix = "halo-model-move-"
        let base: URL
        private var legacy: URL { base.appending(path: "legacy") }
        private var active: URL { base.appending(path: "active") }

        var source: URL { ModelStoreLocation.installDirectory(for: spec, root: legacy) }
        var destination: URL { ModelStoreLocation.installDirectory(for: spec, root: active) }
        var sourceStamp: URL { ModelStoreLocation.stampFile(for: spec, root: legacy) }
        var destinationStamp: URL { ModelStoreLocation.stampFile(for: spec, root: active) }
        var staging: URL { ModelStoreLocation.stagingDirectory(for: spec, root: legacy) }

        init(base: URL = FileManager.default.temporaryDirectory.appending(path: prefix + UUID().uuidString)) throws {
            self.base = base
            for root in [legacy, active] {
                try FileManager.default.createDirectory(
                    at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            }
        }

        func seed(_ root: URL, _ files: [String: Data] = ShippingModelRelocationTests.files) throws {
            for (name, bytes) in files {
                let file = root.appending(path: name)
                try FileManager.default.createDirectory(
                    at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try bytes.write(to: file)
            }
        }

        func seedLegacyStamp() throws -> Data {
            try VerifiedStamp.capture(spec: spec, directory: source, hashedAt: Date(timeIntervalSince1970: 1))
                .write(to: sourceStamp)
            return try Data(contentsOf: sourceStamp)
        }

        func copy(_ checkpoint: (ShippingModelRelocation.Checkpoint) throws -> Void = { _ in }) throws -> URL? {
            try ShippingModelRelocation.copyInstalled(spec, from: legacy, to: active, checkpoint: checkpoint)
        }

        func assertNoPublishedInstall() {
            #expect(!FileManager.default.fileExists(atPath: destination.path))
            #expect(!FileManager.default.fileExists(atPath: destinationStamp.path))
        }

        var publisher: URL { destination.deletingLastPathComponent() }

        func scratchDirectories() throws -> [URL] {
            guard FileManager.default.fileExists(atPath: publisher.path) else { return [] }
            return try FileManager.default.contentsOfDirectory(at: publisher, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasPrefix(".relocation-") }
        }

        func assertNoScratch() throws {
            #expect(try scratchDirectories().isEmpty)
        }

        func remove() { try? FileManager.default.removeItem(at: base) }
    }

    @Test func copiesPinnedModelWithFreshStampAndPreservesLegacyCache() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.seed(fixture.source, Self.files.merging(["unlisted.txt": Data([1])]) { first, _ in first })
        try fixture.seed(fixture.staging, ["partial.bin": Data([2])])
        let sourceStampBytes = try fixture.seedLegacyStamp()
        let legacyStamp = try #require(VerifiedStamp.read(from: fixture.sourceStamp))

        #expect(try fixture.copy() == fixture.destination)
        #expect(try Data(contentsOf: fixture.sourceStamp) == sourceStampBytes)
        let stamp = try #require(VerifiedStamp.read(from: fixture.destinationStamp))
        #expect(stamp.matches(spec: Self.spec, directory: fixture.destination))
        #expect(!legacyStamp.matches(spec: Self.spec, directory: fixture.destination))
        #expect(stamp.hashedAt > legacyStamp.hashedAt)
        #expect(
            try fixture.destination.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        for (name, bytes) in Self.files {
            #expect(try Data(contentsOf: fixture.source.appending(path: name)) == bytes)
            #expect(try Data(contentsOf: fixture.destination.appending(path: name)) == bytes)
        }
        #expect(try Data(contentsOf: fixture.source.appending(path: "unlisted.txt")) == Data([1]))
        #expect(!FileManager.default.fileExists(atPath: fixture.destination.appending(path: "unlisted.txt").path))
        #expect(try Data(contentsOf: fixture.staging.appending(path: "partial.bin")) == Data([2]))
        try fixture.assertNoScratch()
    }

    @Test func rejectsCorruptBytesEvenWithMatchingLegacyStamp() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let corrupt = Data([0, 34, 56, 78])
        try fixture.seed(fixture.source, ["weights.bin": corrupt, "nested/config.json": Self.config])
        let sourceStamp = try fixture.seedLegacyStamp()
        #expect(
            VerifiedStamp.read(from: fixture.sourceStamp)?.matches(spec: Self.spec, directory: fixture.source) == true)

        #expect(throws: ModelIntegrityError.checksumMismatch(path: "weights.bin")) { try fixture.copy() }
        fixture.assertNoPublishedInstall()
        #expect(try Data(contentsOf: fixture.source.appending(path: "weights.bin")) == corrupt)
        #expect(try Data(contentsOf: fixture.sourceStamp) == sourceStamp)
        try fixture.assertNoScratch()
    }

    @Test func preservesPartialStagingAndRefusesIncompleteInstall() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.seed(fixture.staging, ["weights.bin": Self.weights])
        #expect(try fixture.copy() == nil)
        fixture.assertNoPublishedInstall()

        try fixture.seed(fixture.source, ["weights.bin": Self.weights])
        #expect(throws: ModelIntegrityError.missingFile(path: "nested/config.json")) { try fixture.copy() }
        fixture.assertNoPublishedInstall()
        #expect(try Data(contentsOf: fixture.staging.appending(path: "weights.bin")) == Self.weights)
        #expect(try Data(contentsOf: fixture.source.appending(path: "weights.bin")) == Self.weights)
        try fixture.assertNoScratch()
    }

    @Test func interruptionBeforePublicationCleansScratchAndCanRetry() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.seed(fixture.source)
        #expect(throws: Stop.self) {
            try fixture.copy { checkpoint in if checkpoint == .verified { throw Stop() } }
        }
        fixture.assertNoPublishedInstall()
        try fixture.assertNoScratch()
        #expect(try fixture.copy() == fixture.destination)
        #expect(try Data(contentsOf: fixture.source.appending(path: "weights.bin")) == Self.weights)
    }

    @Test func interruptedStampPublicationRetriesVerifiedExistingBytes() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.seed(fixture.source)
        #expect(throws: Stop.self) {
            try fixture.copy { checkpoint in if checkpoint == .published { throw Stop() } }
        }
        #expect(FileManager.default.fileExists(atPath: fixture.destination.path))
        #expect(!FileManager.default.fileExists(atPath: fixture.destinationStamp.path))
        let destinationFile = fixture.destination.appending(path: "weights.bin")
        let before =
            try FileManager.default.attributesOfItem(atPath: destinationFile.path)[.systemFileNumber] as? UInt64

        #expect(try fixture.copy() == fixture.destination)
        let after = try FileManager.default.attributesOfItem(atPath: destinationFile.path)[.systemFileNumber] as? UInt64
        #expect(before != nil && before == after)
        #expect(
            VerifiedStamp.read(from: fixture.destinationStamp)?.matches(spec: Self.spec, directory: fixture.destination)
                == true)
        try fixture.assertNoScratch()
    }

    @Test(.enabled(if: SwiftPMRunner.isActive, "kills a SwiftPM test child; make release-fixtures SUITE=models"))
    func retiresAnIncompleteStageAfterProcessDeath() throws {
        if ProcessInfo.processInfo.environment["HALO_TEST_MODEL_RELOCATION_CHILD"] == "1" {
            try runChildCopy()
            return
        }
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.seed(fixture.source)
        try fixture.seed(fixture.staging, ["partial.bin": Data([2])])
        let sourceStamp = try fixture.seedLegacyStamp()
        try killCopy(fixture, at: .copiedFile)
        let stages = try fixture.scratchDirectories()
        try #require(stages.count == 1)
        let abandoned = stages[0]
        let payload = abandoned.appending(path: "payload")
        let copied = payload.appending(path: "nested/config.json")
        #expect(try Data(contentsOf: copied) == Self.config)
        #expect(!FileManager.default.fileExists(atPath: payload.appending(path: "weights.bin").path))
        fixture.assertNoPublishedInstall()

        let partial = try FileHandle(forWritingTo: copied)
        try partial.truncate(atOffset: 1)
        try partial.close()
        #expect(try fixture.copy() == fixture.destination)
        #expect(!FileManager.default.fileExists(atPath: abandoned.path))
        try fixture.assertNoScratch()
        #expect(try Data(contentsOf: fixture.destination.appending(path: "nested/config.json")) == Self.config)
        #expect(try Data(contentsOf: fixture.source.appending(path: "nested/config.json")) == Self.config)
        #expect(try Data(contentsOf: fixture.sourceStamp) == sourceStamp)
        #expect(try Data(contentsOf: fixture.staging.appending(path: "partial.bin")) == Data([2]))
        #expect(
            VerifiedStamp.read(from: fixture.destinationStamp)?.matches(spec: Self.spec, directory: fixture.destination)
                == true)
    }

    @Test(.enabled(if: SwiftPMRunner.isActive, "kills a SwiftPM test child; make release-fixtures SUITE=models"))
    func preservesAClaimedStageHeldByAnotherProcess() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.seed(fixture.source)
        var abandoned: URL?
        try killCopy(fixture, at: .copiedFile) {
            let stages = try fixture.scratchDirectories()
            try #require(stages.count == 1)
            let busy = stages[0]
            let copied = busy.appending(path: "payload/nested/config.json")
            #expect(try fixture.copy() == fixture.destination)
            #expect(try Data(contentsOf: copied) == Self.config)
            abandoned = busy
        }
        let busy = try #require(abandoned)
        #expect(FileManager.default.fileExists(atPath: busy.path))
        let before = try fileIdentity(fixture.destination)
        #expect(try fixture.copy() == fixture.destination)
        #expect(try fileIdentity(fixture.destination) == before)
        try fixture.assertNoScratch()
    }

    @Test(.enabled(if: SwiftPMRunner.isActive, "kills a SwiftPM test child; make release-fixtures SUITE=models"))
    func preservesUnclaimedMismatchedAndLinkedStages() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.seed(fixture.source)
        try killCopy(fixture, at: .copiedFile)
        let abandoned = try #require(try fixture.scratchDirectories().first)
        let manager = FileManager.default
        func unusedStage() -> URL { fixture.publisher.appending(path: ".relocation-" + UUID().uuidString.lowercased()) }

        let mismatched = unusedStage()
        try manager.moveItem(at: abandoned, to: mismatched)
        try manager.copyItem(at: mismatched, to: abandoned)
        let claim = "io.github.camkeith.halo.model-relocation-v1"
        try #require(getxattr(abandoned.path, claim, nil, 0, 0, XATTR_NOFOLLOW) > 0)
        #expect(try fileIdentity(abandoned) != fileIdentity(mismatched))
        let unclaimed = unusedStage()
        try fixture.seed(unclaimed, ["sentinel": Data([5])])
        let foreign = fixture.base.appending(path: "foreign")
        try fixture.seed(foreign, ["sentinel": Data([6])])
        let linked = unusedStage()
        try manager.createSymbolicLink(at: linked, withDestinationURL: foreign)
        #expect(try fixture.copy() == fixture.destination)
        #expect(try Data(contentsOf: mismatched.appending(path: "payload/nested/config.json")) == Self.config)
        #expect(try Data(contentsOf: abandoned.appending(path: "payload/nested/config.json")) == Self.config)
        #expect(try Data(contentsOf: unclaimed.appending(path: "sentinel")) == Data([5]))
        #expect(try manager.destinationOfSymbolicLink(atPath: linked.path) == foreign.path)
        #expect(try Data(contentsOf: foreign.appending(path: "sentinel")) == Data([6]))
        #expect(try fixture.scratchDirectories().count == 4)
    }

    @Test(.enabled(if: SwiftPMRunner.isActive, "kills a SwiftPM test child; make release-fixtures SUITE=models"))
    func preservesAClaimedStageWithAnUnsafePayload() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.seed(fixture.source)
        try killCopy(fixture, at: .copiedFile)
        let abandoned = try #require(try fixture.scratchDirectories().first)
        let manager = FileManager.default
        let foreign = fixture.base.appending(path: "foreign")
        try fixture.seed(foreign, ["sentinel": Data([8])])
        let sentinel = foreign.appending(path: "sentinel")
        let linked = abandoned.appending(path: "payload/weights.bin")
        try manager.createSymbolicLink(at: linked, withDestinationURL: sentinel)
        #expect(try fixture.copy() == fixture.destination)
        #expect(try Data(contentsOf: abandoned.appending(path: "payload/nested/config.json")) == Self.config)
        #expect(try manager.destinationOfSymbolicLink(atPath: linked.path) == sentinel.path)
        #expect(try Data(contentsOf: sentinel) == Data([8]))
        #expect(try fixture.scratchDirectories().count == 1)
    }

    @Test(.enabled(if: SwiftPMRunner.isActive, "kills a SwiftPM test child; make release-fixtures SUITE=models"))
    func retiresAnEmptyStageAfterThePublisherDies() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.seed(fixture.source)
        try killCopy(fixture, at: .published)
        let abandoned = try #require(try fixture.scratchDirectories().first)
        #expect(try FileManager.default.contentsOfDirectory(atPath: abandoned.path).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fixture.destinationStamp.path))
        let before = try fileIdentity(fixture.destination)
        try FileManager.default.moveItem(at: fixture.source, to: fixture.base.appending(path: "retained-source"))
        #expect(try fixture.copy() == fixture.destination)
        #expect(try fileIdentity(fixture.destination) == before)
        #expect(try Data(contentsOf: fixture.destination.appending(path: "weights.bin")) == Self.weights)
        #expect(
            VerifiedStamp.read(from: fixture.destinationStamp)?.matches(spec: Self.spec, directory: fixture.destination)
                == true)
        try fixture.assertNoScratch()
    }

    private static let copyCheckpoint = "model-copy-checkpoint"

    private enum CopyPhase: String, Codable {
        case copiedFile, published

        var checkpoint: ShippingModelRelocation.Checkpoint {
            switch self {
            case .copiedFile: .copiedFile
            case .published: .published
            }
        }
    }

    private struct ChildInput: Codable {
        let base: URL
        let parent: pid_t
        let child: pid_t
        let phase: CopyPhase
    }

    private func runChildCopy() throws {
        let input = try JSONDecoder().decode(ChildInput.self, from: FileHandle.standardInput.readDataToEndOfFile())
        let label = input.base.lastPathComponent
        let temporary = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL.path
        guard input.parent == getppid(), input.child == getpid(), label.hasPrefix(Fixture.prefix),
            UUID(uuidString: String(label.dropFirst(Fixture.prefix.count))) != nil,
            input.base.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path == temporary
        else { throw Stop() }
        let fixture = try Fixture(base: input.base)
        _ = try fixture.copy { step in
            guard step == input.phase.checkpoint else { return }
            try Data(String(getpid()).utf8).write(
                to: input.base.appending(path: Self.copyCheckpoint), options: .withoutOverwriting)
            // The parent kills this fixture-only process at the acknowledged boundary.
            while true { _ = pause() }
        }
        throw Stop()
    }

    private func killCopy(_ fixture: Fixture, at phase: CopyPhase, whenPaused: () throws -> Void = {}) throws {
        let marker = fixture.base.appending(path: Self.copyCheckpoint)
        let arguments = ProcessInfo.processInfo.arguments
        let flag = try #require(arguments.firstIndex(of: "--test-bundle-path"))
        let bundle = arguments[flag + 1]
        let process = Process()
        process.executableURL = URL(filePath: arguments[0])
        process.arguments = [
            "--test-bundle-path", bundle, "--filter", "retiresAnIncompleteStageAfterProcessDeath",
            bundle, "--testing-library", "swift-testing",
        ]
        var environment = ProcessInfo.processInfo.environment
        environment["HALO_TEST_MODEL_RELOCATION_CHILD"] = "1"
        process.environment = environment
        let pipe = Pipe()
        process.standardInput = pipe
        try process.run()
        defer {
            if process.isRunning { _ = kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
        }
        let input = ChildInput(base: fixture.base, parent: getpid(), child: process.processIdentifier, phase: phase)
        try pipe.fileHandleForWriting.write(contentsOf: JSONEncoder().encode(input))
        try pipe.fileHandleForWriting.close()
        let deadline = ContinuousClock.now.advanced(by: waitLimit(.seconds(10)))
        while process.isRunning, ContinuousClock.now < deadline,
            !FileManager.default.fileExists(atPath: marker.path)
        {
            Thread.sleep(forTimeInterval: 0.01)
        }
        let acknowledged = try #require(Int32(try String(contentsOf: marker, encoding: .utf8)))
        try #require(process.isRunning && acknowledged == process.processIdentifier && acknowledged != getpid())
        try whenPaused()
        try #require(kill(acknowledged, SIGKILL) == 0)
        process.waitUntilExit()
        try #require(process.terminationReason == .uncaughtSignal && process.terminationStatus == SIGKILL)
    }

    private func fileIdentity(_ path: URL) throws -> ino_t {
        var info = stat()
        guard lstat(path.path, &info) == 0 else { throw Stop() }
        return info.st_ino
    }

    @Test func competingInstallIsNeverReplacedAndRemainsUnchangedOnRetry() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.seed(fixture.source)
        let foreign = Data([87, 65, 43, 21])
        let fault = ModelIntegrityError.checksumMismatch(path: "weights.bin")
        #expect(throws: fault) {
            try fixture.copy { checkpoint in
                if checkpoint == .verified {
                    try fixture.seed(fixture.destination, ["weights.bin": foreign, "nested/config.json": Self.config])
                }
            }
        }
        #expect(throws: fault) { try fixture.copy() }
        #expect(try Data(contentsOf: fixture.destination.appending(path: "weights.bin")) == foreign)
        #expect(!FileManager.default.fileExists(atPath: fixture.destinationStamp.path))
        #expect(try Data(contentsOf: fixture.source.appending(path: "weights.bin")) == Self.weights)
        try fixture.assertNoScratch()
    }

    @Test func refusesLinkedLegacyLeafWithoutTouchingTarget() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.seed(fixture.source, ["nested/config.json": Self.config])
        try fixture.seed(fixture.base, ["outside.bin": Self.weights])
        let outside = fixture.base.appending(path: "outside.bin")
        let linked = fixture.source.appending(path: "weights.bin")
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: outside)

        #expect(throws: ModelIntegrityError.notRegularFile(path: "weights.bin")) { try fixture.copy() }
        fixture.assertNoPublishedInstall()
        #expect(try Data(contentsOf: outside) == Self.weights)
        #expect(try linked.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true)
        try fixture.assertNoScratch()
    }

    @Test func refusesAnExistingHardlinkedDestinationWithoutRefreshingItsStamp() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.seed(fixture.source)
        try fixture.seed(fixture.destination, ["nested/config.json": Self.config])
        let sourceFile = fixture.source.appending(path: "weights.bin")
        let linked = fixture.destination.appending(path: "weights.bin")
        let manager = FileManager.default
        try manager.linkItem(at: sourceFile, to: linked)
        try #require(try manager.attributesOfItem(atPath: linked.path)[.referenceCount] as? Int == 2)
        try VerifiedStamp.capture(
            spec: Self.spec, directory: fixture.destination, hashedAt: Date(timeIntervalSince1970: 1)
        )
        .write(to: fixture.destinationStamp)
        let stamp = try Data(contentsOf: fixture.destinationStamp)

        #expect(throws: ModelIntegrityError.notRegularFile(path: "weights.bin")) { try fixture.copy() }
        #expect(try Data(contentsOf: fixture.destinationStamp) == stamp)
        #expect(try Data(contentsOf: linked) == Self.weights)
        #expect(try Data(contentsOf: sourceFile) == Self.weights)
        #expect(try manager.attributesOfItem(atPath: linked.path)[.referenceCount] as? Int == 2)
        try fixture.assertNoScratch()
    }

    @Test func refusesIdenticalAndNestedRootsIncludingFilesystemAliases() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.seed(fixture.source)
        let manager = FileManager.default
        for (name, alias) in [("legacy", "LEGACY"), ("caf\u{00E9}", "cafe\u{0301}")] {
            let sourceRoot = fixture.base.appending(path: name, directoryHint: .isDirectory)
            let nested = sourceRoot.appending(path: "nested-root", directoryHint: .isDirectory)
            try manager.createDirectory(at: nested, withIntermediateDirectories: true)
            let alternate = fixture.base.appending(path: alias, directoryHint: .isDirectory)
            var roots = [sourceRoot]
            if manager.fileExists(atPath: alternate.path) { roots.append(alternate) }

            for root in roots {
                for (source, destination) in [(sourceRoot, root), (root, nested), (nested, root)] {
                    #expect(throws: POSIXError(.EINVAL)) {
                        try ShippingModelRelocation.copyInstalled(Self.spec, from: source, to: destination)
                    }
                }
            }
            #expect(try manager.contentsOfDirectory(atPath: nested.path).isEmpty)
        }
        #expect(!manager.fileExists(atPath: fixture.sourceStamp.path))
    }
}

/// Process-death fixtures relaunch the SwiftPM test runner with `--test-bundle-path`. The Xcode-hosted run has no such
/// runner, so those cases run under `swift test`, where `make release-fixtures SUITE=models` requires them to pass.
private enum SwiftPMRunner {
    static let isActive = ProcessInfo.processInfo.arguments.contains("--test-bundle-path")
}
