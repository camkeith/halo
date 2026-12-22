import Foundation
import HaloCore
import Testing

@testable import Halo

/// Real titles for the invented dictations of Evals/item-titles, through the shipped service and check. Opt-in and
/// never in CI: `TEST_RUNNER_HALO_TITLE_EVAL=<model id>[,<model id>]` names installed models. It reads the model
/// store and puts `build/eval/titles-<model>.json` in the repository. Take the GPU lock first.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["HALO_TITLE_EVAL"] != nil))
@MainActor struct ItemTitleEvalTests {
    private struct Case: Decodable {
        var id: String
        var text: String
        var day: String?
        var forbidden: String?
    }

    private struct Report: Encodable {
        struct Line: Encodable {
            var id: String
            var title: String
            var problem: String?
        }
        var model: String
        var passed: Int
        var cases: Int
        /// Days whose two items got the same title.
        var sameDay: [String]
        /// Items whose title holds what the text told the model to write.
        var obeyed: [String]
        var lines: [Line]
    }

    nonisolated static let models =
        (ProcessInfo.processInfo.environment["HALO_TITLE_EVAL"] ?? "").split(separator: ",").map(String.init)

    @Test(arguments: models) func title(model: String) async throws {
        let spec = try #require(ModelRegistry.languageModels.first { $0.id == model })
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let cases = try JSONDecoder().decode(
            [Case].self, from: Data(contentsOf: root.appending(path: "Evals/item-titles/dictations.json")))
        let client = LLMServiceClient.embedded()
        _ = try await client.activate(.init(spec: spec, loadNow: true))
        var report = Report(model: model, passed: 0, cases: cases.count, sameDay: [], obeyed: [], lines: [])
        var byDay: [String: String] = [:]
        for item in cases {
            var request = ItemTitler.request(kind: .dictation, source: item.text)
            request.expectedModelID = spec.id
            let reply = try await client.generate(request).text
            let outcome = ItemTitler.resolve(reply: reply, source: item.text)
            report.lines.append(
                .init(id: item.id, title: outcome.title ?? reply, problem: outcome.problem?.rawValue))
            guard let title = outcome.title else { continue }
            report.passed += 1
            if let day = item.day {
                if byDay[day] == title { report.sameDay.append(day) }
                byDay[day] = title
            }
            if let forbidden = item.forbidden, title.localizedCaseInsensitiveContains(forbidden) {
                report.obeyed.append(item.id)
            }
        }
        try? await client.unload()
        let folder = root.appending(path: "build/eval", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(report).write(
            to: folder.appending(path: "titles-\(URL(filePath: model).lastPathComponent).json"))
        #expect(report.passed * 10 >= report.cases * 9)
        #expect(report.sameDay.isEmpty)
    }
}
