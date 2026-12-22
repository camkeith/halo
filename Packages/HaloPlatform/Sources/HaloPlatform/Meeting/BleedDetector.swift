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

    /// Whether the live captions card must leave a Me segment said on speakers out, by what the Others track has said
    /// by now and without counting it (add-notch-meetings D13). A phrase with too few words for `isBleed` cannot be
    /// told from an echo while the call talks over it, so it counts as one then, and also when the call said the same
    /// words within 3 s.
    public func mayRepeatCall(_ segment: LiveTranscriptSegment) -> Bool {
        if Self.isBleed(segment, others: others) { return true }
        guard Self.trigrams(segment.text).count < Self.sharedTrigrams else { return false }
        let near = Self.near(segment, others)
        let talksOver = near.contains {
            $0.startMilliseconds < segment.endMilliseconds && segment.startMilliseconds < $0.endMilliseconds
        }
        return talksOver || Self.words(near.map(\.text).joined(separator: " ")).contains(Self.words(segment.text))
    }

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
        let heard = trigrams(near(me, others).map(\.text).joined(separator: " "))
        return trigrams(me.text).intersection(heard).count >= sharedTrigrams
    }

    /// The Others segments that overlap `me` within 3 s, in the order they were said.
    private static func near(
        _ me: LiveTranscriptSegment, _ others: [LiveTranscriptSegment]
    ) -> [LiveTranscriptSegment] {
        others.filter {
            $0.endMilliseconds >= me.startMilliseconds - nearMilliseconds
                && $0.startMilliseconds <= me.endMilliseconds + nearMilliseconds
        }.sorted { $0.startMilliseconds < $1.startMilliseconds }
    }

    /// The distinct word trigrams of `text`, lower-cased, with punctuation removed.
    static func trigrams(_ text: String) -> Set<[String]> {
        let words = words(text)
        guard words.count >= 3 else { return [] }
        return Set((0...(words.count - 3)).map { Array(words[$0..<$0 + 3]) })
    }

    private static func words(_ text: String) -> [String] {
        text.lowercased()
            .split { !($0.isLetter || $0.isNumber || $0 == "'") }
            .map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: "'")) }
            .filter { !$0.isEmpty }
    }
}
