import Foundation
import Testing

@Suite struct AsrCleanupReportTests {
    @Test func earningsCallsKeepRouteScoresButNotClipRegressions() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let bench = root.appending(path: "Evals/asr-bench")
        let fixtures = bench.appending(path: "testdata")
        let files = FileManager.default
        let run = files.temporaryDirectory.appending(path: "halo-asr-report-\(UUID().uuidString)")
        try files.copyItem(at: fixtures.appending(path: "run"), to: run)
        defer { try? files.removeItem(at: run) }

        let output = Pipe()
        let scorer = Process()
        scorer.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        scorer.arguments = [
            "-I", bench.appending(path: "bench.py").path, "score", run.path,
            "--data", fixtures.appending(path: "data").path,
            "--leaderboard", fixtures.appending(path: "leaderboard.json").path,
        ]
        scorer.standardOutput = output
        try scorer.run()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        scorer.waitUntilExit()
        try #require(scorer.terminationStatus == 0)

        let reportData = try Data(contentsOf: run.appending(path: "report.json"))
        let report = try JSONDecoder().decode(ScoreReport.self, from: reportData)
        let calls = try #require(report.sets["earnings22-chunked"])
        #expect(calls.worse.isEmpty)
        #expect(report.sets["ami-cleaned"]?.worse == ["a2"])
        let attribution = "  cleaned minus raw, points by route: model +16.67, rules -5.56, none -"
        let note =
            "  Earnings-22 is not in the per-clip list of model cleanup regressions over 20 WER points "
            + "because the reference transcripts cover whole calls only."
        #expect(text.contains("\(attribution)\n\(note)"))
    }

    private struct ScoreReport: Decodable {
        struct SetScore: Decodable {
            let worse: [String]
        }
        let sets: [String: SetScore]
    }
}
