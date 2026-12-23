import Testing

@testable import HaloCore

@Suite struct AgentOfferTests {
    @Test func noToolIsOfferedInThisBuild() {
        #expect(AgentOffer.isEnabled == false)
        for model in ModelRegistry.languageModels {
            #expect(AgentOffer.tools(for: model.id, changesLibrary: true) == nil)
        }
    }

    private static let reads = ["search_library", "open_item", "list_items"]

    private static func names(
        _ model: String, changes: Bool = true, memory: Bool = false, writers: [Int: Set<ModelSpec.ID>]
    ) -> [String]? {
        AgentOffer.tools(for: model, changesLibrary: changes, memory: memory, enabled: true, writers: writers)?
            .map(\.name)
    }

    @Test func onlyAWriterGetsTheWriteToolsAndOnlyWithChangesOn() {
        let all: [Int: Set<ModelSpec.ID>] = [1: ["a"], 2: ["a"], 3: ["a"]]
        let writes = AgentToolName.allCases.filter { $0.changes }.map(\.rawValue)
        #expect(Self.names("a", writers: all) == Self.reads + writes)
        #expect(Self.names("a", changes: false, writers: all) == Self.reads)
        #expect(Self.names("b", writers: all) == Self.reads)
        #expect(AgentOffer.answersOnly("a", hasDialect: true, writers: all) == false)
        #expect(AgentOffer.answersOnly("a", hasDialect: false, writers: all))
        #expect(AgentOffer.answersOnly("b", hasDialect: true, writers: all))
    }

    /// A model that passed the bars of slice 1 and missed those of slice 2 keeps create and add (lead decision 4).
    @Test func aModelKeepsTheToolsOfTheSlicesItPassed() {
        #expect(Self.names("a", writers: [1: ["a"], 2: ["b"]]) == Self.reads + ["create_note", "add_to_note"])
        #expect(
            Self.names("b", writers: [1: ["a"], 2: ["b"]])
                == Self.reads + ["edit_note", "rename", "move_notes", "tag_notes", "move_to_trash"])
        #expect(AgentOffer.answersOnly("b", hasDialect: true, writers: [2: ["b"]]) == false)
    }

    /// Memory's two tools hang off Memory, not off Let Ask change your library (D10). Looking needs Memory alone; the
    /// offer also needs the bar of its own measurement (task 4.3).
    @Test func theMemoryToolsFollowMemory() {
        let passed: [Int: Set<ModelSpec.ID>] = [1: ["a"], 4: ["a"]]
        #expect(
            Self.names("a", changes: false, memory: true, writers: passed)
                == Self.reads + ["find_memories", "offer_to_remember"])
        #expect(Self.names("a", changes: false, memory: false, writers: passed) == Self.reads)
        #expect(Self.names("b", memory: true, writers: passed) == Self.reads + ["find_memories"])
    }
}
