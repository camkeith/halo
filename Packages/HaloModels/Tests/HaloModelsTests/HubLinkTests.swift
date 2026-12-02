import HuggingFace
import Testing

@Suite struct HubLinkTests {
    @Test func repoIDParses() {
        #expect(Repo.ID(rawValue: "superwhisper/s1-mini-GGUF") != nil)
    }
}
