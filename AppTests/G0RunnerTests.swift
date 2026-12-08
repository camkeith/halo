#if DEBUG
    import Foundation
    import HaloPlatform
    import Testing

    @testable import Halo

    /// The `make g0` feed's pure parts (add-dictation-cleanup design.md D13): the plan, the ABBA order, the spin load
    /// and the JSON lines `g0.py` reads. No model, service or window.
    @Suite @MainActor struct G0RunnerTests {
        private static let planJSON = """
            {"fixtures": ["/tmp/g0/3s.wav", "/tmp/g0/6s.wav", "/tmp/g0/10s.wav"], "pairs": 4, "load": "spin",
             "gapMilliseconds": 1500, "output": "/tmp/g0/g0.jsonl"}
            """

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

        @Test func capturePadsTheLastChunk() {
            let chunks = FixtureCapture.chunks([Float](repeating: 0.5, count: MicrophoneCapture.chunkSize + 10))
            #expect(chunks.count == 2)
            #expect(chunks.allSatisfy { $0.count == MicrophoneCapture.chunkSize })
            #expect(chunks[1].prefix(10).allSatisfy { $0 == 0.5 })
            #expect(chunks[1].dropFirst(10).allSatisfy { $0 == 0 })
        }
    }
#endif
