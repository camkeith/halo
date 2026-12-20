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
    var table: Bool?
    var expectedRoute: String?

    static let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    static func read(_ name: String) throws -> [CommandCase] {
        let file = root.appending(path: "Evals/command-mode/\(name).jsonl")
        return try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
            .map { try JSONDecoder().decode(CommandCase.self, from: Data($0.utf8)) }
    }

    /// Why the result is not what was asked for; nil when it is.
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

@Suite struct CommandCaseTests {
    @Test func theCasesAreComplete() throws {
        let edits = try CommandCase.read("edit")
        let texts = try CommandCase.read("write")
        let routes = try CommandCase.read("router")
        #expect(edits.count == 12 && texts.count == 12 && routes.count == 28)
        #expect(texts.filter { $0.table == true }.count == 6)
        #expect(Set((edits + texts + routes).map(\.id)).count == 52)
        #expect(routes.allSatisfy { ["EDIT", "ASK"].contains($0.expectedRoute) })
        #expect((edits + texts).allSatisfy { $0.required != nil && $0.forbidden != nil })
        // The texts tell a change that was not made; splitting a sentence shows only as an unchanged reply.
        #expect(edits.filter { $0.problem($0.original) == nil }.map(\.id) == ["edit-unicode-names"])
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
            var firstWords: [Double] = []
            var hundredWords: [Double] = []
            for (item, kind) in cases {
                let job = CommandJob(kind: kind, source: item.original, instruction: item.instruction)
                let ticks = AskRealModelTests.Ticks()
                let start = ContinuousClock.now
                let reply = try await manager.generate(CommandPrompt.request(for: job)) { event in
                    if case .text = event { ticks.record() }
                }
                let seconds = AskRealModelTests.seconds(.now - start)
                let first = AskRealModelTests.seconds((ticks.all.first ?? .now) - start)
                let outcome = CommandGuard.check(
                    job, reply: reply.text, finish: reply.finish, maximumBytes: 65_536)
                report += "\n## \(item.id)\n\nCommand: \(item.instruction)\n\n"
                // The raw reply too, so a later guard can rescore it without a model; four backticks, because a reply
                // may hold a code fence.
                report +=
                    "Source:\n\n\(item.original)\n\nReply (\(reply.finish)):\n\n````\n\(reply.text)\n````\n\nResult:\n\n"
                var verdict = "usable"
                if case .review(let text, let warnings) = outcome {
                    if let problem = item.problem(text) { verdict = problem }
                    firstWords.append(first)
                    let words = text.split(whereSeparator: \.isWhitespace).count
                    if words > 0 { hundredWords.append((seconds - first) * 100 / Double(words)) }
                    report += "\(text)\n\nWarnings: \(warnings.map { "\($0)" }.joined(separator: "; "))\n"
                } else {
                    verdict = "\(outcome)"
                    report += "(rejected)\n"
                }
                if verdict == "usable" { usable += 1 }
                report += "\nCheck: \(verdict). First words \(first) s, all \(seconds) s.\n"
            }
            func median(_ values: [Double]) -> Double { values.isEmpty ? 0 : values.sorted()[values.count / 2] }
            let line =
                "commands model=\(spec.id) usable=\(usable)/\(cases.count) firstWords=\(median(firstWords)) hundredWords=\(median(hundredWords))"
            print(line)
            report += "\n\(line)\n"
            let name = spec.id.replacingOccurrences(of: "/", with: "-")
            try report.write(to: folder.appending(path: "\(name).md"), atomically: true, encoding: .utf8)
            #expect(usable >= 23, "\(spec.id)")
        }
    }
}
