import HaloCore
import Testing

@Suite struct HubRepositoryTests {
    @Test func acceptsAnOrdinaryName() {
        #expect(HubRepository.isValid("mlx-community/Qwen3.5-4B-MLX-4bit"))
        #expect(HubRepository.isValid("example-labs/Example-9B-4bit"))
        #expect(HubRepository.isValid("_example/_model_"))
    }

    @Test func refusesTheWrongNumberOfSlashes() {
        #expect(!HubRepository.isValid("Example-9B-4bit"))
        #expect(!HubRepository.isValid("example-labs/sub/Example-9B"))
        #expect(!HubRepository.isValid("example-labs/"))
        #expect(!HubRepository.isValid("/Example-9B"))
        #expect(!HubRepository.isValid(""))
    }

    @Test func refusesTraversalAndDoubleDash() {
        #expect(!HubRepository.isValid("example-labs/.."))
        #expect(!HubRepository.isValid("../example/model"))
        #expect(!HubRepository.isValid("example-labs/a..b"))
        // A double dash is how the Hub cache spells a slash, so it can never be part of a name.
        #expect(!HubRepository.isValid("example-labs/a--b"))
        #expect(!HubRepository.isValid("models--example/model"))
    }

    @Test func refusesEdgesAndStrangeCharacters() {
        #expect(!HubRepository.isValid("example-labs/-model"))
        #expect(!HubRepository.isValid("example-labs/model-"))
        #expect(!HubRepository.isValid("example-labs/.model"))
        #expect(!HubRepository.isValid("example labs/model"))
        #expect(!HubRepository.isValid("example-labs/mödel"))
        #expect(!HubRepository.isValid("example-labs/mo\u{0}del"))
    }

    @Test func refusesANameOverNinetySixCharacters() {
        let ninetySix = String(repeating: "a", count: 96)
        #expect(HubRepository.isValid("example-labs/\(ninetySix)"))
        #expect(!HubRepository.isValid("example-labs/\(ninetySix)a"))
        #expect(!HubRepository.isValid("\(ninetySix)a/model"))
    }

    @Test func parseTrimsSpaces() {
        #expect(HubRepository.parse("  example-labs/Example-9B-4bit\n") == "example-labs/Example-9B-4bit")
        #expect(HubRepository.parse("   ") == nil)
        #expect(HubRepository.parse("not a model") == nil)
    }

    @Test func parseAcceptsAPastedLink() {
        #expect(
            HubRepository.parse("https://huggingface.co/example-labs/Example-9B-4bit")
                == "example-labs/Example-9B-4bit")
        #expect(
            HubRepository.parse("https://huggingface.co/example-labs/Example-9B-4bit/tree/main")
                == "example-labs/Example-9B-4bit")
        #expect(
            HubRepository.parse("https://huggingface.co/example-labs/Example-9B-4bit/blob/main/config.json")
                == "example-labs/Example-9B-4bit")
        #expect(
            HubRepository.parse("https://huggingface.co/example-labs/Example-9B-4bit/?doi=true#files")
                == "example-labs/Example-9B-4bit")
        #expect(HubRepository.parse("https://HuggingFace.co/example-labs/Example-9B") == "example-labs/Example-9B")
        // Copied without its scheme, as some browsers show it.
        #expect(HubRepository.parse("huggingface.co/example-labs/Example-9B/tree/main") == "example-labs/Example-9B")
        #expect(HubRepository.parse("huggingface.co/example-labs") == nil)
    }

    @Test func parseRefusesAnotherHost() {
        #expect(HubRepository.parse("https://example.com/example-labs/Example-9B-4bit") == nil)
        #expect(HubRepository.parse("https://huggingface.co.example.com/example-labs/Example-9B") == nil)
        #expect(HubRepository.parse("ftp://huggingface.co/example-labs/Example-9B") == nil)
        #expect(HubRepository.parse("https://user:pass@huggingface.co/example-labs/Example-9B") == nil)
        #expect(HubRepository.parse("https://huggingface.co/example-labs") == nil)
    }

    @Test func nameDropsThePublisherAndTheCommit() {
        let commit = String(repeating: "a", count: 40)
        #expect(HubRepository.name(ofModelID: "example-labs/Example-9B-4bit@\(commit)") == "Example-9B-4bit")
        #expect(HubRepository.name(ofModelID: "mlx-community/Qwen3.5-9B-4bit") == "Qwen3.5-9B-4bit")
        #expect(HubRepository.name(ofModelID: "Qwen3.5-9B-4bit") == "Qwen3.5-9B-4bit")
        #expect(HubRepository.name(ofModelID: "") == "")
    }

    @Test func modelIDAndRepositoryRoundTrip() {
        let commit = String(repeating: "b", count: 40)
        let id = HubRepository.modelID(repository: "example-labs/Example-9B-4bit", revision: commit)
        #expect(id == "example-labs/Example-9B-4bit@\(commit)")
        #expect(HubRepository.repository(ofModelID: id) == "example-labs/Example-9B-4bit")
        #expect(HubRepository.repository(ofModelID: "mlx-community/Qwen3.5-9B-4bit") == "mlx-community/Qwen3.5-9B-4bit")
    }

    @Test func isLowerHexChecksLengthAndCase() {
        #expect(HubRepository.isLowerHex(String(repeating: "0", count: 40), length: 40))
        #expect(!HubRepository.isLowerHex(String(repeating: "A", count: 40), length: 40))
        #expect(!HubRepository.isLowerHex(String(repeating: "0", count: 39), length: 40))
        #expect(!HubRepository.isLowerHex("main", length: 40))
    }
}
