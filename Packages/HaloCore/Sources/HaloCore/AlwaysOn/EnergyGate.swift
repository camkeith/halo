import Foundation

/// Always-on's energy pre-gate (add-always-on D6): only while the gate or a piece is open does audio go to the speech
/// service's voice detector, so a quiet room costs one energy check per frame. 32 ms frames at 16 kHz; the floor
/// adapts (the 10th percentile of frame RMS over the last 60 s); the gate opens when a frame exceeds the floor by 9 dB
/// for 64 ms and closes after 2 s below. There is no absolute level clause. Positions are sample indices since the
/// gate was made; the caller makes a new gate at a discontinuity.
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

    public init() {}

    private static let openRatio = Float(pow(10, Double(openMarginDecibels) / 20))

    /// Feeds samples in any chunk size and returns the gate's transitions in order.
    public mutating func process(_ samples: [Float]) -> [Event] {
        pending.append(contentsOf: samples)
        var events: [Event] = []
        var offset = 0
        while pending.count - offset >= Self.frameSamples {
            let frame = pending[offset..<offset + Self.frameSamples]
            offset += Self.frameSamples
            if let event = step(rms: Self.rms(frame)) { events.append(event) }
        }
        pending.removeFirst(offset)
        return events
    }

    private mutating func step(rms: Float) -> Event? {
        let frameStart = position
        position += Int64(Self.frameSamples)
        let loud = floor.map { rms > $0 * Self.openRatio } ?? false
        remember(rms)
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
