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

    /// The meeting's chapters and ticks. Chapters are made with the meeting's length; the player cuts them to the
    /// audio that is left.
    static func make(_ record: MeetingSummaryRecord?, durationMilliseconds: Int) -> (
        chapters: [MeetingChapter], marks: [PlayerMark]
    ) {
        (MeetingChapters.fromTopics(points(record), durationMilliseconds: durationMilliseconds), marks(record))
    }

    private static func firstCited(_ line: MeetingSummaryLine) -> Int? {
        line.citations.filter(\.isAvailable).map { max(0, $0.startMs) }.min()
    }
}
