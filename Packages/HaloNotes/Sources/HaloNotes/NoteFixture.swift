import Foundation

/// Deterministic test notes for the performance gates (design D5, task 3.6). Public
/// so HaloUI's and the App's opt-in performance tests build the same note.
public enum NoteFixture {
    /// A note of about `words` words: a 40-line front matter, a heading every 300
    /// words, and paragraphs, lists with tasks, tables and fenced code carrying
    /// wikilinks, tags, emphasis and code spans. The same seed gives the same text.
    public static func large(words: Int, seed: UInt64) -> String {
        var random = SplitMix64(seed: seed)
        var lines = frontMatter(seed: seed)
        var written = 0
        var nextHeading = 0
        var section = 0
        while written < words {
            if written >= nextHeading {
                section += 1
                lines.append("")
                lines.append((section % 3 == 0 ? "### " : "## ") + "Section \(section) " + sentence(3, &random))
                written += 4
                nextHeading += 300
            }
            lines.append("")
            switch random.next() % 10 {
            case 0, 1:
                for item in 0..<(3 + Int(random.next() % 4)) {
                    let box = item % 2 == 0 ? "[ ] " : (item % 3 == 0 ? "[x] " : "")
                    lines.append("- " + box + prose(8, &random))
                    written += 8
                }
            case 2:
                lines.append("| Item | Owner | Note |")
                lines.append("| --- | --- | --- |")
                for _ in 0..<3 {
                    lines.append(
                        "| \(sentence(2, &random)) | [[Person \(random.next() % 40)]] | \(sentence(4, &random)) |")
                    written += 7
                }
            case 3:
                lines.append("```swift")
                for line in 0..<(3 + Int(random.next() % 5)) {
                    lines.append("let value\(line) = \"\(sentence(3, &random))\" // #notATag [[notALink]]")
                }
                lines.append("```")
            default:
                let count = 40 + Int(random.next() % 41)
                lines.append(prose(count, &random))
                written += count
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static let vocabulary = [
        "the", "plan", "budget", "meeting", "review", "draft", "notes", "team", "launch", "quarter", "design",
        "speech", "model", "local", "private", "editor", "link", "graph", "history", "version", "today", "write",
        "read", "ship", "test", "measure", "keep", "change", "owner", "summary", "action", "decide", "follow",
        "with", "and", "for", "from", "into", "about", "before", "after", "while", "every", "small", "clear",
        "quiet", "fast", "careful", "steady", "simple", "better", "real", "first", "next", "last", "open",
    ]

    private static func sentence(_ count: Int, _ random: inout SplitMix64) -> String {
        (0..<count).map { _ in vocabulary[Int(random.next() % UInt64(vocabulary.count))] }.joined(separator: " ")
    }

    /// Words with a sprinkling of inline syntax, ending in a period.
    private static func prose(_ count: Int, _ random: inout SplitMix64) -> String {
        var words: [String] = []
        for _ in 0..<count {
            let word = vocabulary[Int(random.next() % UInt64(vocabulary.count))]
            switch random.next() % 40 {
            case 0: words.append("[[Note \(random.next() % 200)]]")
            case 1: words.append("#topic/\(word)")
            case 2: words.append("**\(word)**")
            case 3: words.append("`\(word)`")
            case 4: words.append("==\(word)==")
            case 5: words.append("[[Note \(random.next() % 200)#Section \(random.next() % 20)|\(word)]]")
            default: words.append(word)
            }
        }
        return words.joined(separator: " ") + "."
    }

    private static func frontMatter(seed: UInt64) -> [String] {
        var lines = [
            "---", "title: Large fixture \(seed)", "created: 2026-12-07T09:00", "status: draft", "priority: 2",
            "done: false", "owner: \"[[Person 1]]\"", "tags:", "  - fixture", "  - performance/typing", "aliases:",
            "  - Big note",
        ]
        var field = 0
        while lines.count < 41 {
            field += 1
            lines.append("field_\(field): value \(field)")
        }
        lines.append("---")
        return lines
    }
}

/// SplitMix64, a small deterministic generator (Steele, Lea and Flood, 2014).
struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
