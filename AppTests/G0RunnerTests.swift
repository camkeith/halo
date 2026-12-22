#if DEBUG
    import CoreGraphics
    import Foundation
    import HaloCore
    import HaloData
    import HaloPlatform
    import Synchronization
    import Testing

    @testable import Halo

    /// The `make g0` feed's pure parts (add-dictation-cleanup design.md D13): the plan, the ABBA order, the spin load
    /// and the JSON lines `g0.py` reads. No model, service or window.
    @Suite @MainActor struct G0RunnerTests {
        private static let planJSON = """
            {"fixtures": ["/tmp/g0/3s.wav", "/tmp/g0/6s.wav", "/tmp/g0/10s.wav"], "pairs": 4, "load": "spin",
             "gapMilliseconds": 1500, "output": "/tmp/g0/g0.jsonl"}
            """

        @Test func historyRequiresPublicationThenLivePackWork() {
            let meter = VaultG0Meter(start: .now)
            let required: Set<VaultWorkCounter> = [.markdownBytes, .acIdleChecks, .packBytes]
            meter.beginExportCycle()
            #expect(!meter.exportProgress(.markdownBytes))
            meter.record(.count(.markdownBytes, 10, at: .now))
            meter.record(.count(.acIdleChecks, 1, at: .now))
            meter.record(.count(.packBytes, 10, at: .now))
            #expect(meter.exportProgress(.markdownBytes))
            #expect(!meter.exportReady(requiring: required))
            meter.record(.count(.published, 1, at: .now))
            meter.beginExportCycle()
            #expect(!meter.exportProgress(.markdownBytes))
            meter.record(.count(.markdownBytes, 10, at: .now))
            meter.record(.count(.packBytes, 10, at: .now))
            #expect(!meter.exportReady(requiring: required))
            meter.record(.count(.acIdleChecks, 1, at: .now))
            #expect(meter.exportReady(requiring: required))
            meter.record(.count(.published, 1, at: .now))
            #expect(!meter.exportReady(requiring: required))
        }

        @Test func jsonlRequiresANewMaximumSizeAssetAfterPublication() {
            let meter = VaultG0Meter(start: .now)
            let required: Set<VaultWorkCounter> = [.records, .jsonlBytes, .maxSizeAssets]
            meter.beginExportCycle()
            meter.record(.count(.maxSizeAssets, 1, at: .now))
            meter.record(.count(.published, 1, at: .now))
            meter.beginExportCycle()
            meter.record(.count(.records, 1, at: .now))
            meter.record(.count(.jsonlBytes, 1, at: .now))
            #expect(!meter.exportReady(requiring: required))
            meter.record(.count(.maxSizeAssets, 1, at: .now))
            #expect(meter.exportReady(requiring: required))
        }

        @Test func historyWithoutProgressTimesOut() async throws {
            let load = try VaultG0Load(mode: .history)
            let meter = VaultG0Meter(start: .now)
            await #expect(throws: (any Error).self) {
                try await load.waitForExportLoad(meter: meter, deadline: .now + .milliseconds(10)) { nil }
            }
            await load.close()
        }

        /// Task 6.3: the export panel and this load share one wait before Git packing. A recording, or a Mac that is on
        /// battery or in use, sends it back to the dictation gate, and only the check that lets packing start counts.
        @Test func packingWaitsForPowerIdleAndNoRecordingAndCountsOneAdmission() async throws {
            let answers: [(recording: Bool, ready: Bool)] = [(true, true), (false, false), (false, true)]
            let gateWaits = Mutex(0)
            let sleeps = Mutex<[Duration]>([])
            let counted = Mutex<[VaultWorkCounter]>([])
            let observe: @Sendable (VaultWorkEvent) -> Void = { event in
                if case .count(let counter, _, at: _) = event { counted.withLock { $0.append(counter) } }
            }
            try await VaultWorkTrace.$observer.withValue(observe) {
                try await VaultExchange.waitForHistoryReady(
                    waitForWork: { gateWaits.withLock { $0 += 1 } },
                    meetingIsRecording: { answers[min(gateWaits.withLock { $0 }, answers.count) - 1].recording },
                    ready: { answers[min(gateWaits.withLock { $0 }, answers.count) - 1].ready },
                    sleep: { duration in
                        #expect(counted.withLock { $0.isEmpty })
                        sleeps.withLock { $0.append(duration) }
                    })
            }
            #expect(gateWaits.withLock { $0 } == 3)
            #expect(sleeps.withLock { $0 } == [.milliseconds(500), .milliseconds(500)])
            #expect(counted.withLock { $0 } == [.acIdleChecks])
        }

        /// The same wait inside the real export: while power or idle is denied, the Markdown snapshot is staged but no
        /// pack byte is written and nothing becomes visible. The admitted run is the control.
        @Test func deniedPowerOrIdlePacksNothingAndPublishesNothing() async throws {
            let fixture = try VaultSurfaceTests.scratch()
            defer { try? FileManager.default.removeItem(at: fixture.base) }
            let store = LocalStore(root: fixture.library, keys: MemoryKeyStore())
            try await store.open()
            await store.setNoteIndexer(NoteIndexAdapter())
            _ = try await store.createNote(title: "Retained", body: "text", at: Date())
            let before = try FileManager.default.contentsOfDirectory(atPath: fixture.picked.path)

            func export(admitted: Bool) async throws -> (work: [VaultWorkCounter: Int], error: (any Error)?) {
                let work = Mutex<[VaultWorkCounter: Int]>([:])
                let denials = Mutex(0)
                var failure: (any Error)?
                let observe: @Sendable (VaultWorkEvent) -> Void = { event in
                    guard case .count(let counter, let amount, at: _) = event else { return }
                    work.withLock { $0[counter, default: 0] += amount }
                }
                do {
                    _ = try await VaultWorkTrace.$observer.withValue(observe) {
                        try await VaultExchange.export(
                            .obsidian(includeHistory: true), from: store, into: fixture.picked,
                            protecting: [fixture.library], at: Date(), waitForWork: {},
                            waitForHistory: {
                                try await VaultExchange.waitForHistoryReady(
                                    waitForWork: {}, meetingIsRecording: { false }, ready: { admitted },
                                    sleep: { _ in
                                        let count = denials.withLock { count in
                                            count += 1
                                            return count
                                        }
                                        if count == 3 { throw CancellationError() }
                                    })
                            })
                    }
                } catch {
                    failure = error
                }
                return (work.withLock { $0 }, failure)
            }

            let denied = try await export(admitted: false)
            #expect(denied.error is CancellationError)
            #expect((denied.work[.markdownBytes] ?? 0) > 0)
            #expect(denied.work[.acIdleChecks] == nil)
            #expect(denied.work[.packBytes] == nil)
            #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.picked.path) == before)

            let allowed = try await export(admitted: true)
            #expect(allowed.error == nil)
            #expect((allowed.work[.acIdleChecks] ?? 0) > 0)
            #expect((allowed.work[.packBytes] ?? 0) > 0)
            #expect(
                FileManager.default.fileExists(
                    atPath: fixture.picked.appending(path: "Halo Notes").appending(path: "History.git").path))
            await store.close()
        }

        @Test func vaultImportWorkloadUsesItsRealTemporaryDirectory() async throws {
            let load = try VaultG0Load(mode: .import)
            do {
                try await load.prepare()
                try await load.start(meter: VaultG0Meter(start: .now))
                let deadline = ContinuousClock.now + waitLimit(.seconds(5))
                var imported = false
                while ContinuousClock.now < deadline {
                    if try await load.store.vaultImportStatuses().contains(where: {
                        $0.complete && $0.noteCount == 8 && $0.assetCount == 1
                    }) {
                        imported = true
                        break
                    }
                    try await Task.sleep(for: .milliseconds(50))
                }
                try await load.stop()
                #expect(imported)
                #expect(try await load.store.vaultImportStatuses().isEmpty)
                await load.close()
            } catch {
                await load.close()
                throw error
            }
        }

        @Test func vaultTrialKeepsGuardedStepsAndSeparatesWorkAfterRelease() {
            let start = ContinuousClock.now
            let meter = VaultG0Meter(start: start)
            let plan = G0Plan(
                fixtures: ["/tmp/g0/3s.wav"], pairs: 1, load: "vault-pack", gapMilliseconds: 1500,
                output: "/tmp/g0/out.jsonl")
            // These completions can reach the meter after the release callback.
            meter.workReleased(at: start + .milliseconds(1350))
            for (from, to) in [(90, 110), (101, 105), (1349, 1360), (1350, 1360), (1361, 1380)] {
                meter.record(.step(start: start + .milliseconds(from), end: start + .milliseconds(to), cpuMs: 1))
            }
            let diagnostics = meter.stepDiagnostics(pair: 1, keyDown: 100)
            #expect(diagnostics.count == 2)
            #expect(diagnostics.allSatisfy { $0.contains("G0RunnerTests.swift:") })
            for stamp in [90, 101, 1349, 1350, 1360] {
                meter.record(.exchange(at: start + .milliseconds(stamp)))
            }

            let measured = meter.trial(
                plan: plan, mode: .fresh, trial: G0Trial(pair: 0, underLoad: true, fixture: 0), session: UUID(),
                keyDown: 100, settled: 350, outcome: "inserted", insertionMs: 200)
            #expect(measured.steps.map(\.startMs) == [90, 101, 1349])
            #expect(measured.steps.map(\.endMs) == [110, 105, 1360])
            #expect(measured.exchangeMs == [90, 101, 1349])
            #expect(meter.resumedSteps() == 2)
        }

        @Test func decodesThePlan() throws {
            let plan = try G0Plan.read(Data(Self.planJSON.utf8))
            #expect(
                plan
                    == G0Plan(
                        fixtures: ["/tmp/g0/3s.wav", "/tmp/g0/6s.wav", "/tmp/g0/10s.wav"], pairs: 4, load: "spin",
                        gapMilliseconds: 1_500, output: "/tmp/g0/g0.jsonl"))
            #expect(G0Plan.makeLoad("spin")?.name == "spin")
            #expect(G0Plan.makeLoad("idle")?.name == "control")
            #expect(G0Plan.makeLoad("notes")?.name == "notes")
            let notesJSON = Self.planJSON.replacingOccurrences(of: "\"spin\"", with: "\"notes\"")
            let notes = try G0Plan.read(Data(notesJSON.utf8))
            #expect(notes.load == "notes")
        }

        /// Ask's chat load (add-ask task 13.7) is a G0 load name that resolves to the language model load.
        @Test func askTwoStreamsResolvesToLLMLoad() throws {
            let load = try #require(G0Plan.makeLoad("ask-two-streams"))
            #expect(load is LLMConditionLoad)
            #expect(load.name == "ask-two-streams")
            #expect(load.steps().isEmpty)
            let plan = try G0Plan.read(
                Data(Self.planJSON.replacingOccurrences(of: "\"spin\"", with: "\"ask-two-streams\"").utf8))
            #expect(plan.load == "ask-two-streams")
            // An empty store has no model to load.
            let empty = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            #expect(LLMConditionLoad.installedModel(root: empty) == nil)
        }

        @Test func vaultPlansRequireAnExactLoadModeAndNeverResolveToSpin() throws {
            let sha = String(repeating: "a", count: 64)
            let text = """
                {"version":1,"runID":"01234567-89ab-cdef-0123-456789abcdef","load":"vault-pack","mode":"managed",
                 "pairs":200,"gapMilliseconds":1500,"output":"/tmp/g0/out.jsonl",
                 "manifest":"/tmp/g0/fixtures.json","manifestSHA256":"\(sha)","fixtureSHA256":["\(sha)","\(sha)"],
                 "fixtures":["/tmp/g0/3s.wav","/tmp/g0/6.5s.wav"],"fixtureIDs":["3s","6.5s"]}
                """
            let plan = try G0Plan.read(Data(text.utf8))
            #expect(plan.vaultMode == .managed)
            #expect(G0Plan.makeLoad(plan.load) == nil)
            let mismatched = text.replacingOccurrences(of: "vault-pack", with: "vault-import")
            #expect(throws: G0PlanError.self) { try G0Plan.read(Data(mismatched.utf8)) }
        }

        @Test func refusesAnUnusablePlan() {
            for broken in [
                Self.planJSON.replacingOccurrences(of: "\"spin\"", with: "\"gpu\""),
                Self.planJSON.replacingOccurrences(of: "\"pairs\": 4", with: "\"pairs\": 0"),
                #"{"fixtures": [], "pairs": 4, "load": "spin", "gapMilliseconds": 0, "output": "/tmp/x"}"#,
                #"{"pairs": 4}"#,
            ] {
                #expect(throws: (any Error).self) { try G0Plan.read(Data(broken.utf8)) }
            }
        }

        /// The spec scenario: 4 pairs run idle, load, load, idle, idle, load, load, idle; a pair plays one fixture.
        @Test func ordersFourPairsABBA() throws {
            let trials = try G0Plan.read(Data(Self.planJSON.utf8)).trials
            #expect(
                trials.map { $0.underLoad ? "load" : "idle" } == [
                    "idle", "load", "load", "idle", "idle", "load", "load", "idle",
                ])
            #expect(trials.map(\.pair) == [0, 0, 1, 1, 2, 2, 3, 3])
            #expect(trials.map(\.fixture) == [0, 0, 1, 1, 2, 2, 0, 0])
        }

        @Test func spinLoadStopsEveryThreadAndReportsSteps() async throws {
            let load = SpinLoad(threadCount: 2)
            await load.start()
            #expect(load.runningThreads == 2)
            try await Task.sleep(for: .milliseconds(150))
            await load.stop()
            #expect(load.runningThreads == 0)
            let steps = load.steps()
            #expect(!steps.isEmpty)
            #expect(steps.allSatisfy { $0 > 0 })
            // A second run starts with no steps from the first.
            await load.start()
            await load.stop()
            #expect(load.steps().count < steps.count)
            #expect(load.runningThreads == 0)
        }

        /// The notes load (add-notes-editor D22) seeds its store once and reindexes through the real store path, one
        /// step per note, until stop.
        @Test func notesLoadSeedsOnceAndReportsReindexSteps() async throws {
            let root = FileManager.default.temporaryDirectory.appending(path: "G0RunnerTests-\(UUID())")
            defer { try? FileManager.default.removeItem(at: root) }
            let load = NotesIndexLoad(root: root, noteCount: 3, words: 200)
            #expect(load.name == "notes")
            let ids = try await load.prepare()
            #expect(ids.count == 3)
            #expect(try await load.prepare() == ids)
            await load.start()
            try await Task.sleep(for: .milliseconds(150))
            await load.stop()
            let steps = load.steps()
            #expect(!steps.isEmpty)
            #expect(steps.allSatisfy { $0 > 0 })
            // A second run starts with no steps from the first and reuses the seeded notes.
            await load.start()
            await load.stop()
            #expect(load.steps().count < steps.count)
            #expect(try await load.prepare() == ids)
        }

        /// The graph's half of `brain-saturated` (add-knowledge-graph 5.4) finds names, links invitations and goes on
        /// after its queue ran dry. It waits while the gate is held.
        @Test func graphLoadDoesTheGraphsOwnWork() async throws {
            let root = FileManager.default.temporaryDirectory.appending(path: "G0RunnerTests-\(UUID())")
            defer { try? FileManager.default.removeItem(at: root) }
            let gate = NotesWorkGate()
            let load = GraphLoad(gate: gate, root: root, noteCount: 6, edits: 2)
            await load.start()
            try await waitFor(waitLimit(.seconds(60))) {
                (try? await load.relations().isSuperset(of: [.mentions, .attended])) == true
            }
            #expect(!load.steps().isEmpty && load.steps().allSatisfy { $0 > 0 })
            let session = UUID()
            gate.keyDown(session)
            // One step may still be running.
            try await Task.sleep(for: .milliseconds(300))
            let held = load.steps().count
            try await Task.sleep(for: .milliseconds(300))
            #expect(load.steps().count <= held + 1)
            gate.settled(session)
            try await waitFor(waitLimit(.seconds(60))) { load.steps().count > held + 2 }
            await load.stop()
            let stopped = load.steps().count
            try await Task.sleep(for: .milliseconds(100))
            #expect(load.steps().count == stopped)
            // The next trial starts from nothing and still finds new work once the queue is dry again.
            await load.start()
            try await waitFor(waitLimit(.seconds(60))) { load.steps().count > 12 }
            await load.close()
        }

        /// Both producers are counted apart, so a load where one stands still cannot look like this one.
        @Test func brainLoadCountsBothProducersAroundTheDictation() async throws {
            let root = FileManager.default.temporaryDirectory.appending(path: "G0RunnerTests-\(UUID())")
            defer { try? FileManager.default.removeItem(at: root) }
            let gate = NotesWorkGate()
            let graph = GraphLoad(gate: gate, root: root.appending(path: "graph"), noteCount: 6, edits: 2)
            let words = WordIndexLoad(gate: gate, root: root.appending(path: "words"), noteCount: 6)
            let load = BrainLoad(gate: gate, graph: graph, retrieval: words)
            await load.start()
            #expect(load.count.graph > 0 && load.count.retrieval > 0)
            let session = UUID()
            gate.keyDown(session)
            load.keyWentDown()
            try await Task.sleep(for: .milliseconds(200))
            gate.settled(session)
            await load.waitUntilResumed()
            let progress = load.progress(pair: 7)
            await load.stop()
            #expect(progress.condition == "brain-saturated" && progress.pair == 7)
            for marker in [progress.graph, progress.retrieval] {
                #expect(marker.before > 0 && marker.after > 0)
                #expect((0...1).contains(marker.held))
            }
            #expect(progress.memoryBytes > 0 && !progress.chip.isEmpty)
            #expect(load.steps().count == graph.steps().count + words.steps().count)
            await load.start()
            try await waitFor(waitLimit(.seconds(60))) { load.count.graph > 12 && load.count.retrieval > 12 }
            await load.stop()
            await graph.close()
            await words.close()
        }

        @Test func brainSaturatedNeedsTheRunsGate() throws {
            #expect(G0Plan.makeLoad("brain-saturated") == nil)
            #expect(G0Plan.makeLoad("brain-saturated", gate: NotesWorkGate())?.name == "brain-saturated")
            let plan = try G0Plan.read(
                Data(Self.planJSON.replacingOccurrences(of: "\"spin\"", with: "\"brain-saturated\"").utf8))
            #expect(plan.yieldsToGate)
            #expect(try !G0Plan.read(Data(Self.planJSON.utf8)).yieldsToGate)
            let line = G0Line.encode(
                G0Line.Progress(
                    condition: "brain-saturated", pair: 1, graph: .init(before: 3, held: 1, after: 2),
                    retrieval: .init(before: 5, held: 0, after: 4), chip: "Apple M4 Max", memoryBytes: 8))
            #expect(
                line
                    == #"{"chip":"Apple M4 Max","condition":"brain-saturated","graph":{"after":2,"before":3,"held":1},"#
                    + #""memoryBytes":8,"pair":1,"retrieval":{"after":4,"before":5,"held":0}}"# + "\n")
        }

        private func waitFor(_ limit: Duration, _ done: () async -> Bool) async throws {
            let deadline = ContinuousClock.now + limit
            while await !done() {
                try #require(ContinuousClock.now < deadline)
                try await Task.sleep(for: .milliseconds(20))
            }
        }

        @Test func idleLoadHasNoSteps() async {
            let load = IdleLoad()
            await load.start()
            await load.stop()
            #expect(load.name == "idle")
            #expect(load.steps().isEmpty)
        }

        @Test func writesOneJSONObjectPerLine() throws {
            let trial = G0Line.encode(
                G0Line.Trial(
                    pair: 3, condition: "spin", fixture: "6s", endToInsertMs: 212, outcome: "inserted",
                    cleanup: "s1-mini-q4km"))
            #expect(
                trial
                    == #"{"cleanup":"s1-mini-q4km","condition":"spin","endToInsertMs":212,"fixture":"6s","#
                    + #""outcome":"inserted","pair":3}"# + "\n")
            let step = G0Line.encode(G0Line.Step(condition: "spin", stepMs: 20.5))
            #expect(step == #"{"condition":"spin","stepMs":20.5}"# + "\n")
            // A trial with nothing inserted has no measurement, which g0.py counts as unmeasured.
            let failed = G0Line.encode(
                G0Line.Trial(
                    pair: 0, condition: "idle", fixture: "3s", endToInsertMs: nil, outcome: "failed:nothingHeard",
                    cleanup: nil))
            let object = try #require(
                try JSONSerialization.jsonObject(with: Data(failed.utf8)) as? [String: Any])
            #expect(Set(object.keys) == ["pair", "condition", "fixture", "outcome"])
            #expect(failed.filter { $0 == "\n" }.count == 1)
        }

        /// #174: a trial runs only while Halo is the frontmost app, the G0 Target window is its key window and the text
        /// view has focus; the first failing check names the reason.
        @Test func theTargetCheckRefusesAnythingButHalosFocusedKeyWindow() {
            let own: pid_t = 4_242
            #expect(
                G0TargetRefusal.check(frontmostPID: own, ownPID: own, isKeyWindow: true, textViewHasFocus: true) == nil)
            #expect(
                G0TargetRefusal.check(frontmostPID: 77, ownPID: own, isKeyWindow: true, textViewHasFocus: true)
                    == .notFrontmost)
            #expect(
                G0TargetRefusal.check(frontmostPID: nil, ownPID: own, isKeyWindow: true, textViewHasFocus: true)
                    == .notFrontmost)
            #expect(
                G0TargetRefusal.check(frontmostPID: own, ownPID: own, isKeyWindow: false, textViewHasFocus: true)
                    == .notKeyWindow)
            #expect(
                G0TargetRefusal.check(frontmostPID: own, ownPID: own, isKeyWindow: true, textViewHasFocus: false)
                    == .notFocused)
            #expect(String(describing: G0TargetRefusal.notFrontmost).hasPrefix("target not frontmost"))
        }

        /// The window's own reading: another app in front refuses first; a window that was never shown is not key.
        @Test func aTargetWindowThatIsNotKeyIsRefused() {
            let target = G0TargetWindow()
            let own = ProcessInfo.processInfo.processIdentifier
            #expect(target.refusal(frontmostPID: own &+ 1) == .notFrontmost)
            #expect(target.refusal(frontmostPID: own) == .notKeyWindow)
        }

        /// A refusal before the trial presses nothing, so no dictation starts.
        @Test func aRefusedTargetNeverPressesTheKey() async {
            let keys = FixtureKeySource()
            var checks = 0
            await #expect(throws: G0TargetRefusal.notFrontmost) {
                try await G0Runner.hold(keys, for: .milliseconds(10)) {
                    checks += 1
                    return .notFrontmost
                }
            }
            #expect(checks == 1)
            #expect(keys.currentFlags().isEmpty)
        }

        /// Focus lost while the key is held: the run stops without releasing, so the trial is never delivered.
        @Test func focusLostDuringTheTrialNeverReleasesTheKey() async {
            let keys = FixtureKeySource()
            var checks = 0
            await #expect(throws: G0TargetRefusal.notKeyWindow) {
                try await G0Runner.hold(keys, for: .milliseconds(10)) {
                    checks += 1
                    return checks == 1 ? nil : .notKeyWindow
                }
            }
            #expect(checks == 2)
            #expect(keys.currentFlags() == .maskSecondaryFn)
        }

        /// A target that stays Halo's focused key window gets the whole press and release.
        @Test func aHeldTargetPressesAndReleases() async throws {
            let keys = FixtureKeySource()
            try await G0Runner.hold(keys, for: .milliseconds(10)) { nil }
            var events = keys.events.makeAsyncIterator()
            var flags: [CGEventFlags] = []
            for _ in 0..<2 {
                if case .flags(_, let value, _)? = await events.next(isolation: #isolation) { flags.append(value) }
            }
            #expect(flags == [CGEventFlags.maskSecondaryFn, CGEventFlags()])
            #expect(keys.currentFlags().isEmpty)
        }

        @Test func capturePadsTheLastChunk() {
            let chunks = FixtureCapture.chunks([Float](repeating: 0.5, count: MicrophoneCapture.chunkSize + 10))
            #expect(chunks.count == 2)
            #expect(chunks.allSatisfy { $0.count == MicrophoneCapture.chunkSize })
            #expect(chunks[1].prefix(10).allSatisfy { $0 == 0.5 })
            #expect(chunks[1].dropFirst(10).allSatisfy { $0 == 0 })
        }
    }
#endif
