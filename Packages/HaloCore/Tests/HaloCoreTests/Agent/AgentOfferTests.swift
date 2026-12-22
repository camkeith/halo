import Testing

@testable import HaloCore

@Suite struct AgentOfferTests {
    @Test func noToolIsOfferedInThisBuild() {
        #expect(AgentOffer.isEnabled == false)
        for model in ModelRegistry.languageModels {
            #expect(AgentOffer.tools(for: model.id, changesLibrary: true) == nil)
        }
    }

    @Test func onlyAWriterGetsTheWriteToolsAndOnlyWithChangesOn() {
        let names = { (tools: [LLMTool]?) in tools?.map(\.name) }
        let reads = ["search_library", "open_item", "list_items"]
        #expect(
            names(AgentOffer.tools(for: "a", changesLibrary: true, enabled: true, writers: ["a"]))
                == reads + ["create_note", "add_to_note"])
        #expect(names(AgentOffer.tools(for: "a", changesLibrary: false, enabled: true, writers: ["a"])) == reads)
        #expect(names(AgentOffer.tools(for: "b", changesLibrary: true, enabled: true, writers: ["a"])) == reads)
        #expect(AgentOffer.answersOnly("a", hasDialect: true, writers: ["a"]) == false)
        #expect(AgentOffer.answersOnly("a", hasDialect: false, writers: ["a"]))
        #expect(AgentOffer.answersOnly("b", hasDialect: true, writers: ["a"]))
    }
}
