#if DEBUG
    import Foundation
    import HaloCore
    import HaloData
    import HaloNotes
    import Synchronization

    /// `make g0 G0_LOAD=search` (add-context-retrieval, task 5.3): the index of search by meaning at work, as the app runs
    /// it. The first start seeds `noteCount` notes from `NoteFixture` into a temporary store under a throwaway key and
    /// builds their word index. Every start then edits `edits` notes, so there are words to index, clears the vectors, and
    /// runs the app's two workers, words and vectors, until stop; it returns once the first batch is embedded, so the
    /// load is at work when the key goes down. Each batch that the search model embeds is one step. As in the app, both
    /// workers and the model wait while a dictation holds the guard. Without the installed search model, or when nothing
    /// is embedded, the run fails instead of measuring no load.
    final class SearchIndexLoad: G0Load {
        enum Failure: Error, Equatable { case searchModelMissing, wordIndexStalled, nothingEmbedded }

        /// Times each batch on its way to the model.
        nonisolated final class Meter: PassageEmbedder {
            let model: any PassageEmbedder
            private let batches = Mutex<[Double]>([])
            var space: EmbeddingSpace { model.space }

            init(_ model: any PassageEmbedder) { self.model = model }

            func embed(_ texts: [String], purpose: EmbeddingPurpose) async throws -> [[Float]] {
                let start = ContinuousClock.now
                let vectors = try await model.embed(texts, purpose: purpose)
                batches.withLock { $0.append(SpinShared.milliseconds(start.duration(to: .now))) }
                return vectors
            }

            func steps() -> [Double] { batches.withLock { $0 } }
            func reset() { batches.withLock { $0 = [] } }
        }

        let name = "search"
        let noteCount: Int
        let words: Int
        let edits: Int
        /// The dictation guard, fed by the run's own signals.
        let gate = NotesWorkGate()
        private let root: URL
        private let model: @MainActor () -> (any PassageEmbedder)?
        private let holdModel: @MainActor (Bool) async -> Void
        private var seeded: (store: LocalStore, ids: [String], meter: Meter)?
        private var workers: [Task<Void, Never>] = []
        private var failure: String?
        private var round = 0

        /// `model` is the installed search model, nil without one. `holdModel` tells its service about the guard.
        init(
            root: URL = FileManager.default.temporaryDirectory.appending(
                path: "halo-g0-search", directoryHint: .isDirectory),
            noteCount: Int = 1_000, words: Int = 500, edits: Int = 20,
            model: @escaping @MainActor () -> (any PassageEmbedder)?,
            holdModel: @escaping @MainActor (Bool) async -> Void = { _ in }
        ) {
            self.root = root
            self.noteCount = noteCount
            self.words = words
            self.edits = edits
            self.model = model
            self.holdModel = holdModel
        }

        /// The model that Settings › Models installed, in this instance's `HaloLLM.xpc`.
        static func installed() -> SearchIndexLoad {
            let client = LLMServiceClient.embedded()
            return SearchIndexLoad(
                model: {
                    let directory = ModelStoreLocation.installDirectory(
                        for: SemanticSearch.model, root: ModelStoreLocation.defaultRoot())
                    guard FileManager.default.fileExists(atPath: directory.path) else { return nil }
                    return ServiceEmbedder(client: client, isAvailable: { true })
                },
                holdModel: { await client.setGuard(held: $0) })
        }

        /// Seeds the store once, builds its word index and loads the model, so no trial pays for either.
        func prepare() async throws {
            guard seeded == nil else { return }
            guard let model = model() else { throw Failure.searchModelMissing }
            let meter = Meter(model)
            _ = try await meter.embed(["ready"], purpose: .passage)
            try? FileManager.default.removeItem(at: root)
            let store = LocalStore(root: root, keys: MemoryKeyStore())
            await store.setNoteIndexer(NoteIndexAdapter())
            try await store.open()
            var ids: [String] = []
            for index in 0..<noteCount {
                ids.append(
                    try await store.createNote(
                        title: "G0 search \(index + 1)", body: NoteFixture.large(words: words, seed: UInt64(index + 1)),
                        at: Self.day(index)))
            }
            let projection = wordIndex(of: store)
            let indexer = Task { await projection.run() }
            defer { indexer.cancel() }
            let deadline = ContinuousClock.now + .seconds(600)
            while try await store.completeRetrievalSources(kind: .note, ids: ids).count < ids.count {
                guard failure == nil, ContinuousClock.now < deadline else { throw Failure.wordIndexStalled }
                try await Task.sleep(for: .milliseconds(200))
            }
            seeded = (store, ids, meter)
        }

        func start() async {
            do {
                try await prepare()
                guard let (store, ids, meter) = seeded else { return }
                // A worker that starts while the last trial still holds the guard would sleep through this one.
                await gate.waitUntilOpen()
                round += 1
                for index in 0..<min(edits, ids.count) {
                    let note = (round * edits + index) % ids.count
                    try await store.commitNote(
                        id: ids[note], title: "G0 search \(note + 1)",
                        body: NoteFixture.large(words: words, seed: UInt64(noteCount * round + note + 1)),
                        author: .owner,
                        at: Self.day(noteCount + round))
                }
                try await store.useSemanticSpace(nil)
                try await store.useSemanticSpace(meter.space)
                meter.reset()
                let vectors = RetrievalBackfillRunner(
                    store: store, embedder: meter, mayRun: { true }, shouldPause: shouldPause, onError: keep)
                let projection = wordIndex(of: store)
                workers = [
                    Task(priority: .background) { await projection.run() },
                    Task(priority: .utility) { await vectors.run() },
                ]
                let deadline = ContinuousClock.now + .seconds(30)
                while meter.steps().isEmpty {
                    guard failure == nil, ContinuousClock.now < deadline else { throw Failure.nothingEmbedded }
                    try await Task.sleep(for: .milliseconds(5))
                }
            } catch {
                G0Runner.fail("search load: \(error)")
            }
        }

        func stop() async {
            guard !workers.isEmpty else { return }
            for worker in workers { worker.cancel() }
            for worker in workers { await worker.value }
            workers = []
            if let failure { G0Runner.fail("search load: \(failure)") }
        }

        func steps() -> [Double] { seeded?.meter.steps() ?? [] }

        /// A key went down or a dictation settled, as `ResourceCoordinator` hears it in the app.
        func guardChanged() {
            let held = gate.isHeld
            Task { await holdModel(held) }
        }

        func close() async {
            await seeded?.store.close()
            seeded = nil
            try? FileManager.default.removeItem(at: root)
        }

        private var shouldPause: @Sendable () -> Bool {
            let admission = gate.workAdmission
            return { !admission.allowsWork }
        }

        private func wordIndex(of store: LocalStore) -> RetrievalBackfillRunner {
            RetrievalBackfillRunner(store: store, mayRun: { true }, shouldPause: shouldPause, onError: keep)
        }

        private func keep(_ error: any Error) { failure = failure ?? DictationHistory.reason(error) }

        private static func day(_ index: Int) -> Date {
            Date(timeIntervalSince1970: 1_780_000_000 + Double(index))
        }
    }
#endif
