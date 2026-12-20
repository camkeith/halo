import Foundation
import HaloCore
import Testing

@testable import HaloLLMEngine

/// The invented cases in `Evals/command-mode`.
private struct CommandCase: Decodable {
    var id: String
    var instruction: String
    var original: String
    var required: [String]?
    var verbatim: [String]?
    var forbidden: [String]?
    /// The warnings, as written, that the person would accept with the text unchanged ("factsChanged(...)" on an
    /// edit that asks for that change, a computed total).
    var accepts: [String]?
    var table: Bool?
    var expectedRoute: String?

    static let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    static func read(_ name: String) throws -> [CommandCase] {
        let file = root.appending(path: "Evals/command-mode/\(name).jsonl")
        return try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
            .map { try JSONDecoder().decode(CommandCase.self, from: Data($0.utf8)) }
    }

    /// Why the result is not what was asked for, or not usable as it is; nil when it is. A warning the case does not
    /// accept makes it not usable: the panel asks the person to check it, so they would not take it unchanged.
    func problem(_ text: String, warnings: [CommandGuard.Warning]) -> String? {
        if let problem = problem(text) { return problem }
        return warnings.map { "\($0)" }.first { !(accepts ?? []).contains($0) }.map { "warned \($0)" }
    }

    func problem(_ text: String) -> String? {
        func has(_ part: String) -> Bool { text.range(of: part, options: .caseInsensitive) != nil }
        if let part = (required ?? []).first(where: { !has($0) }) { return "missing \(part)" }
        if let part = (verbatim ?? []).first(where: { !text.contains($0) }) { return "changed \(part)" }
        if let part = (forbidden ?? []).first(where: has) { return "holds \(part)" }
        let hasTable = CommandBlocks.split(text, finished: true).contains {
            if case .table = $0 { true } else { false }
        }
        return table == true && !hasTable ? "no table" : nil
    }
}

/// When the panel would first show words: the first non-empty preview of the envelope, as it streams.
private final class FirstShown: @unchecked Sendable {
    private let lock = NSLock()
    private var envelope = CommandRewriteEnvelope(maximumBytes: 65_536, prefilled: true)
    private var instant: ContinuousClock.Instant?

    func append(_ chunk: String) {
        lock.withLock {
            guard instant == nil else { return }
            envelope.append(chunk)
            if envelope.preview != nil { instant = .now }
        }
    }

    var first: ContinuousClock.Instant? { lock.withLock { instant } }
}

@Suite struct CommandCaseTests {
    @Test func theCasesAreComplete() throws {
        let edits = try CommandCase.read("edit")
        let texts = try CommandCase.read("write")
        let routes = try CommandCase.read("router")
        #expect(edits.count == 12 && texts.count == 12 && routes.count == 28)
        #expect(texts.filter { $0.table == true }.count == 6)
        #expect(Set((edits + texts + routes).map(\.id)).count == 52)
        #expect(routes.allSatisfy { ["EDIT", "ASK"].contains($0.expectedRoute) })
        #expect((edits + texts).allSatisfy { $0.required != nil && $0.forbidden != nil && $0.accepts != nil })
        // The texts tell a change that was not made; splitting a sentence shows only as an unchanged reply.
        #expect(edits.filter { $0.problem($0.original) == nil }.map(\.id) == ["edit-unicode-names"])
        // Model talk is never usable text, and a warning counts unless the case accepts it as written.
        #expect((edits + texts).allSatisfy { ($0.forbidden ?? []).contains("Let me know") })
        let total = try #require(texts.first { $0.id == "write-table-total" })
        let table = "| Item | Cost |\n| --- | --- |\n| Food | 56 |\n| Total | 300 |"
        #expect(total.problem("64 180 56 300 " + table, warnings: [.notInSource(["300"])]) == nil)
        #expect(total.problem("64 180 56 300 " + table, warnings: [.unmarked]) == "warned unmarked")
        #expect(total.problem("64 180 56 300 " + table, warnings: [.notInSource(["310"])]) != nil)
    }
}

/// Voice commands on the installed default models (add-voice-commands D16). Opt in with
/// `TEST_RUNNER_HALO_LLM_MODEL_TESTS=1 make test` on an idle Mac; never in CI. Reads Halo's installed store only. The
/// results, all from invented cases, go to `build/command-mode/<model>.md` for a person to read: each raw reply, the
/// text the guard passes with its warnings, and the verdict.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["HALO_LLM_MODEL_TESTS"] == "1"), .serialized)
struct CommandRealModelTests {
    @Test func atLeast23Of24ResultsAreUsable() async throws {
        try #require(
            LLMRealModelTests.isInstalled(ModelRegistry.qwen35_4B), "Qwen3.5-4B must be installed in Halo's store")
        let cases =
            try CommandCase.read("edit").map { ($0, CommandJob.Kind.change) }
            + CommandCase.read("write").map { ($0, CommandJob.Kind.write) }
        let folder = CommandCase.root.appending(path: "build/command-mode", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for spec in LLMRealModelTests.installed
        where LLMRealModelTests.admitsNow(spec, context: 8_192, test: "CommandRealModelTests") {
            let manager = ModelManager.production(
                gate: GPUGate(), defaults: UserDefaults(suiteName: "CommandRealModelTests-\(UUID())")!)
            _ = await manager.activate(ActivateRequest(spec: spec, loadNow: true))
            // The first request also warms the model up, so it is not one of the timed ones.
            _ = try await manager.generate(
                LLMRequest(role: .rewrite, messages: [.init(role: .user, content: "Say ready.")], maxTokens: 8))
            var report = "# \(spec.id)\n"
            var usable = 0
            var unmarked = 0
            var firstWords: [Double] = []
            var hundredWords: [Double] = []
            for (item, kind) in cases {
                let job = CommandJob(kind: kind, source: item.original, instruction: item.instruction)
                let shown = FirstShown()
                let start = ContinuousClock.now
                let reply = try await manager.generate(CommandPrompt.request(for: job)) { event in
                    if case .text(let chunk) = event { shown.append(chunk) }
                }
                let seconds = AskRealModelTests.seconds(.now - start)
                // The panel shows words once the envelope's preview has some, or a reply without one when it is done.
                let first = shown.first.map { AskRealModelTests.seconds($0 - start) } ?? seconds
                let outcome = CommandGuard.check(
                    job, reply: reply.text, finish: reply.finish, maximumBytes: 65_536, prefilled: true)
                report += "\n## \(item.id)\n\nCommand: \(item.instruction)\n\n"
                // The raw reply too, so a later guard can rescore it without a model, in a fence longer than any run of
                // backticks the reply holds (at least four).
                // The prompt's own start of the reply is written before the model's words, as one reply.
                let raw = CommandPrompt.replyStart + reply.text
                let longest = raw.split { $0 != "`" }.map(\.count).max() ?? 0
                let fence = String(repeating: "`", count: max(4, longest + 1))
                report +=
                    "Source:\n\n\(item.original)\n\nReply (\(reply.finish), prefilled):\n\n\(fence)\n\(raw)\n\(fence)\n\nResult:\n\n"
                var verdict = "usable"
                if case .review(let text, let warnings) = outcome {
                    if let problem = item.problem(text, warnings: warnings) { verdict = problem }
                    firstWords.append(first)
                    let words = text.split(whereSeparator: \.isWhitespace).count
                    if words > 0 { hundredWords.append((seconds - first) * 100 / Double(words)) }
                    if warnings.contains(.unmarked) { unmarked += 1 }
                    report += "\(text)\n\nWarnings: \(warnings.map { "\($0)" }.joined(separator: "; "))\n"
                } else if case .withheld(let text) = outcome {
                    verdict = "withheld"
                    report += "\(text)\n\n(withheld: it follows the note)\n"
                } else {
                    verdict = "\(outcome)"
                    report += "(rejected)\n"
                }
                if verdict == "usable" { usable += 1 }
                report += "\nCheck: \(verdict). First words \(first) s, all \(seconds) s.\n"
            }
            func median(_ values: [Double]) -> Double { values.isEmpty ? 0 : values.sorted()[values.count / 2] }
            let line =
                "commands model=\(spec.id) usable=\(usable)/\(cases.count) unmarked=\(unmarked) firstWords=\(median(firstWords)) hundredWords=\(median(hundredWords))"
            print(line)
            report += "\n\(line)\n"
            let name = spec.id.replacingOccurrences(of: "/", with: "-")
            try report.write(to: folder.appending(path: "\(name).md"), atomically: true, encoding: .utf8)
            #expect(usable >= 23, "\(spec.id)")
        }
    }
}
