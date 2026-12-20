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

    /// `refs` is the recorded answer to the request for missing line numbers.
    private func summary(
        of set: String, by model: String, refs: String? = nil
    ) async throws -> [MeetingSummaryLineDraft] {
        func recorded(_ name: String) throws -> String {
            try String(contentsOf: Self.root.appending(path: "recorded/\(name).txt"), encoding: .utf8)
        }
        return try await summary(
            of: set, written: recorded("\(set)-\(model)"), numbers: refs.map(recorded) ?? "")
    }

    private func summary(
        of set: String, written: String, numbers: String
    ) async throws -> [MeetingSummaryLineDraft] {
        let fixture = try JSONDecoder().decode(
            Fixture.self, from: Data(contentsOf: Self.root.appending(path: "\(set).json")))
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
            let isForRefs = messages.last?.content.hasPrefix(MeetingSummaryPrompt.refsOnly) == true
            let approval = (1...40).map { "{\"note\":\($0),\"ok\":true}" }.joined(separator: "\n")
            return LLMResult(
                text: isReview ? approval : isForRefs ? numbers : written, finish: .stop,
                stats: LLMStats(modelID: "m"))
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

    /// Qwen4 wrote its topics without line numbers here, and repeated them word for word with the numbers when asked.
    @Test func topicsWithoutLineNumbersAreShown() async throws {
        func topics(_ refs: String?) async throws -> [String] {
            try await summary(of: "short", by: "qwen4-4bit", refs: refs).filter { $0.kind == .topic }.compactMap(
                \.heading)
        }
        // Seven of nine asked which plan to choose; that they could not say what the bigger one was for is wrong.
        #expect(
            try await topics("short-qwen4-4bit-refs")
                == ["Sign-up page", "Support inbox", "Performance on old laptop", "Interviews"])
        #expect(try await topics(nil).isEmpty)
    }

    /// Qwen4 wrote this too. The fix was shipped "yesterday afternoon", and "Sunday" is said in line 28 about something
    /// else. A number that shares one stray word with the line must not lend it that word.
    @Test(arguments: ["[4]", "[4,28]", "[28,4,6]", "[28]"]) func aDayFromAnotherSubjectIsNoProof(refs: String)
        async throws
    {
        let opening = #"{"kind":"overview","text":"The sign-up page went live on Saturday.","refs":[4]}"#
        let text =
            "A fix for the phone form was shipped on Sunday and has been clean since. Three people had written in about the issue and all were already answered."
        let lines = try await summary(
            of: "short",
            written: opening + "\n" + #"{"kind":"topic","heading":"Sign-up page","text":"\#(text)"}"#,
            numbers: #"{"kind":"topic","heading":"Sign-up page","text":"\#(text)","refs":\#(refs)}"#)
        #expect(lines.map(\.kind) == [.overview])
    }
}
