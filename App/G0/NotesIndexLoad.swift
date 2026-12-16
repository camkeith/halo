#if DEBUG
    import Foundation
    import HaloData
    import HaloNotes

    /// `make g0 G0_LOAD=notes` (add-notes-editor D22): the notes index work at the priority the app gives it. The
    /// first start seeds `noteCount` notes from `NoteFixture` into a temporary store under a throwaway key, indexed
    /// through `NoteIndexAdapter`; every start then reindexes them in turn through `LocalStore.reindexNote(id:)` at
    /// `.utility` until stop, one step per note. A store failure fails the run instead of measuring no load.
    final class NotesIndexLoad: G0Load {
        let name = "notes"
        let noteCount: Int
        let words: Int
        private let root: URL
        private var seeded: (store: LocalStore, ids: [String])?
        private var loop: Task<(steps: [Double], failure: String?), Never>?
        private var lastSteps: [Double] = []

        init(
            root: URL = FileManager.default.temporaryDirectory.appending(
                path: "halo-g0-notes", directoryHint: .isDirectory),
            noteCount: Int = 2_000, words: Int = 500
        ) {
            self.root = root
            self.noteCount = noteCount
            self.words = words
        }

        /// Opens the temporary store and seeds it once; a later call returns the same notes. Any store left by an
        /// earlier run is removed first.
        @discardableResult
        func prepare() async throws -> [String] {
            if let seeded { return seeded.ids }
            try? FileManager.default.removeItem(at: root)
            let store = LocalStore(root: root, keys: MemoryKeyStore())
            await store.setNoteIndexer(NoteIndexAdapter())
            try await store.open()
            let start = Date(timeIntervalSince1970: 1_780_000_000)
            var ids: [String] = []
            for index in 0..<noteCount {
                let body = NoteFixture.large(words: words, seed: UInt64(index + 1))
                ids.append(
                    try await store.createNote(
                        title: "G0 note \(index + 1)", body: body, at: start.addingTimeInterval(Double(index))))
            }
            seeded = (store, ids)
            return ids
        }

        func start() async {
            lastSteps = []
            do {
                try await prepare()
            } catch {
                G0Runner.fail("notes load: \(error)")
            }
            guard let seeded, !seeded.ids.isEmpty else { return }
            let (store, ids) = seeded
            loop = Task.detached(priority: .utility) {
                var steps: [Double] = []
                var index = 0
                while !Task.isCancelled {
                    let start = ContinuousClock.now
                    do {
                        try await store.reindexNote(id: ids[index % ids.count])
                    } catch {
                        // Stop cancels the step in flight; that step is not counted.
                        if Task.isCancelled { break }
                        return (steps, String(describing: error))
                    }
                    steps.append(SpinShared.milliseconds(start.duration(to: .now)))
                    index += 1
                }
                return (steps, nil)
            }
        }

        func stop() async {
            guard let loop else { return }
            loop.cancel()
            let result = await loop.value
            self.loop = nil
            if let failure = result.failure { G0Runner.fail("notes load: \(failure)") }
            lastSteps = result.steps
        }

        func steps() -> [Double] { lastSteps }
    }
#endif
