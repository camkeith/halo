import Foundation
import Testing

@Suite struct SpeechTimingRoadmapTests {
    @Test func synthesisOrdersSpeechTimingAndProposedInsights() throws {
        let root = URL(filePath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let synthesis = try String(contentsOf: root.appending(path: "docs/research/00-synthesis.md"), encoding: .utf8)
        let lines = synthesis.split(separator: "\n")

        let timing = try #require(lines.firstIndex { $0.hasPrefix("| 12a | `add-speech-timing` |") })
        let insights = try #require(lines.firstIndex { $0.hasPrefix("| 12b | `add-insights` (proposed) |") })
        let calls = try #require(lines.firstIndex { $0.hasPrefix("| 16d | `add-insights-calls` (proposed) |") })
        #expect(lines[timing - 1].hasPrefix("| 12 | `add-personalization` |"))
        #expect(insights == timing + 1)
        #expect(lines[calls - 1].hasPrefix("| 16c | `add-voice-labels` (proposed) |"))
        #expect(lines[timing].contains("| 5, 10, 12 |"))
        #expect(lines[insights].contains("| 12a, 15 |"))
        #expect(lines[calls].contains("| 12b, 16 |"))

        let corrections = try #require(lines.first { $0.hasPrefix("| Insights \"words corrected\" |") })
        let pace = try #require(lines.first { $0.hasPrefix("| Insights (WPM") })
        #expect(corrections.contains("12b"))
        #expect(pace.contains("12a, 12b and 16d"))
        #expect(pace.contains("leaderboards out"))
    }
}
