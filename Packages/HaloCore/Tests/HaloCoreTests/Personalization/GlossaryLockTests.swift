import HaloCore
import Testing

@Suite struct GlossaryLockTests {
    private let glossary = Glossary(entries: [
        GlossaryEntry(canonical: "pgvector"), GlossaryEntry(canonical: "Siobhan"),
    ])

    @Test func droppedTermTrips() {
        #expect(
            GlossaryLock.check(
                input: "we use pgvector for search", output: "We use a vector store.", glossary: glossary))
    }

    @Test func termInAnyCasingDoesNotTrip() {
        #expect(!GlossaryLock.check(input: "we use pgvector", output: "We use pgvector.", glossary: glossary))
        #expect(!GlossaryLock.check(input: "we use pgvector", output: "We use PGVector.", glossary: glossary))
        #expect(!GlossaryLock.check(input: "we use pgvector", output: "We use PG vector.", glossary: glossary))
        #expect(!GlossaryLock.check(input: "ask Siobhan", output: "Ask Siobhan's team.", glossary: glossary))
    }

    @Test func absentTermNeverTrips() {
        #expect(!GlossaryLock.check(input: "we use postgres", output: "We use Postgres.", glossary: glossary))
        #expect(!GlossaryLock.check(input: "anything", output: "", glossary: .empty))
    }
}
