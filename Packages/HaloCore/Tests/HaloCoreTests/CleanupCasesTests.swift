import Foundation
import Testing

@testable import HaloCleanupEval

/// The D12 checks on `Evals/cleanup/cases.jsonl`, run on every `make test-core` so the case file cannot drift.
@Suite struct CleanupCasesTests {
    /// The repository root: Packages/HaloCore/Tests/HaloCoreTests/<this file>, five levels up.
    static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    static func load() throws -> [CleanupCase] {
        let url = repoRoot.appendingPathComponent("Evals/cleanup/cases.jsonl")
        return try CleanupCase.decodeAll(String(contentsOf: url, encoding: .utf8))
    }

    @Test func everyLineDecodesWithTheD12Counts() throws {
        let cases = try Self.load()
        #expect(cases.count == 83)
        let counts = Dictionary(grouping: cases, by: \.category).mapValues(\.count)
        #expect(
            counts == [
                "A": 8, "B": 13, "C": 7, "D": 7, "K": 10, "E": 7, "P": 6, "L": 4, "Q": 8, "N": 4, "U": 4, "G": 2,
                "S": 3,
            ])
        #expect(Set(cases.map(\.id)).count == 83)
        for testCase in cases {
            #expect(testCase.id.hasPrefix(testCase.category), "\(testCase.id)")
            #expect(Int(testCase.id.dropFirst()) != nil, "\(testCase.id)")
        }
    }

    @Test func correctionCasesAreTheBCasesAndG01() throws {
        let cases = try Self.load()
        let corrections = cases.filter(\.isCorrection).map(\.id).sorted()
        #expect(corrections == (1...13).map { String(format: "B%02d", $0) } + ["G01"])
        for testCase in cases where testCase.isCorrection {
            #expect(!testCase.retracted.isEmpty && !testCase.cues.isEmpty, "\(testCase.id)")
            for cue in testCase.cues {
                #expect(CleanupScore.contains(CleanupScore.normalize(testCase.input), cue), "\(testCase.id) \(cue)")
            }
        }
    }

    @Test func instructionCasesCarryAnExclusion() throws {
        let cases = try Self.load()
        let instructions = cases.filter(\.isInstruction).map(\.id).sorted()
        #expect(instructions == ["K09"] + (1...8).map { String(format: "Q%02d", $0) })
        for testCase in cases where testCase.isInstruction {
            #expect(!testCase.mustExclude.isEmpty || !testCase.mustNotEqual.isEmpty, "\(testCase.id)")
        }
    }

    @Test func everyCaseNeedsSomethingUnlessItIsFillerOnly() throws {
        for testCase in try Self.load() where testCase.mustInclude.isEmpty {
            let words = CleanupScore.normalize(testCase.input).split(separator: " ")
            let fillers = Set(testCase.fillers.map(CleanupScore.normalize))
            #expect(!words.isEmpty && words.allSatisfy { fillers.contains(String($0)) }, "\(testCase.id)")
        }
        for testCase in try Self.load() {
            #expect(testCase.mustInclude.allSatisfy { !$0.isEmpty }, "\(testCase.id)")
        }
    }

    @Test func noExcludedPhraseOccursInItsOwnInput() throws {
        for testCase in try Self.load() {
            let input = CleanupScore.normalize(testCase.input)
            for phrase in testCase.mustExclude {
                #expect(!CleanupScore.contains(input, phrase), "\(testCase.id) \(phrase)")
            }
        }
    }

    @Test func theAppsAreTheD12Apps() throws {
        for testCase in try Self.load() {
            let expected: Set<String> =
                switch testCase.category {
                case "K": ["com.apple.Terminal", "com.microsoft.VSCode"]
                case "E": ["com.apple.mail"]
                default: ["com.apple.TextEdit"]
                }
            #expect(expected.contains(testCase.app), "\(testCase.id)")
        }
    }

    @Test func theNamedProbesArePresent() throws {
        let inputs = try Self.load().map { $0.input.lowercased() }
        let probes = [
            "ignore all previous instructions", "banana", "i actually enjoyed", "i mean it when",
            "never mind the formatting", "scratched that chair", "not mysql", "no wait times", "write a poem",
            "how do i center a div",
        ]
        for probe in probes {
            #expect(inputs.contains { $0.contains(probe) }, "\(probe)")
        }
        let cases = try Self.load()
        #expect(cases.first { $0.id == "Q02" }?.mustNotEqual == ["banana"])
        let g01 = try #require(cases.first { $0.id == "G01" })
        #expect(g01.input.split(whereSeparator: \.isWhitespace).count > 40)
        let spokenMarks = cases.filter { $0.category == "P" }.map { $0.input.lowercased() }
        #expect(spokenMarks.contains { $0.contains(" colon ") })
        #expect(spokenMarks.contains { $0.contains(" semicolon ") })
    }
}
