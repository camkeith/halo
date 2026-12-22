#if DEBUG
    import Foundation
    import HaloCore
    import Synchronization
    import Testing

    @testable import Halo

    /// `G0_LOAD=search` (add-context-retrieval, task 5.3) with a stand-in for the search model: the plan accepts it, it
    /// embeds until it is stopped, it waits for dictation, and without the model there is no load.
    @Suite(.serialized) @MainActor struct G0SearchLoadTests {
        private func makeLoad(
            _ model: (any PassageEmbedder)?, held: @escaping @MainActor (Bool) async -> Void = { _ in }
        ) -> SearchIndexLoad {
            SearchIndexLoad(
                root: FileManager.default.temporaryDirectory.appending(path: "halo-g0-search-\(UUID())"), noteCount: 40,
                words: 300, edits: 2, model: { model }, holdModel: held)
        }

        @Test func thePlanAcceptsTheSearchLoad() throws {
            let json = """
                {"fixtures": ["/tmp/g0/10s.wav"], "pairs": 2, "load": "search", "gapMilliseconds": 0,
                 "output": "/tmp/g0/g0.jsonl"}
                """
            #expect(try G0Plan.read(Data(json.utf8)).load == "search")
            #expect(G0Plan.makeLoad("search")?.name == "search")
        }

        /// `start` returns with a batch embedded, and each start clears the last one's vectors and counts from zero.
        @Test func everyStartIndexesAgainAndStopEndsIt() async throws {
            let load = makeLoad(ConceptEmbedder(concepts: [["budget"]], delay: .milliseconds(20)))
            for _ in 0..<2 {
                await load.start()
                #expect(!load.steps().isEmpty)
                #expect(load.steps().allSatisfy { $0 >= 20 })
                await load.stop()
                let counted = load.steps().count
                try await Task.sleep(for: .milliseconds(200))
                #expect(load.steps().count == counted, "a stopped load still embeds")
            }
            await load.close()
        }

        /// From key down to a second after the words are in, no new batch starts, and the model's service hears of both.
        @Test func theLoadWaitsForDictation() async throws {
            let heard = Mutex<[Bool]>([])
            let load = makeLoad(ConceptEmbedder(concepts: [["budget"]], delay: .milliseconds(100))) { held in
                heard.withLock { $0.append(held) }
            }
            load.gate.onFixtureWorkReleased = { load.guardChanged() }
            await load.start()
            let session = UUID()
            load.gate.keyDown(session)
            load.guardChanged()
            // The batch in flight finishes.
            try await Task.sleep(for: .milliseconds(400))
            let counted = load.steps().count
            try await Task.sleep(for: .milliseconds(600))
            #expect(load.steps().count == counted)
            load.gate.settled(session)
            // The hold-over is a second, and a parked worker looks again after ten.
            try await waitUntil(timeout: .seconds(60)) { load.steps().count > counted }
            #expect(heard.withLock { $0 } == [true, false])
            await load.stop()
            await load.close()
        }

        @Test func withoutTheModelThereIsNoLoad() async {
            let load = makeLoad(nil)
            await #expect(throws: SearchIndexLoad.Failure.searchModelMissing) { try await load.prepare() }
            #expect(load.steps().isEmpty)
            await load.stop()
        }
    }
#endif
