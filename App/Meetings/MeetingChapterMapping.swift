import Foundation
import HaloCore
import HaloData
import HaloUI

/// From a meeting's current summary to its chapter points and its ticks (add-meeting-replay D6, D7). The store already
/// leaves out removed lines and dismissed items; a suggested action item is not the person's yet, so it has no tick.
/// Nothing here is logged.
enum MeetingChapterMapping {
    /// One point per topic line: its heading and its earliest available citation. A line with no available citation
    /// is skipped; a missing heading is empty, so `MeetingChapters.fromTopics` ignores it.
    static func points(_ record: MeetingSummaryRecord?) -> [MeetingChapters.Point] {
        (record?.lines ?? []).compactMap { line in
            guard line.kind == .topic, let start = firstCited(line) else { return nil }
            return MeetingChapters.Point(milliseconds: start, title: line.heading ?? "")
        }
    }

    /// A tick at the first available citation of each decision, and of each action item the person added (open,
    /// waiting or done).
    static func marks(_ record: MeetingSummaryRecord?) -> [PlayerMark] {
        (record?.lines ?? []).compactMap { line in
            let kind: PlayerMark.Kind
            switch line.kind {
            case .decision: kind = .decision
            case .action:
                guard let status = line.status, [.open, .waiting, .done].contains(status) else { return nil }
                kind = .actionItem
            case .overview, .topic: return nil
            }
            guard let start = firstCited(line) else { return nil }
            return PlayerMark(time: Double(start) / 1_000, kind: kind)
        }
        .sorted { $0.time < $1.time }
    }

    /// Whether a page can show chapters: a finished meeting whose audio is kept, with a player. The page takes the
    /// strip's room when it opens with this, or when its final pass finishes while it is open, and keeps it.
    static func canShowChapters(_ input: MeetingViewInput?, hasPlayer: Bool) -> Bool {
        guard hasPlayer, let input else { return false }
        return input.phase == .done && input.audioKept
    }

    /// The lines the page shows, as turns for `MeetingChapters.fromTranscript`, keyed by side until speakers are
    /// labelled.
    static func turns(_ input: MeetingViewInput) -> [MeetingChapters.Turn] {
        input.shownSegments.map {
            MeetingChapters.Turn(
                startMilliseconds: $0.startMilliseconds, endMilliseconds: $0.endMilliseconds,
                speaker: $0.speaker.rawValue, text: $0.text)
        }
    }

    /// The meeting's chapters and ticks: the summary's topics, or, when they give none and `turns` is there, the
    /// first words said at each turn (D9). Chapters are made with the meeting's length; the player cuts them to the
    /// audio that is left.
    static func make(
        _ record: MeetingSummaryRecord?, turns: [MeetingChapters.Turn]? = nil, durationMilliseconds: Int
    ) -> (chapters: [MeetingChapter], marks: [PlayerMark]) {
        let topics = MeetingChapters.fromTopics(points(record), durationMilliseconds: durationMilliseconds)
        guard topics.isEmpty, let turns else { return (topics, marks(record)) }
        return (MeetingChapters.fromTranscript(turns, durationMilliseconds: durationMilliseconds), marks(record))
    }

    private static func firstCited(_ line: MeetingSummaryLine) -> Int? {
        line.citations.filter(\.isAvailable).map { max(0, $0.startMs) }.min()
    }
}
