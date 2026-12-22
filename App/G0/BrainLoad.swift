#if DEBUG
    import Foundation
    import HaloData
    import HaloNotes

    /// `make g0 G0_LOAD=brain-saturated` (add-knowledge-graph 5.4, G0): the graph's background work and the retrieval
    /// index's, at once and counted apart. One of them standing still is not this load, so each trial records how far
    /// both came before the key went down, while the gate was held and after it opened again, and the report refuses a
    /// trial where either did nothing. Stops the run when a producer does not go on after the dictation.
    ///
    /// `retrieval` is the one place to change when the search index has a load of its own (add-context-retrieval):
    /// any `G0Load` whose steps count finished work fits.
    final class BrainLoad: G0Load {
        nonisolated static let condition = "brain-saturated"
        private static let resumeLimit = Duration.seconds(30)

        let name = BrainLoad.condition
        let graph: any G0Load
        let retrieval: any G0Load
        private let gate: NotesWorkGate
        private var keyDown = Count(graph: 0, retrieval: 0)
        private var settled = Count(graph: 0, retrieval: 0)

        nonisolated struct Count: Equatable, Sendable {
            var graph: Int
            var retrieval: Int
        }

        init(gate: NotesWorkGate, graph: (any G0Load)? = nil, retrieval: (any G0Load)? = nil) {
            self.gate = gate
            self.graph = graph ?? GraphLoad(gate: gate)
            self.retrieval = retrieval ?? WordIndexLoad(gate: gate)
        }

        var count: Count { Count(graph: graph.steps().count, retrieval: retrieval.steps().count) }

        /// Returns once both producers have finished a step, so the load is at work when the key goes down.
        func start() async {
            // The previous trial's hold-over would keep both waiting through this one.
            await gate.waitUntilOpen()
            await graph.start()
            await retrieval.start()
            guard await reached({ $0.graph > 0 && $0.retrieval > 0 }) else {
                G0Runner.fail("brain load: a producer did no work")
            }
        }

        func stop() async {
            await graph.stop()
            await retrieval.stop()
        }

        func steps() -> [Double] { graph.steps() + retrieval.steps() }

        /// Call when the press has closed the gate. A step that is still running then may finish, and none may start.
        func keyWentDown() { keyDown = count }

        /// Call when the dictation settled, before `stop`.
        func waitUntilResumed() async {
            settled = count
            await gate.waitUntilOpen()
            let settled = self.settled
            guard await reached({ $0.graph > settled.graph && $0.retrieval > settled.retrieval }) else {
                G0Runner.fail("brain load: a producer did not go on after the dictation")
            }
        }

        /// The trial's progress line. Read before `stop`, which may count a step it cut short.
        func progress(pair: Int) -> G0Line.Progress {
            let now = count
            func marker(_ path: KeyPath<Count, Int>) -> G0Line.Progress.Marker {
                G0Line.Progress.Marker(
                    before: keyDown[keyPath: path], held: settled[keyPath: path] - keyDown[keyPath: path],
                    after: now[keyPath: path] - settled[keyPath: path])
            }
            return G0Line.Progress(
                condition: name, pair: pair, graph: marker(\.graph), retrieval: marker(\.retrieval),
                chip: MacFacts.chipName(), memoryBytes: Int(ProcessInfo.processInfo.physicalMemory))
        }

        private func reached(_ done: (Count) -> Bool) async -> Bool {
            let deadline = ContinuousClock.now + Self.resumeLimit
            while !done(count) {
                guard ContinuousClock.now < deadline else { return false }
                try? await Task.sleep(for: .milliseconds(5))
            }
            return true
        }
    }

    /// The word index of a temporary library, built and rebuilt behind the run's gate: retrieval's half of
    /// `brain-saturated` on a Mac without the search model.
    final class WordIndexLoad: G0Load {
        let name = "retrieval"
        let noteCount: Int
        private let gate: NotesWorkGate
        private let root: URL
        private let meter = GraphLoadMeter()
        private var seeded: (store: LocalStore, notes: [String])?
        private var loop: Task<String?, Never>?

        init(
            gate: NotesWorkGate,
            root: URL = FileManager.default.temporaryDirectory.appending(
                path: "halo-g0-brain-words", directoryHint: .isDirectory),
            noteCount: Int = 400
        ) {
            self.gate = gate
            self.root = root
            self.noteCount = noteCount
        }

        func prepare() async throws {
            guard seeded == nil else { return }
            try? FileManager.default.removeItem(at: root)
            let store = LocalStore(root: root, keys: MemoryKeyStore())
            await store.setNoteIndexer(NoteIndexAdapter())
            try await store.open()
            var notes: [String] = []
            for index in 0..<noteCount {
                notes.append(
                    try await store.createNote(
                        title: "G0 words \(index + 1)", body: Self.body(index, round: 0), at: Self.start))
            }
            seeded = (store, notes)
        }

        func start() async {
            do {
                try await prepare()
            } catch {
                G0Runner.fail("retrieval load: \(error)")
            }
            guard loop == nil, let (store, notes) = seeded else { return }
            meter.reset()
            let gate = self.gate
            let admission = gate.workAdmission
            let meter = self.meter
            loop = Task.detached(priority: .background) {
                while !Task.isCancelled {
                    do {
                        if !admission.allowsWork { try await gate.waitForVaultWork() }
                        let start = ContinuousClock.now
                        switch try await store.advanceRetrievalForLoad(mayProceed: { admission.allowsWork }) {
                        case .worked: meter.append(SpinShared.milliseconds(start.duration(to: .now)))
                        case .waited: await Task.yield()
                        case .idle where !admission.allowsWork: continue
                        case .idle:
                            let edited = meter.nextRound()
                            let index = edited % notes.count
                            try await store.commitNote(
                                id: notes[index], title: "G0 words \(index + 1)",
                                body: Self.body(index, round: edited), author: .owner,
                                at: Self.start.addingTimeInterval(Double(edited)))
                        }
                    } catch is CancellationError {
                        continue
                    } catch {
                        return Task.isCancelled ? nil : String(describing: error)
                    }
                }
                return nil
            }
        }

        func stop() async {
            guard let loop else { return }
            loop.cancel()
            let failure = await loop.value
            self.loop = nil
            if let failure { G0Runner.fail("retrieval load: \(failure)") }
        }

        func steps() -> [Double] { meter.steps.withLock { $0 } }

        func close() async {
            await stop()
            await seeded?.store.close()
            seeded = nil
            try? FileManager.default.removeItem(at: root)
        }

        nonisolated private static let start = Date(timeIntervalSince1970: 1_780_000_000)

        nonisolated private static func body(_ index: Int, round: Int) -> String {
            NoteFixture.large(words: 300, seed: UInt64(round * 10_000 + index + 1))
        }
    }
#endif
