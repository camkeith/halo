import Foundation
import Testing

@testable import Halo
@testable import HaloCore
@testable import HaloData

@Suite @MainActor struct DistributionLaunchTests {
    enum Denial: CaseIterable {
        case lockedKeys, missingReceipt
    }

    @Test func liveShippingProviderRemainsUnavailable() async {
        #expect(!(await AppLaunch.runShipping()))
    }

    @Test func startsWithAnOpenCommittedWriter() async throws {
        let support = Self.temporarySupport()
        defer { try? FileManager.default.removeItem(at: support) }
        let fixture = try await Self.makeCommittedLibrary(in: support)
        let policy = try #require(PeerSigningPolicy(teamIdentifier: "ABCD123456"))
        let modelRoot = support.appending(path: "Models", directoryHint: .isDirectory)
        var startupCalls = 0
        var startupStore: LocalStore?
        var newNote: String?

        let didStart = await AppLaunch.runShipping(
            composition: .init(
                privateContainer: { fixture.destination },
                modelRoot: { modelRoot },
                openCommittedStore: { try await fixture.open(in: $0) },
                start: { startup in
                    startupCalls += 1
                    startupStore = startup.store
                    #expect(startup.store.storageDirectory.path == fixture.library.path)
                    #expect(startup.modelRoot == modelRoot)
                    #expect(startup.peerPolicy.appRequirement == policy.appRequirement)
                    #expect(throws: POSIXError(.EWOULDBLOCK)) { _ = try ShippingLibraryLease.open(at: fixture.library) }
                    do {
                        #expect(try await startup.store.noteBody(id: fixture.noteID) == "Preserved note")
                        newNote = try await startup.store.insertNote(
                            title: "Startup write", body: "Written with the admitted lease", createdAt: .now)
                    } catch {
                        Issue.record(error)
                    }
                }),
            resolvePeerPolicy: { policy })

        #expect(didStart)
        #expect(startupCalls == 1)
        let store = try #require(startupStore)
        await store.close()
        _ = try ShippingLibraryLease.open(at: fixture.library)
        let note = try #require(newNote)
        let reopened = try await fixture.open(in: fixture.destination)
        let savedBody = try? await reopened.noteBody(id: note)
        await reopened.close()
        #expect(savedBody == "Written with the admitted lease")
    }

    @Test(arguments: Denial.allCases) func deniesStartupWithoutCommittedWriter(denial: Denial) async throws {
        let support = Self.temporarySupport()
        defer { try? FileManager.default.removeItem(at: support) }
        let fixture = try await Self.makeCommittedLibrary(in: support)
        let policy = try #require(PeerSigningPolicy(teamIdentifier: "ABCD123456"))
        let receipt = fixture.destination.appending(path: ShippingActivationReceipt.name)
        let database = fixture.library.appending(path: "halo.db")
        let originalDatabase = try Data(contentsOf: database)
        let originalReceipt = try Data(contentsOf: receipt)
        let modelRoot = support.appending(path: "Models", directoryHint: .isDirectory)
        switch denial {
        case .lockedKeys: try fixture.authority.setLocked(true)
        case .missingReceipt: try FileManager.default.removeItem(at: receipt)
        }
        var openCalls = 0

        let didStart = await AppLaunch.runShipping(
            composition: .init(
                privateContainer: { fixture.destination },
                modelRoot: { modelRoot },
                openCommittedStore: { destination in
                    openCalls += 1
                    return try await fixture.open(in: destination)
                },
                start: { _ in Issue.record("Startup ran without an admitted writer") }),
            resolvePeerPolicy: { policy })

        #expect(!didStart)
        #expect(openCalls == 1)
        #expect(try Data(contentsOf: database) == originalDatabase)
        switch denial {
        case .lockedKeys: #expect(try Data(contentsOf: receipt) == originalReceipt)
        case .missingReceipt: #expect(!FileManager.default.fileExists(atPath: receipt.path))
        }
        _ = try ShippingLibraryLease.open(at: fixture.library)
    }

    private struct CommittedLibrary: Sendable {
        let destination: URL
        let library: URL
        let noteID: String
        let authority: ShippingKeyPairAuthority
        let access: ShippingKeyPairAuthority.Access

        func open(in container: URL) async throws -> LocalStore {
            try await ShippingStagingWorkspace.openCommittedStore(in: container, access: access, includesAsk: false)
        }
    }

    private static func temporarySupport() -> URL {
        FileManager.default.temporaryDirectory.appending(
            path: "halo-distribution-startup-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    private nonisolated static func makeCommittedLibrary(in support: URL) async throws -> CommittedLibrary {
        let manager = FileManager.default
        let root = StoreLocation.root(applicationSupport: support, bundleIdentifier: "io.github.camkeith.halo")
        let keys = MemoryKeyStore()
        let source = LocalStore(root: root, keys: keys)
        try await source.open()
        let note: String
        do {
            note = try await source.insertNote(title: "Fixture", body: "Preserved note", createdAt: .now)
        } catch {
            await source.close()
            throw error
        }
        await source.close()
        let pair = try ShippingKeyPairAuthority.Pair(
            database: #require(await keys.databaseKey()), audio: #require(await keys.audioKey()))
        let authority = ShippingKeyPairAuthority()
        try authority.replace { pair }
        let access = try authority.access()
        let destination = support.appending(path: "relocation-destination", directoryHint: .isDirectory)
        let workspace = destination.appending(path: "relocation-workspace", directoryHint: .isDirectory)
        for directory in [destination, workspace] {
            try manager.createDirectory(
                at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        }
        let relocation = try #require(try ShippingRelocationSource.open(in: support))
        _ = try ShippingStagingWorkspace.stage(from: relocation, in: workspace, key: pair.database)
        let database = try await ShippingStagingWorkspace.activate(
            in: destination, access: access, recoverySecret: { await keys.recoverySecret() }, source: { relocation })
        try manager.moveItem(at: root, to: support.appending(path: "retired-fixture-source"))
        return CommittedLibrary(
            destination: destination, library: database.deletingLastPathComponent(), noteID: note,
            authority: authority, access: access)
    }
}

@Suite @MainActor struct ShippingLocationTests {
    enum Denial: CaseIterable {
        case peerPolicy, privateContainer, modelRoot
    }

    @Test(arguments: Denial.allCases) func deniesStartupBeforeStoreAdmission(denial: Denial) async throws {
        let policy = try #require(PeerSigningPolicy(teamIdentifier: "ABCD123456"))
        var lookups: [Denial] = []
        let didStart = await AppLaunch.runShipping(
            composition: .init(
                privateContainer: {
                    lookups.append(.privateContainer)
                    return denial == .privateContainer ? nil : URL(filePath: "/fixture/private")
                },
                modelRoot: {
                    lookups.append(.modelRoot)
                    return nil
                },
                openCommittedStore: { _ in
                    Issue.record("Store opener ran before resolving peer policy and roots")
                    throw StoreError.invalidPath
                },
                start: { _ in Issue.record("Startup ran before resolving peer policy and roots") }),
            resolvePeerPolicy: {
                lookups.append(.peerPolicy)
                return denial == .peerPolicy ? nil : policy
            })

        #expect(!didStart)
        switch denial {
        case .peerPolicy: #expect(lookups == [.peerPolicy])
        case .privateContainer: #expect(lookups == [.peerPolicy, .privateContainer])
        case .modelRoot: #expect(lookups == [.peerPolicy, .privateContainer, .modelRoot])
        }
    }
}
