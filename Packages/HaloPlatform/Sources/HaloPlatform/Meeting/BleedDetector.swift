import Foundation
import HaloCore

/// Detects the call's voices leaking into the microphone (add-meeting-capture D10, gap report B2). A confirmed Me
/// segment is bleed when at least 3 of its word trigrams (lower-cased, punctuation stripped) appear in the Others
/// segments that overlap it within 3 s. On speakers, the second bleed segment within 60 s turns gating of the live Me
/// session on for the rest of that route span; on headphones nothing is gated. Pure: the app feeds it both tracks'
/// confirmed segments in meeting-timeline milliseconds and calls `setMeetingGate` when it says so.
public struct BleedDetector: Sendable {
    public static let nearMilliseconds = 3_000
    public static let sharedTrigrams = 3
    public static let gateCount = 2
    public static let gateWindowMilliseconds = 60_000

    /// What one Me segment did.
    public struct Verdict: Sendable, Equatable {
        public var bleed: Bool
        /// True once per route span: the moment to call `setMeetingGate(on: true)`.
        public var turnGateOn: Bool
    }

    public private(set) var route: OutputRoute
    public private(set) var gateOn = false
    private var others: [LiveTranscriptSegment] = []
    /// Start times of this route span's bleed segments.
    private var bleedStarts: [Int] = []

    public init(route: OutputRoute) {
        self.route = route
    }

    public mutating func addOthers(_ segment: LiveTranscriptSegment) {
        others.append(segment)
        // Keep only what a later Me segment can still overlap.
        let horizon = segment.endMilliseconds - Self.gateWindowMilliseconds - Self.nearMilliseconds
        others.removeAll { $0.endMilliseconds < horizon }
    }

    public mutating func addMe(_ segment: LiveTranscriptSegment) -> Verdict {
        guard Self.isBleed(segment, others: others) else { return Verdict(bleed: false, turnGateOn: false) }
        bleedStarts.append(segment.startMilliseconds)
        bleedStarts.removeAll { segment.startMilliseconds - $0 > Self.gateWindowMilliseconds }
        guard route == .speakers, !gateOn, bleedStarts.count >= Self.gateCount else {
            return Verdict(bleed: true, turnGateOn: false)
        }
        gateOn = true
        return Verdict(bleed: true, turnGateOn: true)
    }

    /// Whether a Me segment repeats the call by what the Others track has said by now, without counting it. The two
    /// tracks are confirmed independently, so `addMe` can come before the words it repeats (add-notch-meetings D13).
    public func repeatsCall(_ segment: LiveTranscriptSegment) -> Bool { Self.isBleed(segment, others: others) }

    /// Starts a new route span; returns true when the gate was on and the app should turn it off.
    public mutating func routeChanged(to route: OutputRoute) -> Bool {
        guard route != self.route else { return false }
        self.route = route
        bleedStarts = []
        defer { gateOn = false }
        return gateOn
    }

    /// True when at least 3 of `me`'s word trigrams appear in the Others text that overlaps it within 3 s.
    public static func isBleed(_ me: LiveTranscriptSegment, others: [LiveTranscriptSegment]) -> Bool {
        let near = others.filter {
            $0.endMilliseconds >= me.startMilliseconds - nearMilliseconds
                && $0.startMilliseconds <= me.endMilliseconds + nearMilliseconds
        }
        guard !near.isEmpty else { return false }
        let ordered = near.sorted { $0.startMilliseconds < $1.startMilliseconds }
        let heard = trigrams(ordered.map(\.text).joined(separator: " "))
        return trigrams(me.text).intersection(heard).count >= sharedTrigrams
    }

    /// The distinct word trigrams of `text`, lower-cased, with punctuation removed.
    static func trigrams(_ text: String) -> Set<[String]> {
        let words =
            text.lowercased()
            .split { !($0.isLetter || $0.isNumber || $0 == "'") }
            .map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: "'")) }
            .filter { !$0.isEmpty }
        guard words.count >= 3 else { return [] }
        return Set((0...(words.count - 3)).map { Array(words[$0..<$0 + 3]) })
    }
}
