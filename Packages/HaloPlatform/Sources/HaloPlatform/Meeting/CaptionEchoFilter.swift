import HaloCore

/// Which of Me's confirmed words the live captions card may show (add-notch-meetings D13). While the call plays through
/// the speakers the microphone hears it too, and each track is transcribed in its own 11 s blocks, so the call's copy of
/// a sentence can come up to 11 s after its echo. A line said on speakers therefore waits until the call's track is
/// transcribed past its end, and shows only when it does not repeat the call. When the call was not recorded or not
/// transcribed while the line was said, nothing can tell whose words they are, and the line is dropped. Other lines
/// show at once, but never before an earlier one that waits. Pure, in meeting-timeline milliseconds.
public struct CaptionEchoFilter: Sendable {
    /// Me's track this far past a waiting line means the call's is stuck: the line is dropped. Two blocks and their
    /// context are 24 s.
    static let longestWaitMilliseconds = 30_000

    private var waiting: [(segment: LiveTranscriptSegment, onSpeakers: Bool)] = []
    private var transcribed = 0..<0
    private var missingUntil = 0

    public init() {}

    /// The Others track is transcribed over `range` without a hole (`LiveTranscriptUpdate.transcribed`), and the bleed
    /// detector has its words.
    public mutating func callTranscribed(_ range: Range<Int>) { transcribed = range }

    /// The Others track holds silence instead of the call before `end`.
    public mutating func callMissing(until end: Int) { missingUntil = max(missingUntil, end) }

    /// A confirmed Me segment; `onSpeakers` when the call may have played through the speakers while it was said.
    public mutating func add(_ segment: LiveTranscriptSegment, onSpeakers: Bool) {
        waiting.append((segment, onSpeakers))
    }

    /// Takes out the lines that may show now, in the order they were said. `callRecording` is false while the Others
    /// track is not recorded.
    public mutating func take(checkedBy bleed: BleedDetector, callRecording: Bool) -> [LiveTranscriptSegment] {
        var shown: [LiveTranscriptSegment] = []
        let newest = waiting.last?.segment.endMilliseconds ?? 0
        while let (segment, onSpeakers) = waiting.first {
            if onSpeakers {
                let end = segment.endMilliseconds
                let recorded =
                    callRecording && segment.startMilliseconds >= max(transcribed.lowerBound, missingUntil)
                let reached = end <= transcribed.upperBound
                if recorded, !reached, newest - end < Self.longestWaitMilliseconds { break }
                if recorded, reached, !bleed.mayRepeatCall(segment) { shown.append(segment) }
            } else {
                shown.append(segment)
            }
            waiting.removeFirst()
        }
        return shown
    }

    /// Forgets the waiting lines.
    public mutating func clear() { waiting = [] }
}
