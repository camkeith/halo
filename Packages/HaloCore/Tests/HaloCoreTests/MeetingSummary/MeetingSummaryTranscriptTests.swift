import Foundation
import Testing

@testable import HaloCore

/// The two transcripts of the independent review (Evals/meeting-summary) with what the real models wrote about them.
/// Every line the models got wrong has to go even when the second request approves of everything.
@Suite struct MeetingSummaryTranscriptTests {
    private struct Fixture: Decodable {
        var title: String
        var date: String
        var me: String
        var lines: [String]
    }

    private static let root = (0..<6).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }
        .appending(path: "Evals/meeting-summary")

    private func summary(of set: String, by model: String) async throws -> [MeetingSummaryLineDraft] {
        let fixture = try JSONDecoder().decode(
            Fixture.self, from: Data(contentsOf: Self.root.appending(path: "\(set).json")))
        let written = try String(contentsOf: Self.root.appending(path: "recorded/\(set)-\(model).txt"), encoding: .utf8)
        let turns = fixture.lines.enumerated().map { index, line in
            let parts = line.split(separator: ":", maxSplits: 1)
            return MeetingSummaryTurn(
                id: "s\(index + 1)", track: parts[0] == fixture.me ? .me : .others, startMs: index * 5_000,
                endMs: index * 5_000 + 4_000, text: parts[1].trimmingCharacters(in: .whitespaces))
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let start = try #require(ISO8601DateFormatter().date(from: fixture.date))
        return try await MeetingSummaryWriter { messages, _ in
            let isReview = messages.first?.content == MeetingSummaryPrompt.reviewSystem
            let approval = (1...40).map { "{\"note\":\($0),\"ok\":true}" }.joined(separator: "\n")
            return LLMResult(text: isReview ? approval : written, finish: .stop, stats: LLMStats(modelID: model))
        }.write(
            .init(
                turns: turns, title: fixture.title, othersName: nil, startedAt: start, language: "en",
                calendar: calendar), template: .general
        ).lines
    }

    private func tasks(_ lines: [MeetingSummaryLineDraft]) -> [String] {
        lines.filter { $0.kind == .action }.map {
            [$0.text, $0.owner ?? "nobody", $0.duePhrase ?? "no date", $0.dueDay ?? "no day"].joined(separator: " | ")
        }
    }

    @Test(arguments: ["qwen3.5-4b", "qwen3.5-9b"]) func theVendorMeeting(model: String) async throws {
        let lines = try await summary(of: "vendor", by: model)
        // Not the budget, the press release or the roadmap, and "next Friday" or a day that may be today stays a phrase.
        #expect(
            tasks(lines)
                == [
                    "Send the signed contract to you | nobody | by Friday | 2026-12-18",
                    model == "qwen3.5-4b" ? "Stop the weekly email to the beta list | Me | no date | no day" : nil,
                    "Send the slides to Tom | nobody | by Wednesday | no day",
                    model == "qwen3.5-4b"
                        ? "Review the crash reports and test plan | Me | next Friday | no day"
                        : "Review the crash reports and the test plan | Me | next Friday | no day",
                ].compactMap(\.self))
        #expect(!lines.contains { $0.text.contains("Marcus will") || $0.text.contains("Ship the beta on Friday") })
    }

    @Test(arguments: ["qwen3.5-4b", "qwen3.5-9b"]) func theAccountsMeeting(model: String) async throws {
        let lines = try await summary(of: "accounts", by: model)
        #expect(
            tasks(lines)
                == (model == "qwen3.5-4b"
                    ? [
                        "Send contract to Acme | Me | no date | no day",
                        "Send contract to Globex | Me | no date | no day",
                        "Book venue for March | Me | no date | no day",
                        "Call Jon about discount for Acme | nobody | no date | no day",
                        "Send usage numbers for Acme | nobody | no date | no day",
                    ]
                    : [
                        "Call Jon about the discount for Acme | nobody | no date | no day",
                        "Send usage numbers for Acme | nobody | before Thursday | 2026-12-17",
                    ]))
        // Dana promised none of it, and the case study was done.
        #expect(!lines.contains { $0.text.contains("Dana") || $0.text.contains("draft") })
        #expect(!lines.contains { $0.text.localizedCaseInsensitiveContains("thousand") })
    }
}
