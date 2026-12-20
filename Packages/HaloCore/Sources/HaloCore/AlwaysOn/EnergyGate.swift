import Foundation

/// Always-on's energy pre-gate (add-always-on D6): only while the gate or a piece is open does audio go to the speech
/// service's voice detector, so a quiet room costs one energy check per frame. 32 ms frames at 16 kHz; the floor
/// adapts (the 10th percentile of frame RMS over the last 60 s); the gate opens when a frame exceeds the floor by 9 dB
/// for 64 ms and closes after 2 s below. There is no absolute level clause. Positions are sample indices since the
/// gate was made or restarted; the caller restarts it at a discontinuity (`restarted()`), which keeps the floor.
/// Frames the caller muted (a dictation, Halo's own sound) count as quiet and, once the gate has heard an unmuted
/// frame, stay out of the floor, so a long dictation does not pull the floor down to digital silence. Before that
/// they still enter it, so a run that starts under a dictation has a floor when the room is heard.
public struct EnergyGate: Sendable {
    public static let sampleRate = 16_000
    /// 32 ms.
    public static let frameSamples = 512
    /// 60 s of frames.
    public static let floorWindowFrames = 1_875
    public static let floorPercentile = 0.10
    /// The floor is recomputed about once a second, not every frame.
    public static let floorRefreshFrames = 31
    public static let openMarginDecibels: Float = 9
    /// 64 ms above the margin opens the gate.
    public static let openFrames = 2
    /// About 2 s below the margin closes it.
    public static let closeFrames = 63
    /// 2 s of audio before the first loud frame is kept.
    public static let preRollSamples: Int64 = 32_000
    /// A numeric guard so digital silence has a floor; not a level clause (-100 dBFS).
    public static let minimumFloorRMS: Float = 1e-5

    public enum Event: Equatable, Sendable {
        /// The gate opened. Audio is kept from `keepFrom`: 2 s before the first loud frame, never before the start.
        case opened(keepFrom: Int64)
        /// The gate closed: audio from `at` on is not kept.
        case closed(at: Int64)
    }

    public private(set) var isOpen = false
    private var position: Int64 = 0
    private var pending: [Float] = []
    private var history: [Float] = []
    private var historyNext = 0
    private var floor: Float?
    private var framesSinceRefresh = 0
    private var loudRun = 0
    private var quietRun = 0
    private var loudStart: Int64 = 0
    /// Muted sample ranges, in positions, not yet passed.
    private var muted: [Range<Int64>] = []
    /// An unmuted frame entered the history.
    private var heardRoom = false

    public init() {}

    /// A gate for a new run after a discontinuity: closed, positions from 0, with this gate's floor and history, so
    /// a run that starts in the middle of speech does not take the speech for its floor.
    public func restarted() -> EnergyGate {
        var gate = EnergyGate()
        gate.history = history
        gate.historyNext = historyNext
        gate.floor = floor
        gate.framesSinceRefresh = framesSinceRefresh
        gate.heardRoom = heardRoom
        return gate
    }

    private static let openRatio = Float(pow(10, Double(openMarginDecibels) / 20))

    /// Feeds samples in any chunk size and returns the gate's transitions in order. `muted` are ranges of `samples`
    /// the caller zeroed; a frame that overlaps one counts as quiet and does not enter the floor.
    public mutating func process(_ samples: [Float], muted ranges: [Range<Int>] = []) -> [Event] {
        let base = position + Int64(pending.count)
        for range in ranges where !range.isEmpty {
            muted.append((base + Int64(range.lowerBound))..<(base + Int64(range.upperBound)))
        }
        pending.append(contentsOf: samples)
        var events: [Event] = []
        var offset = 0
        while pending.count - offset >= Self.frameSamples {
            let frame = pending[offset..<offset + Self.frameSamples]
            offset += Self.frameSamples
            if let event = step(rms: Self.rms(frame), muted: isMuted(position)) { events.append(event) }
        }
        pending.removeFirst(offset)
        return events
    }

    /// True when the frame starting at `start` overlaps a muted range; drops ranges that end before it.
    private mutating func isMuted(_ start: Int64) -> Bool {
        muted.removeAll { $0.upperBound <= start }
        let end = start + Int64(Self.frameSamples)
        return muted.contains { $0.lowerBound < end }
    }

    private mutating func step(rms: Float, muted: Bool) -> Event? {
        let frameStart = position
        position += Int64(Self.frameSamples)
        let loud = !muted && (floor.map { rms > $0 * Self.openRatio } ?? false)
        if !muted || !heardRoom { remember(rms) }
        if !muted { heardRoom = true }
        if isOpen {
            quietRun = loud ? 0 : quietRun + 1
            guard quietRun >= Self.closeFrames else { return nil }
            isOpen = false
            loudRun = 0
            quietRun = 0
            return .closed(at: position)
        }
        guard loud else {
            loudRun = 0
            return nil
        }
        if loudRun == 0 { loudStart = frameStart }
        loudRun += 1
        guard loudRun >= Self.openFrames else { return nil }
        isOpen = true
        quietRun = 0
        return .opened(keepFrom: max(0, loudStart - Self.preRollSamples))
    }

    private mutating func remember(_ rms: Float) {
        if history.count < Self.floorWindowFrames {
            history.append(rms)
        } else {
            history[historyNext] = rms
            historyNext = (historyNext + 1) % Self.floorWindowFrames
        }
        framesSinceRefresh += 1
        guard floor == nil || framesSinceRefresh >= Self.floorRefreshFrames else { return }
        framesSinceRefresh = 0
        let sorted = history.sorted()
        let index = Int(Double(sorted.count - 1) * Self.floorPercentile)
        floor = max(sorted[index], Self.minimumFloorRMS)
    }

    private static func rms(_ frame: ArraySlice<Float>) -> Float {
        var sum: Float = 0
        for sample in frame { sum += sample * sample }
        return (sum / Float(frame.count)).squareRoot()
    }
}
