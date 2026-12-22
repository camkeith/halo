import CryptoKit
import Foundation
import HaloCore
import HaloUI
import Testing

@testable import Halo
@testable import HaloData
@testable import HaloModels

/// Search by meaning in the app (add-context-retrieval D8, D11): the index follows the model, and the library window
/// adds what the words did not find.
@Suite(.serialized) @MainActor struct SemanticLibraryTests {
    private static func space(_ store: LocalStore) async throws -> String? {
        try await store.withDatabase { try String.fetchOne($0, sql: "SELECT identity FROM semantic_space") }
    }

    /// A coordinator whose one small model is installed and checked.
    private static func installedModel(at root: URL) async throws -> (ResourceCoordinator, ModelSpec) {
        let data = Data("Fixture weights".utf8)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let spec = ModelSpec(
            id: "fixture-search", repo: "test/search", revision: String(repeating: "a", count: 40),
            files: [ModelFile(path: "weights.bin", size: Int64(data.count), sha256: hash)], license: "test",
            attribution: "test")
        let resources = ResourceCoordinator(
            store: ModelStore(root: root, source: NoModelSource(), egress: ModelEgressPolicy(isOffline: true)),
            models: [spec])
        let directory = ModelStoreLocation.installDirectory(for: spec, root: root)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: directory.appending(path: "weights.bin"))
        await resources.verify(spec.id)
        return (resources, spec)
    }

    @Test func theIndexStartsWithTheModelAndGoesWhenItIsRemoved() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let root = FileManager.default.temporaryDirectory.appending(path: "SemanticLibraryTests-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let data = Data("Fixture weights".utf8)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let spec = ModelSpec(
            id: "fixture-search", repo: "test/search", revision: String(repeating: "a", count: 40),
            files: [ModelFile(path: "weights.bin", size: Int64(data.count), sha256: hash)], license: "test",
            attribution: "test")
        let resources = ResourceCoordinator(
            store: ModelStore(root: root, source: NoModelSource(), egress: ModelEgressPolicy(isOffline: true)),
            models: [spec])
        let removal = Removal()
        let library = SemanticLibrary(
            client: LLMServiceClient.embedded(), resources: resources, isRecording: { false },
            wasRemoved: { removal.recorded }, modelID: spec.id)
        library.open(fixture.store)
        try await Task.sleep(for: .milliseconds(100))
        #expect(try await Self.space(fixture.store) == nil)
        #expect(await library.embedder.queryVector("text", within: .seconds(5)) == nil)

        let directory = ModelStoreLocation.installDirectory(for: spec, root: root)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: directory.appending(path: "weights.bin"))
        await resources.verify(spec.id)
        try await waitUntil(timeout: .seconds(30)) {
            try await Self.space(fixture.store) == SemanticSearch.space.identity
        }
        try await waitUntil(timeout: .seconds(30)) { library.status != nil }

        // Missing without a removal, as at each launch before the check, keeps the index.
        library.close()
        #expect(library.status == nil)
        let next = SemanticLibrary(
            client: LLMServiceClient.embedded(),
            resources: ResourceCoordinator(
                store: ModelStore(root: root, source: NoModelSource(), egress: ModelEgressPolicy(isOffline: true)),
                models: [spec]),
            isRecording: { false }, wasRemoved: { removal.recorded }, modelID: spec.id)
        next.open(fixture.store)
        try await Task.sleep(for: .milliseconds(100))
        #expect(try await Self.space(fixture.store) == SemanticSearch.space.identity)

        library.open(fixture.store)
        // A count still running when the index stops must not bring the status back.
        let late = (0..<20).map { _ in Task { await library.refresh() } }
        await Task.yield()
        library.close()
        for count in late { await count.value }
        #expect(library.status == nil)

        library.open(fixture.store)
        removal.recorded = true
        await resources.remove(spec.id)
        try await waitUntil(timeout: .seconds(30)) { try await Self.space(fixture.store) == nil }
        #expect(library.status == nil)
    }

    /// A disk that is full right after the download, for example.
    @Test func aFailedFirstWriteIsTriedAgainBeforeAnythingIsIndexed() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let root = FileManager.default.temporaryDirectory.appending(path: "SemanticLibraryTests-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let (resources, spec) = try await Self.installedModel(at: root)
        try await fixture.store.withWrite {
            try $0.execute(
                sql: """
                    CREATE TRIGGER full BEFORE INSERT ON semantic_space BEGIN SELECT RAISE(ABORT, 'full'); END
                    """)
        }
        let library = SemanticLibrary(
            client: LLMServiceClient.embedded(), resources: resources, isRecording: { false }, wasRemoved: { false },
            modelID: spec.id)
        defer { library.close() }
        library.open(fixture.store)
        try await Task.sleep(for: .milliseconds(500))
        #expect(library.status == nil)
        try await fixture.store.withWrite { try $0.execute(sql: "DROP TRIGGER full") }
        try await waitUntil(timeout: .seconds(30)) {
            try await Self.space(fixture.store) == SemanticSearch.space.identity
        }
        try await waitUntil(timeout: .seconds(30)) { library.status != nil }
    }

    @Test func indexingWaitsForPowerAndAnIdleMac() {
        func pause(recording: Bool = false, onPower: Bool = true, lowPower: Bool = false, idle: Bool = true)
            -> SearchIndexStatus.Pause?
        { SemanticLibrary.pause(recording: recording, onPower: onPower, lowPower: lowPower, idle: idle) }
        #expect(pause() == nil)
        #expect(pause(lowPower: true) == .lowPower)
        #expect(pause(onPower: false, lowPower: true) == .battery)
        #expect(pause(idle: false) == .inUse)
        #expect(pause(recording: true, onPower: false) == .meeting)
    }

    /// A film or a call has no input and keeps the display on (D9).
    @Test func aDisplayThatIsKeptOnMeansTheMacIsInUse() {
        #expect(IdleCheck.isIdle(secondsSinceInput: 10, displayAssertions: 0))
        #expect(!IdleCheck.isIdle(secondsSinceInput: 9.9, displayAssertions: 0))
        #expect(!IdleCheck.isIdle(secondsSinceInput: 10, displayAssertions: 1))
        #expect(!IdleCheck.isIdle(secondsSinceInput: 2 * 60 * 60, displayAssertions: 3))
        // An app that always keeps the display on does not stop the index for good.
        #expect(IdleCheck.isIdle(secondsSinceInput: 3 * 60 * 60, displayAssertions: 1))
        #expect(!IdleCheck.isIdle(secondsSinceInput: 0, displayAssertions: 0))
        #expect(IdleCheck.displayAssertions() >= 0)
    }

    @Test(arguments: [nil, .inUse, .meeting, .battery, .lowPower] as [SearchIndexStatus.Pause?])
    func theIndexLogLineHoldsCountsAndACodeOnly(pause: SearchIndexStatus.Pause?) {
        let line = SemanticLibrary.logLine(
            SearchIndexStatus(indexed: 12, total: 340, pause: pause), pause: pause, displayAssertions: 2)
        #expect(line == "semantic index indexed=12 total=340 pause=\(pause?.rawValue ?? "none") display=2")
        #expect(line.wholeMatch(of: /semantic index indexed=\d+ total=\d+ pause=[A-Za-z]+ display=\d+/) != nil)
    }

    @Test func aFailedRelatedSearchLeavesTheRestOfTheLinks() async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        let at = NotesRig.day(5, 9, 0)
        let open = try await rig.store.createNote(title: "Roof", body: "The gutter is cracked.", at: at)
        let linked = try await rig.store.createNote(title: "Linked", body: "See [[Roof]] for the gutter.", at: at)
        try await rig.store.withWrite { try $0.execute(sql: "ALTER TABLE semantic_passage RENAME TO moved") }
        let host = try await rig.open(open)
        #expect(host.inspector.links.backlinks.map(\.id) == [linked])
        #expect(host.inspector.links.related.isEmpty)
    }

    @Test func aResultLineIsProse() {
        #expect(SemanticSearch.firstLine("# Plan\n\n- [x] Book the van\nlater") == "Book the van")
        #expect(SemanticSearch.firstLine("> 1. Quoted") == "Quoted")
        #expect(SemanticSearch.firstLine("## Only a heading") == "## Only a heading")
        #expect(SemanticSearch.firstLine("-5 degrees") == "-5 degrees")
    }

    @Test func librarySearchAddsItemsThatMeanTheSame() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let now = Date()
        let note = try await store.createNote(title: "House", body: "# Jobs\nThe gutter is cracked.\n", at: now)
        let exact = try await store.insertDictation(
            rawText: "The roof leaks.", cleanedText: nil, bundleID: nil, createdAt: now)
        let embedder = ConceptEmbedder(concepts: [["roof", "gutter"]])
        try await embedder.index(store)
        let model = LibraryWindowModel(store: store, registry: .shipping, defaults: LibraryTestStore.defaults())
        model.embedder = embedder
        await model.storeOpened()

        model.state.lens.query = "roof"
        try await waitUntil { model.state.search?.similar.isEmpty == false }
        #expect(model.state.search?.groups.flatMap { $0.rows.map(\.itemID) } == [exact])
        #expect(model.state.search?.similar.map(\.itemID) == [note])
        #expect(model.state.visibleRowIDs == ["dictation:\(exact)", "note:\(note)"])

        // Quotes and filters ask for exact matches.
        model.state.lens.query = "\"roof\""
        try await waitUntil { model.state.search?.query == "\"roof\"" }
        try await Task.sleep(for: .milliseconds(400))
        #expect(model.state.search?.similar.isEmpty == true)
    }

    /// Critical memory pressure ends the service, and indexing must not start it again after two seconds.
    @Test func onlyALanguageModelsNeedOrTheCallerPausesIndexing() {
        let memory = LLMServiceError.notEnoughMemory(neededBytes: 2, freeBytes: 1)
        #expect(ServiceEmbedder.isPause(memory, cancelled: false))
        #expect(ServiceEmbedder.isPause(LLMServiceError.cancelled, cancelled: true))
        #expect(!ServiceEmbedder.isPause(LLMServiceError.cancelled, cancelled: false))
        #expect(!ServiceEmbedder.isPause(LLMServiceError.loadFailed("x"), cancelled: false))
    }

    @Test func aNoteShowsRelatedNotesItDoesNotLinkTo() async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        let at = NotesRig.day(5, 9, 0)
        let open = try await rig.store.createNote(title: "Roof", body: "The gutter is cracked.", at: at)
        let close = try await rig.store.createNote(title: "Repairs", body: "# Repairs\nMend the shingles.", at: at)
        _ = try await rig.store.createNote(title: "Linked", body: "See [[Roof]] for the gutter.", at: at)
        _ = try await rig.store.createNote(title: "Food", body: "Buy oat milk.", at: at)
        try await ConceptEmbedder(concepts: [["gutter", "shingles"], ["milk"]]).index(rig.store)
        let host = try await rig.open(open)
        #expect(host.inspector.links.related == [RelatedNote(id: close, title: "Repairs", line: "Mend the shingles.")])
    }
}

@MainActor private final class Removal {
    var recorded = false
}

private struct NoModelSource: ModelFileSource {
    func download(
        repo: String, revision: String, path: String, to destination: URL, progress: Progress,
        egress: ModelEgressPolicy, permit: ModelEgressPolicy.Permit
    ) async throws { throw CancellationError() }

    func discardPartialData(repo: String) throws {}
}
