import CryptoKit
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
        let base = FileManager.default.temporaryDirectory.appending(path: "halo-model-move-" + UUID().uuidString)
        private var legacy: URL { base.appending(path: "legacy") }
        private var active: URL { base.appending(path: "active") }

        var source: URL { ModelStoreLocation.installDirectory(for: spec, root: legacy) }
        var destination: URL { ModelStoreLocation.installDirectory(for: spec, root: active) }
        var sourceStamp: URL { ModelStoreLocation.stampFile(for: spec, root: legacy) }
        var destinationStamp: URL { ModelStoreLocation.stampFile(for: spec, root: active) }
        var staging: URL { ModelStoreLocation.stagingDirectory(for: spec, root: legacy) }

        init() throws {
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

        func assertNoScratch() throws {
            let publisher = destination.deletingLastPathComponent()
            if FileManager.default.fileExists(atPath: publisher.path) {
                let leaves = try FileManager.default.contentsOfDirectory(atPath: publisher.path)
                #expect(!leaves.contains { $0.hasPrefix(".relocation-") })
            }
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
