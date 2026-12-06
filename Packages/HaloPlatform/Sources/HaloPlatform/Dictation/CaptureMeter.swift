import Foundation

/// One sample of dual-band loudness for the island meter and silence gate (add-notch-island D3 input 2 and 3).
public struct CaptureMeterReading: Sendable, Equatable {
    /// Low-band energy in dBFS (upper lobe).
    public var lowDBFS: Double
    /// High-band energy in dBFS (lower lobe).
    public var highDBFS: Double
    /// True on the frame the noise gate opens (wake edge for a paused display link).
    public var gateOpened: Bool
    /// True while the gate is open.
    public var gateOpen: Bool
    /// True after digital silence (-60 dBFS for 2.5 s) during a hold.
    public var digitalSilence: Bool

    public init(
        lowDBFS: Double, highDBFS: Double, gateOpened: Bool, gateOpen: Bool, digitalSilence: Bool
    ) {
        self.lowDBFS = lowDBFS
        self.highDBFS = highDBFS
        self.gateOpened = gateOpened
        self.gateOpen = gateOpen
        self.digitalSilence = digitalSilence
    }
}

/// Pure dual-band meter, noise gate and digital-silence flag over mono PCM (add-notch-island D3, 12.3).
///
/// The gate opens at `noiseFloorDBFS + openOffsetDB` and closes at `noiseFloorDBFS + closeOffsetDB`. Digital silence
/// arms after `digitalSilenceSeconds` with both bands at or below `digitalSilenceDBFS`.
public struct CaptureMeter: Sendable, Equatable {
    public static let openOffsetDB = 6.0
    public static let closeOffsetDB = 3.0
    public static let digitalSilenceDBFS = -60.0
    public static let digitalSilenceSeconds = 2.5
    /// One-pole split coefficient at 16 kHz (~1.2 kHz crossover).
    public static let splitCoefficient = 0.86

    public var noiseFloorDBFS: Double
    public private(set) var gateOpen = false
    public private(set) var digitalSilence = false

    private var lowState = 0.0
    private var silenceSeconds = 0.0

    public init(noiseFloorDBFS: Double = MicrophoneCapture.floor) {
        self.noiseFloorDBFS = noiseFloorDBFS
    }

    /// Resets filters and flags without changing the noise floor.
    public mutating func reset() {
        gateOpen = false
        digitalSilence = false
        lowState = 0
        silenceSeconds = 0
    }

    /// Processes one mono buffer. `durationSeconds` is the buffer length in seconds (for silence timing).
    public mutating func process(samples: [Float], durationSeconds: Double) -> CaptureMeterReading {
        samples.withUnsafeBufferPointer { process(samples: $0, durationSeconds: durationSeconds) }
    }

    /// Processes one mono buffer without copying. The pointer is only read inside this call.
    public mutating func process(
        samples: UnsafeBufferPointer<Float>, durationSeconds: Double
    ) -> CaptureMeterReading {
        var lowEnergy = 0.0
        var highEnergy = 0.0
        if !samples.isEmpty {
            let a = Self.splitCoefficient
            for sample in samples {
                let x = Double(sample)
                lowState = lowState * a + x * (1 - a)
                let high = x - lowState
                lowEnergy += lowState * lowState
                highEnergy += high * high
            }
            let scale = 1.0 / Double(samples.count)
            lowEnergy *= scale
            highEnergy *= scale
        }
        let lowDBFS = Self.dbfs(lowEnergy)
        let highDBFS = Self.dbfs(highEnergy)
        let peak = max(lowDBFS, highDBFS)

        let openThreshold = noiseFloorDBFS + Self.openOffsetDB
        let closeThreshold = noiseFloorDBFS + Self.closeOffsetDB
        let wasOpen = gateOpen
        if gateOpen {
            if peak < closeThreshold { gateOpen = false }
        } else if peak >= openThreshold {
            gateOpen = true
        }
        let gateOpened = !wasOpen && gateOpen

        if peak <= Self.digitalSilenceDBFS {
            silenceSeconds += max(0, durationSeconds)
        } else {
            silenceSeconds = 0
            digitalSilence = false
        }
        if silenceSeconds >= Self.digitalSilenceSeconds { digitalSilence = true }

        return CaptureMeterReading(
            lowDBFS: lowDBFS, highDBFS: highDBFS, gateOpened: gateOpened, gateOpen: gateOpen,
            digitalSilence: digitalSilence)
    }

    private static func dbfs(_ meanSquare: Double) -> Double {
        guard meanSquare > 0, meanSquare.isFinite else { return MicrophoneCapture.floor }
        return max(MicrophoneCapture.floor, 10 * log10(meanSquare))
    }
}
