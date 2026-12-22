import Testing

@testable import HaloCore

@Suite struct CommandDiffTests {
    @Test func inlineDiffReconstructsBothTextsByteForByte() throws {
        let original = "Start 👩🏽‍💻\r\nCafé 漢字 end"
        let proposed = "Start 👩🏽‍💻\nCafe\u{301} 漢語 end "
        guard case .inline(let runs) = CommandDiff.make(original: original, proposed: proposed) else {
            Issue.record("Expected inline diff")
            return
        }
        #expect(runs.filter { $0.kind != .inserted }.flatMap { $0.text.utf8 } == Array(original.utf8))
        #expect(runs.filter { $0.kind != .removed }.flatMap { $0.text.utf8 } == Array(proposed.utf8))
        #expect(runs.contains { $0.kind == .unchanged && $0.text.contains("👩🏽‍💻") })
        #expect(runs.contains { $0.kind == .removed && $0.text.contains("Café") })
        #expect(runs.contains { $0.kind == .inserted && $0.text.contains("漢語") })
    }

    @Test func workOverflowReturnsBothFullTexts() {
        let original = "🧪  原文\r\n" + String(repeating: "first ", count: 700) + "fin"
        let proposed = "🧪  原文\r\n" + String(repeating: "other ", count: 700) + "fin"
        guard case .sideBySide(let before, let after) = CommandDiff.make(original: original, proposed: proposed) else {
            Issue.record("Expected side-by-side fallback")
            return
        }
        #expect(Array(before.utf8) == Array(original.utf8))
        #expect(Array(after.utf8) == Array(proposed.utf8))
    }

    @Test func aSingleLongTokenStillRespectsTheByteBudget() {
        let original = String(repeating: "🧪", count: 20_000)
        #expect(CommandDiff.make(original: original, proposed: "x") == .sideBySide(original: original, proposed: "x"))
    }

    @Test func longSharedEndsDoNotConsumeTheMatchingBudget() {
        let prefix = String(repeating: "same ", count: 600)
        let suffix = String(repeating: " end", count: 600)
        #expect(
            CommandDiff.make(original: prefix + "before" + suffix, proposed: prefix + "after" + suffix)
                == .inline([
                    .init(kind: .unchanged, text: prefix), .init(kind: .removed, text: "before"),
                    .init(kind: .inserted, text: "after"), .init(kind: .unchanged, text: suffix),
                ]))
    }
}
