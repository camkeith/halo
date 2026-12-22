#if DEBUG
    import Foundation
    import HaloCore
    import HaloData
    import Synchronization

    /// `make g0 G0_LOAD=graph-layout` (add-graph-view 5.2): the Graph's own background work, over and over until stop.
    /// Each cycle reads the whole graph of a temporary library through `GraphStore` and settles it as Web through
    /// `GraphCanvasScene`, at the priority the app gives it and behind the run's `NotesWorkGate`, which the run's own
    /// dictations close. It draws nothing: the canvas has its own gate at submission. The first start seeds
    /// `noteCount` linked notes under a throwaway key. A failure ends the run instead of measuring no load.
    final class GraphLayoutLoad: G0Load {
        nonisolated static let condition = "graph-layout"

        let name = GraphLayoutLoad.condition
        let noteCount: Int
        private let gate: NotesWorkGate
        private let root: URL
        private let meter = GraphLayoutMeter()
        private var seeded: (store: LocalStore, reader: GraphStore)?
        private var loop: Task<String?, Never>?

        init(
            gate: NotesWorkGate,
            root: URL = FileManager.default.temporaryDirectory.appending(
                path: "halo-g0-graph", directoryHint: .isDirectory),
            noteCount: Int = 2_000
        ) {
            self.gate = gate
            self.root = root
            self.noteCount = noteCount
        }

        /// Whole read and layout cycles since the last start.
        var cycles: Int { meter.state.withLock { $0.cycles } }
        /// Checks that found the gate closed since the last start. Work stops at the first one in each worker.
        var parked: Int { meter.state.withLock { $0.parked } }

        /// Opens the temporary library and seeds it once. A library left by an earlier run is removed first.
        func prepare() async throws {
            guard seeded == nil else { return }
            try? FileManager.default.removeItem(at: root)
            let store = LocalStore(root: root, keys: MemoryKeyStore())
            await store.setNoteIndexer(NoteIndexAdapter())
            try await store.open()
            let start = Date(timeIntervalSince1970: 1_780_000_000)
            for index in 0..<noteCount {
                // Each note links to three earlier ones, near and far, as a grown library does.
                let links = [1, 7, 97].filter { $0 <= index }.map { "[[G0 entry \(index - $0)]]" }
                _ = try await store.createNote(
                    title: "G0 entry \(index)", body: links.joined(separator: " "),
                    at: start.addingTimeInterval(Double(index) * 3_600))
            }
            seeded = (store, GraphStore(store: store, reusesRange: false, wait: wait))
        }

        /// The same admission the Graph uses: no wait while the gate is open, and no work past a closed one.
        private var wait: @Sendable () async throws -> Void {
            { [gate, meter, admission = gate.workAdmission] in
                let open = admission.allowsWork
                meter.finishStep(parked: !open)
                if !open { try await gate.waitForVaultWork() }
                meter.beginStep()
            }
        }

        func start() async {
            do {
                try await prepare()
            } catch {
                G0Runner.fail("graph-layout load: \(error)")
            }
            guard loop == nil, let seeded else { return }
            meter.reset()
            let wait = self.wait
            let meter = self.meter
            let reader = seeded.reader
            loop = Task.detached(priority: .utility) {
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = .gmt
                let scope = GraphEvidenceScope(notes: .all, meetings: .all)
                while !Task.isCancelled {
                    do {
                        await reader.invalidate()
                        let snapshot = try await reader.load(scope: scope, time: .during(nil))
                        _ = try await GraphCanvasScene.build(
                            snapshot: snapshot, calendar: calendar, presentationID: UUID(), layout: .web,
                            hubIDs: snapshot.hubIDs, wait: wait)
                        meter.finishCycle()
                    } catch {
                        // Stop cancels the cycle in flight; that cycle is not counted.
                        return Task.isCancelled ? nil : String(describing: error)
                    }
                }
                return nil
            }
        }

        /// Ends the loop and the page read it may have left behind, so the next idle trial runs alone.
        func stop() async {
            guard let loop, let seeded else { return }
            loop.cancel()
            await seeded.reader.invalidate()
            let failure = await loop.value
            self.loop = nil
            if let failure { G0Runner.fail("graph-layout load: \(failure)") }
            print("g0 graph-layout cycles=\(cycles) steps=\(steps().count) parked=\(parked)")
        }

        /// The time from one admission check to the next, whichever worker makes it. Time spent waiting is not work.
        func steps() -> [Double] { meter.state.withLock { $0.steps } }

        /// Closes the temporary library (tests; a g0 run ends with the process).
        func close() async {
            await stop()
            await seeded?.store.close()
            seeded = nil
            try? FileManager.default.removeItem(at: root)
        }
    }

    nonisolated private final class GraphLayoutMeter: Sendable {
        struct State {
            var since: ContinuousClock.Instant?
            var steps: [Double] = []
            var cycles = 0
            var parked = 0
        }

        let state = Mutex(State())

        func reset() { state.withLock { $0 = State() } }

        func beginStep() { state.withLock { $0.since = .now } }

        func finishStep(parked: Bool) {
            state.withLock { state in
                if let since = state.since { state.steps.append(SpinShared.milliseconds(since.duration(to: .now))) }
                state.since = nil
                if parked { state.parked += 1 }
            }
        }

        func finishCycle() { state.withLock { $0.cycles += 1 } }
    }
#endif
