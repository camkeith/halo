/// A piece of 16 kHz mono audio with the host time of its first sample (add-meeting-capture D2).
///
/// The samples of one chunk are contiguous in time. `discontinuity` is true on the first chunk after the
/// source was rebuilt, stopped or dropped audio, so a consumer places it by `hostTime` instead of
/// assuming it follows the previous chunk.
public struct TimedChunk: Sendable, Equatable {
    /// 16 kHz mono Float32 samples.
    public var samples: [Float]
    /// Mach host time (ticks) of the first sample.
    public var hostTime: UInt64
    /// The first chunk after a rebuild, stop or overrun.
    public var discontinuity: Bool
    /// The first chunk after the input was rebuilt for a device change or a new device selection; a consumer that
    /// learned the old device's level (Always-on's energy gate) starts again. Comes with `discontinuity`.
    public var deviceChanged: Bool

    public init(samples: [Float], hostTime: UInt64, discontinuity: Bool = false, deviceChanged: Bool = false) {
        self.samples = samples
        self.hostTime = hostTime
        self.discontinuity = discontinuity || deviceChanged
        self.deviceChanged = deviceChanged
    }
}
