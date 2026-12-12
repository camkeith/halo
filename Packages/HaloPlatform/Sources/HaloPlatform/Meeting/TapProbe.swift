/// The Meeting audio grant as the self-probe reads it (add-meeting-capture D3, K1). There is no public check and a
/// denied tap delivers zeros, so the answer is only ever what a tap on Halo's own tone returned.
public enum TapProbeVerdict: String, Sendable, Codable, Equatable {
    /// At least one non-zero sample came through the tap.
    case granted
    /// Only zeros came through (denied, or not answered yet).
    case notGranted

    /// Any non-zero sample is `granted`; all zeros (or none) is `notGranted`.
    public init(samples: some Sequence<Float>) {
        self = samples.contains { $0 != 0 } ? .granted : .notGranted
    }
}

/// What one probe run read: IO buffers and non-zero samples.
public struct TapProbeReading: Sendable, Equatable {
    public var buffers: Int
    public var nonZeroSamples: Int

    public init(buffers: Int, nonZeroSamples: Int) {
        self.buffers = buffers
        self.nonZeroSamples = nonZeroSamples
    }

    /// The reading of one buffer holding `samples` (fakes in tests).
    public init(samples: [Float]) {
        buffers = 1
        nonZeroSamples = samples.count { $0 != 0 }
    }

    public var verdict: TapProbeVerdict { nonZeroSamples > 0 ? .granted : .notGranted }
}

/// Runs the self-probe: the live runner is `SystemAudioTap.Probe`; tests pass a fake.
public protocol TapProbeRunner: Sendable {
    func run() async throws -> TapProbeReading
}

/// The in-meeting soft rule (add-meeting-capture D3): exact zeros on the Others track mean nothing on their own,
/// because call apps render digital silence while nobody speaks. Only at least 60 s of exact zeros while a call
/// candidate runs output and the Me track has speech flags fires it, and only once per meeting; the recorder then
/// runs the probe, and only a `notGranted` result changes anything.
public struct ZerosSignal: Sendable, Equatable {
    public static let seconds = 60.0

    private var zeroSeconds = 0.0
    private var speechSeen = false
    public private(set) var fired = false

    public init() {}

    /// Observes `duration` seconds of the Others track. Returns true the one time the signal fires.
    public mutating func observe(duration: Double, allZero: Bool, candidateRunsOutput: Bool, meSpeech: Bool) -> Bool {
        guard !fired else { return false }
        guard allZero, candidateRunsOutput else {
            zeroSeconds = 0
            speechSeen = false
            return false
        }
        zeroSeconds += duration
        speechSeen = speechSeen || meSpeech
        guard zeroSeconds >= Self.seconds, speechSeen else { return false }
        fired = true
        return true
    }
}
