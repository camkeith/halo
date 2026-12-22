import Foundation
import HaloCore
import HaloData
import HaloPlatform
import Testing

@testable import Halo

/// Real summaries of synthetic meetings, through the shipped service and checks (Evals/meeting-summary). Opt-in and
/// never in CI: `TEST_RUNNER_HALO_SUMMARY_EVAL=<model id>[,<model id>]` names installed models. It reads the model
/// store, writes a temporary library, and puts `build/eval/summary-<set>-<model>.json` in the repository. Take the
/// GPU lock first.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["HALO_SUMMARY_EVAL"] != nil))
@MainActor struct MeetingSummaryEvalTests {
    private struct Fixture: Decodable {
        struct Item: Decodable {
            var id: String
            var owner: String?
            var due: String?
            var match: [String]
        }
        struct Match: Decodable {
            var id: String
            var match: [String]
        }
        var title: String?
        var date: Date?
        var me: String?
        var lines: [String]?
        var meeting: String?
        var transcript: String?
        var actionItems: [Item]
        var decoys: [Match]
        var decisions: [Match]?
    }

    struct Report: Encodable {
        struct Line: Encodable {
            var kind: String
            var text: String
            var owner: String?
            var due: String?
            var day: String?
            var quotes: [String]
            /// A topic's heading, and where each citation starts on the fixture's clock (400 ms a word), for the
            /// chapter coverage of add-meeting-replay task 3.10.
            var heading: String?
            var starts: [Int]
        }
        var set: String
        var model: String
        var minutes: Double
        var words: Int
        var seconds: Double
        var requests: Int
        var longestRequest: Double
        var promptTokens: Int
        var generatedTokens: Int
        var dropped: Int
        var found: [String]
        var missed: [String]
        var decoysListed: [String]
        /// Action items that match none of the expected ones: a person reads them.
        var otherTasks: [String]
        var wrongOwners: [String]
        var wrongDays: [String]
        var decisionsFound: [String]
        var lines: [Line]
        /// The chapters the topics make (add-meeting-replay D6), and the longest stretch with no topic point in it,
        /// counting from the start and to the end, in milliseconds and as a share of the meeting.
        var chapters: Int
        var meetingMilliseconds: Int
        var longestStretchWithoutTopic: Int
        var longestStretchShare: Double
    }

    /// The chapter count and the longest stretch without a topic point (add-meeting-replay task 3.10).
    static func coverage(_ record: MeetingSummaryRecord, milliseconds: Int) -> (chapters: Int, longest: Int) {
        // A point with no visible heading makes no chapter, so it covers nothing either.
        let points = MeetingChapterMapping.points(record).filter { MeetingChapters.hasVisibleText($0.title) }
        let chapters = MeetingChapters.fromTopics(points, durationMilliseconds: milliseconds).count
        let times = [0] + points.map(\.milliseconds).filter { $0 < milliseconds }.sorted() + [milliseconds]
        return (chapters, zip(times, times.dropFirst()).map { $1 - $0 }.max() ?? 0)
    }

    /// Counts what the service did for one summary.
    private final class Metered: ModelRequestService, @unchecked Sendable {
        let client: LLMServiceClient
        private let lock = NSLock()
        private(set) var stats: [(seconds: Double, stats: LLMStats)] = []
        private(set) var replies: [String] = []
        init(_ client: LLMServiceClient) { self.client = client }
        func activate(_ activation: ActivateRequest) async throws -> SwitchOutcome {
            try await client.activate(activation)
        }
        func cancel(requestID: UUID) async { await client.cancel(requestID: requestID) }
        func generateStreaming(
            _ generation: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void
        ) async throws -> LLMResult {
            let start = ContinuousClock.now
            let result = try await client.generateStreaming(generation, onEvent: onEvent)
            let elapsed = (ContinuousClock.now - start) / .seconds(1)
            lock.withLock {
                stats.append((elapsed, result.stats))
                let stats = result.stats
                replies.append(
                    """
                    finish=\(result.finish.rawValue) seconds=\(elapsed) prompt=\(stats.promptTokens) \
                    generated=\(stats.generatedTokens) load=\(stats.loadMilliseconds) \
                    prefill=\(stats.prefillTokensPerSecond) decode=\(stats.decodeTokensPerSecond) \
                    waits=\(stats.guardWaits) preemptions=\(stats.preemptions)
                    \(result.text)
                    """)
            }
            return result
        }
    }

    nonisolated static let sets = [
        "short", "medium", "long", "vendor", "accounts", "kitchen", "school", "clinic", "podcast", "hiring", "garden",
        "theater", "bakery", "move", "trip",
    ]
    nonisolated static let models =
        (ProcessInfo.processInfo.environment["HALO_SUMMARY_EVAL"] ?? "").split(separator: ",").map(String.init)

    @Test(arguments: models, sets) func summarize(model: String, set: String) async throws {
        if let only = ProcessInfo.processInfo.environment["HALO_SUMMARY_SETS"],
            !only.split(separator: ",").contains(Substring(set))
        {
            return
        }
        let spec = try #require(ModelRegistry.languageModels.first { $0.id == model })
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        func load(_ path: String) throws -> Fixture {
            try decoder.decode(Fixture.self, from: Data(contentsOf: root.appending(path: "Evals/\(path).json")))
        }
        let parts: [Fixture] =
            switch set {
            case "medium": [try load("llm-gate/notes-device")]
            case "long": [try load("llm-gate/notes-device"), try load("llm-gate/notes-reference")]
            default: [try load("meeting-summary/\(set)")]
            }
        var turns: [(track: MeetingTrack, text: String)] = []
        for part in parts {
            let lines = part.lines ?? part.transcript?.split(separator: "\n").map(String.init) ?? []
            let me = part.me ?? lines.first?.split(separator: ":").first.map(String.init)
            for line in lines {
                let pieces = line.split(separator: ":", maxSplits: 1)
                guard pieces.count == 2 else { continue }
                turns.append((String(pieces[0]) == me ? .me : .others, pieces[1].trimmingCharacters(in: .whitespaces)))
            }
        }
        let temporary = try await TemporaryStore()
        let date = parts[0].date ?? ISO8601DateFormatter().date(from: "2026-11-24T10:00:00-08:00")!
        let id = try await temporary.store.finishedMeeting(title: parts[0].title, at: date, turns: turns)
        let suite = "halo-summary-eval-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let client = LLMServiceClient.embedded()
        let service = Metered(client)
        let summarizer = MeetingSummarizer(
            .init(
                store: temporary.store, service: service, model: { .ready(spec) }, isRecording: { false },
                settings: MeetingSettings(defaults: defaults)))
        let start = ContinuousClock.now
        summarizer.summarize(id, template: .general)
        await summarizer.settle()
        let seconds = (ContinuousClock.now - start) / .seconds(1)
        try? await client.unload()
        // What the model wrote before the checks, to see why a line or a whole reply was refused.
        let folder = root.appending(path: "build/eval", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Single runs vary, so a run can be numbered and the earlier reports stay.
        let run = ProcessInfo.processInfo.environment["HALO_SUMMARY_RUN"].map { "-\($0)" } ?? ""
        let name = "summary-\(set)-\(URL(filePath: model).lastPathComponent)\(run)"
        let replies = service.replies.joined(separator: "\n\n")
        try Data(replies.utf8).write(to: folder.appending(path: "\(name).txt"))
        #expect(summarizer.failures[id] == nil)
        let record = try #require(try await temporary.store.meetingSummary(meetingID: id))

        func matches(_ line: MeetingSummaryLine, _ words: [String]) -> Bool {
            words.contains { line.text.localizedCaseInsensitiveContains($0) }
        }
        let actions = record.lines.filter { $0.kind == .action }
        let milliseconds = try await temporary.store.meeting(id: id)?.durationMs ?? 0
        let coverage = Self.coverage(record, milliseconds: milliseconds)
        var report = Report(
            set: set, model: model, minutes: Double(turns.reduce(0) { $0 + $1.text.split(separator: " ").count }) / 150,
            words: turns.reduce(0) { $0 + $1.text.split(separator: " ").count }, seconds: seconds,
            requests: service.stats.count, longestRequest: service.stats.map(\.seconds).max() ?? 0,
            promptTokens: service.stats.reduce(0) { $0 + $1.stats.promptTokens },
            generatedTokens: service.stats.reduce(0) { $0 + $1.stats.generatedTokens }, dropped: record.droppedLines,
            found: [], missed: [], decoysListed: [],
            otherTasks: actions.filter { line in
                !parts.contains { $0.actionItems.contains { matches(line, $0.match) } }
            }.map(\.text), wrongOwners: [], wrongDays: [], decisionsFound: [],
            lines: record.lines.map { line in
                .init(
                    kind: line.kind.rawValue, text: line.text, owner: line.owner, due: line.duePhrase, day: line.dueDay,
                    quotes: line.citations.map { "\($0.track.rawValue): \($0.quote ?? "")" }, heading: line.heading,
                    starts: line.citations.map(\.startMs))
            }, chapters: coverage.chapters, meetingMilliseconds: milliseconds,
            longestStretchWithoutTopic: coverage.longest,
            longestStretchShare: milliseconds > 0 ? Double(coverage.longest) / Double(milliseconds) : 0)
        for (index, part) in parts.enumerated() {
            for item in part.actionItems {
                let label = "\(index + 1).\(item.id)"
                let hits = actions.filter { matches($0, item.match) }
                if hits.isEmpty { report.missed.append(label) } else { report.found.append(label) }
                for hit in hits {
                    if let owner = hit.owner {
                        let first = item.owner?.split(separator: " ").first.map(String.init)
                        let lines = part.lines ?? part.transcript?.split(separator: "\n").map(String.init) ?? []
                        let me = part.me ?? lines.first?.split(separator: ":").first.map(String.init)
                        let right = owner == "Me" ? item.owner == me : first.map(owner.contains) ?? false
                        if !right { report.wrongOwners.append("\(label): \(owner), expected \(item.owner ?? "none")") }
                    }
                    if let day = hit.dueDay, let expected = item.due, day != expected {
                        report.wrongDays.append("\(label): \(day), expected \(expected)")
                    }
                }
            }
            for decoy in part.decoys where actions.contains(where: { matches($0, decoy.match) }) {
                report.decoysListed.append("\(index + 1).\(decoy.id)")
            }
            for decision in part.decisions ?? []
            where record.lines.contains(where: { $0.kind == .decision && matches($0, decision.match) }) {
                report.decisionsFound.append("\(index + 1).\(decision.id)")
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(report).write(to: folder.appending(path: "\(name).json"))
    }

    /// Dictations of one spoken sentence, alone and during a summary in ABBA order: from the end of speech to the
    /// cleaned words, through the shipped speech service, with the summary paused the way the app pauses it (the guard
    /// from key-down until 1 s after the words). It types nowhere and uses no microphone.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HALO_SUMMARY_DICTATION"] != nil))
    func aDictationDuringASummaryIsNotSlowed() async throws {
        let environment = ProcessInfo.processInfo.environment
        let spec = try #require(ModelRegistry.languageModels.first { $0.id == Self.models.first })
        let samples = try SpeechDebugTrigger.readSamples(path: try #require(environment["HALO_SUMMARY_DICTATION"]))
        let pairs = environment["HALO_SUMMARY_PAIRS"].flatMap(Int.init) ?? 20
        let speech = SpeechServiceClient.embedded()
        while true {
            let status = try await speech.prepare()
            if status.engines[.ultra] == .ready, status.cleanup == .ready { break }
            try await Task.sleep(for: .seconds(1))
        }
        let client = LLMServiceClient.embedded()
        _ = try await client.activate(.init(spec: spec, loadNow: true))
        let filler = (1...160).map {
            "[\($0)] Others: We looked at item \($0) and agreed to talk about it again later."
        }
        let request = LLMRequest(
            role: .notes,
            messages: [.init(role: .user, content: "Summarize every line.\n" + filler.joined(separator: "\n"))],
            maxTokens: 1_500)

        func dictate() async throws -> (transcript: Double, cleaned: Double) {
            await client.setGuard(held: true)
            let session = UUID()
            _ = try await speech.beginSession(.init(sessionID: session, language: .en))
            for start in stride(from: 0, to: samples.count, by: 1_600) {
                await speech.appendAudio(
                    sessionID: session, samples: Array(samples[start..<min(start + 1_600, samples.count)]))
                try await Task.sleep(for: .milliseconds(100))
            }
            let released = ContinuousClock.now
            let text = try await speech.finishSession(sessionID: session).text
            let transcript = (ContinuousClock.now - released) / .milliseconds(1)
            _ = try await speech.cleanup(
                .init(
                    text: text, control: .init(style: .standard, lists: true, email: false), deadlineMilliseconds: 5_000
                ))
            let cleaned = (ContinuousClock.now - released) / .milliseconds(1)
            try await Task.sleep(for: .seconds(1))
            await client.setGuard(held: false)
            return (transcript, cleaned)
        }
        _ = try await dictate()
        var alone: [Double] = []
        var during: [Double] = []
        for pair in 0..<pairs {
            for loaded in pair.isMultiple(of: 2) ? [false, true] : [true, false] {
                var work: Task<LLMResult, any Error>?
                if loaded {
                    work = Task { try await client.generateStreaming(request) { _ in } }
                    try await Task.sleep(for: .milliseconds(1_500))
                }
                let time = try await dictate()
                if loaded { during.append(time.cleaned) } else { alone.append(time.cleaned) }
                work?.cancel()
                _ = try? await work?.value
            }
        }
        try? await client.unload()
        func percentile(_ values: [Double], _ share: Double) -> Double {
            let sorted = values.sorted()
            return sorted[min(sorted.count - 1, Int((Double(sorted.count) * share).rounded(.down)))]
        }
        let report = [
            "pairs": Double(pairs), "aloneP50": percentile(alone, 0.5), "aloneP95": percentile(alone, 0.95),
            "duringP50": percentile(during, 0.5), "duringP95": percentile(during, 0.95),
        ]
        let folder = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "build/eval", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: folder.appending(path: "summary-dictation.json"))
    }
}
