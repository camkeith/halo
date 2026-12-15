import HaloCore

/// Why a track holds zeros instead of captured audio (add-meeting-capture D4). The raw values are the store's
/// `meeting_span.reason` values.
public enum MeetingGapReason: String, Codable, Sendable, Equatable, CaseIterable {
    /// The source was rebuilt (a device, format or service change).
    case rebuild
    /// The source stalled and was rebuilt.
    case stall
    /// The meeting was paused or stopped and resumed.
    case paused
    /// A dictation ran; the Me track is muted so the meeting never stores dictated words (D2).
    case dictation
    /// The Others track was not captured (lost, or not yet allowed).
    case othersUnavailable
}

/// A span of zeros on one track, in 16 kHz samples on the meeting timeline.
public struct MeetingGap: Sendable, Equatable {
    public var track: MeetingTrack
    /// First zero sample.
    public var start: Int
    /// One past the last zero sample.
    public var end: Int
    public var reason: MeetingGapReason

    public init(track: MeetingTrack, start: Int, end: Int, reason: MeetingGapReason) {
        self.track = track
        self.start = start
        self.end = end
        self.reason = reason
    }

    /// The span in milliseconds on the meeting timeline (16 samples per millisecond).
    public var startMs: Int { start / 16 }
    public var endMs: Int { end / 16 }
}

/// One host-time timeline for both tracks of a meeting (add-meeting-capture D4). Pure: the recorder feeds it
/// chunks and takes whole seconds out of it.
///
/// A chunk goes to sample index `round((hostTime - startHostTime) * 16000 / ticksPerSecond)`. A chunk that lands
/// after the track's write position is preceded by zeros (a gap span when a reason is given and the gap is longer
/// than the 2 ms tolerance); a chunk that lands before it loses its overlapping samples, and an overlap longer
/// than 2 ms counts as clock skew. `take(through:)` returns whole seconds of both tracks, padding a track that
/// delivered nothing (an idle tap delivers no buffers) with silence, so the stored tracks have the same length at
/// every whole second and an Others timestamp means the same instant as a Me timestamp. The tracks are never mixed.
public struct TrackTimeline: Sendable {
    public static let sampleRate = 16_000
    /// Placement jitter that is neither a gap nor skew: 2 ms.
    public static let tolerance = 32

    private struct Track {
        /// Timeline index of `pending[0]`: everything before it was taken.
        var taken = 0
        var pending: [Float] = []

        var position: Int { taken + pending.count }
    }

    public let startHostTime: UInt64
    public let timebase: MachTimebase
    private var tracks: [MeetingTrack: Track] = [.me: Track(), .others: Track()]
    /// Overlaps longer than the tolerance that were trimmed.
    public private(set) var skewCount = 0

    public init(startHostTime: UInt64, timebase: MachTimebase) {
        self.startHostTime = startHostTime
        self.timebase = timebase
    }

    /// The timeline index of `hostTime` (negative before the start).
    public func index(at hostTime: UInt64) -> Int {
        let ticks = Double(Int64(bitPattern: hostTime &- startHostTime))
        let seconds = ticks * Double(timebase.numer) / Double(max(timebase.denom, 1)) / 1e9
        return Int((seconds * Double(Self.sampleRate)).rounded())
    }

    /// The host time of timeline index `index`, the inverse of `index(at:)`.
    public func hostTime(at index: Int) -> UInt64 {
        let ticks =
            Double(index) / Double(Self.sampleRate) * 1e9 * Double(max(timebase.denom, 1))
            / Double(timebase.numer)
        return startHostTime &+ UInt64(bitPattern: Int64(ticks.rounded()))
    }

    /// One past the last sample placed on `track`.
    public func position(of track: MeetingTrack) -> Int {
        tracks[track]?.position ?? 0
    }

    /// Drops queued samples at or beyond a capture cutoff while keeping everything already taken.
    mutating func trimPending(_ track: MeetingTrack, at cutoff: Int) {
        let taken = tracks[track]?.taken ?? 0
        let trim = position(of: track) - max(taken, cutoff)
        if trim > 0 { tracks[track]?.pending.removeLast(trim) }
    }

    /// Places `chunk` on `track`. A late chunk is preceded by zeros, recorded as a gap with `reason` when the gap is
    /// longer than the tolerance (nil pads silently, as for an idle tap); an early chunk loses its overlap.
    /// Returns the gap span, if any.
    @discardableResult
    public mutating func place(_ chunk: TimedChunk, on track: MeetingTrack, reason: MeetingGapReason?) -> MeetingGap? {
        var gap: MeetingGap?
        let index = index(at: chunk.hostTime)
        let position = position(of: track)
        var samples = chunk.samples[...]
        if index > position {
            gap = pad(track, to: index, reason: index - position > Self.tolerance ? reason : nil)
        } else if index < position {
            let overlap = position - index
            if overlap > Self.tolerance { skewCount += 1 }
            samples = samples.dropFirst(overlap)
        }
        tracks[track, default: Track()].pending += samples
        return gap
    }

    /// Fills `track` with zeros up to `index`; nothing when it is already there. A reason records a gap span.
    @discardableResult
    public mutating func pad(_ track: MeetingTrack, to index: Int, reason: MeetingGapReason?) -> MeetingGap? {
        let position = position(of: track)
        guard index > position else { return nil }
        tracks[track, default: Track()].pending += repeatElement(0, count: index - position)
        return reason.map { MeetingGap(track: track, start: position, end: index, reason: $0) }
    }

    /// Fills both tracks with zeros up to `index` (a pause), returning a gap per track that was behind it.
    public mutating func padAll(to index: Int, reason: MeetingGapReason) -> [MeetingGap] {
        MeetingTrack.allCases.compactMap { pad($0, to: index, reason: reason) }
    }

    /// Removes and returns every whole second up to `index` (rounded down to a whole second) of both tracks. A track
    /// that has not reached it is padded with silence first, so both returned arrays have the same length.
    public mutating func take(through index: Int) -> [MeetingTrack: [Float]] {
        let end = max(0, index) / Self.sampleRate * Self.sampleRate
        var taken: [MeetingTrack: [Float]] = [:]
        for track in MeetingTrack.allCases {
            pad(track, to: end, reason: nil)
            var state = tracks[track, default: Track()]
            let count = max(0, end - state.taken)
            taken[track] = Array(state.pending.prefix(count))
            state.pending.removeFirst(min(count, state.pending.count))
            state.taken += count
            tracks[track] = state
        }
        return taken
    }

    /// Timeline index up to which samples were taken (the same for both tracks).
    public var takenThrough: Int { tracks[.me]?.taken ?? 0 }
}
