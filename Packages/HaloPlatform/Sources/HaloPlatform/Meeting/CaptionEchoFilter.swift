import HaloCore

/// Which of Me's confirmed words the live captions card may show (add-notch-meetings D13). While the call plays through
/// the speakers the microphone hears it too, and each track is transcribed in its own 11 s blocks, so the call's copy of
/// a sentence can come up to 11 s after its echo. A line said on speakers therefore waits until the call's track is
/// transcribed past its end, and shows only when it does not repeat the call. When the call was not recorded or not
/// transcribed while the line was said, nothing can tell whose words they are, and the line is dropped; lines said
/// before or after such a hole are not. Other lines show at once, but never before an earlier one that waits. Pure, in
/// meeting-timeline milliseconds.
public struct CaptionEchoFilter: Sendable {
    /// Me's track this far past a waiting line means the call's is stuck: the line is dropped. Two blocks and their
    /// context are 24 s.
    static let longestWaitMilliseconds = 30_000

    private var waiting: [(segment: LiveTranscriptSegment, onSpeakers: Bool)] = []
    /// The stretches of the Others track transcribed without a hole, in order; the last one still grows.
    private var transcribed = [0..<0]
    /// The holes in the Others track's audio.
    private var missing: [Range<Int>] = []

    public init() {}

    /// The Others track is transcribed over `range` without a hole (`LiveTranscriptUpdate.transcribed`), and the bleed
    /// detector has its words. A new start is a new stretch: a window failed, or the session was opened again.
    public mutating func callTranscribed(_ range: Range<Int>) {
        if transcribed.last?.lowerBound == range.lowerBound { transcribed.removeLast() }
        transcribed.append(range)
    }

    /// The Others track holds silence instead of the call over `range`.
    public mutating func callMissing(_ range: Range<Int>) {
        // No line waits this long.
        missing.removeAll { $0.upperBound < range.lowerBound - 4 * Self.longestWaitMilliseconds }
        missing.append(range)
    }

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
                let said = segment.startMilliseconds..<max(segment.startMilliseconds + 1, segment.endMilliseconds)
                let recorded = callRecording && !missing.contains { $0.overlaps(said) }
                let reached = transcribed.contains {
                    $0.lowerBound <= said.lowerBound && said.upperBound <= $0.upperBound
                }
                let reachable = said.lowerBound >= transcribed.last?.lowerBound ?? 0
                if recorded, !reached, reachable, newest - said.upperBound < Self.longestWaitMilliseconds { break }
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
