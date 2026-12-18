import Foundation
import HaloCore
import HaloData
import Testing

@testable import Halo

@Suite @MainActor struct GraphPlayTests {
    @Test func exactEndpointsAndManualStepsPreserveGeneration() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        await store.setNoteIndexer(NoteIndexAdapter())
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let end = start.addingTimeInterval(60)
        _ = try await store.createNote(title: "Plan", body: "Outline", at: start)
        let journal = try await store.createNote(title: "Journal", body: "[[Plan]]", at: start)
        try await store.commitNote(id: journal, title: "Journal", body: "New draft", author: .owner, at: end)
        let reader = GraphStore(store: store)
        let generation = try await store.vaultExportGeneration()
        let scope = GraphEvidenceScope(notes: .all, meetings: .only([]))
        let window = DateInterval(start: start.addingTimeInterval(1), end: end)
        var play = try await reader.preparePlay(
            scope: scope, generation: generation, presentationID: UUID(), window: window, reduceMotion: true, wait: {})
        #expect(play.union.time == .asOf(end))
        #expect(play.union.nodes.count == 2)
        #expect(play.masks[window.start]?.edges == [true])
        #expect(play.masks[end]?.edges == [false])
        #expect(play.masks[end]?.nodes == [false, false])
        play.tick()
        #expect(play.current.time == .asOf(window.start))
        #expect(play.current.edges.count == 1)
        play.step(forward: true)
        #expect(play.current.time == .asOf(end))
        #expect(play.current.edges.isEmpty)
        play.step(forward: false)
        #expect(play.current.edges.count == 1)
        play.toggle()
        play.tick()
        #expect(play.atEnd)
        #expect(!play.playing)
        #expect(play.current.time == .asOf(end))
        #expect(try await store.vaultExportGeneration() == generation)
        #expect(await reader.hasResidentSnapshot == false)

        await #expect(throws: CancellationError.self) {
            _ = try await reader.preparePlay(
                scope: scope, generation: generation, presentationID: UUID(), window: window, reduceMotion: false,
                wait: { throw CancellationError() })
        }
        _ = try await store.createNote(title: "Later", body: "Draft", at: end.addingTimeInterval(1))
        await #expect(throws: StoreError.self) {
            _ = try await reader.preparePlay(
                scope: scope, generation: generation, presentationID: UUID(), window: window, reduceMotion: false,
                wait: {})
        }
    }
}
