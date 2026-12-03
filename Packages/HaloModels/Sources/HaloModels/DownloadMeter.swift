/// Download rate and time left from (time, completed bytes) samples of one install's progress callbacks (D8).
/// It reports nothing until it holds 1 s of samples, so the first figures on screen are not noise.
public struct DownloadMeter: Sendable {
    /// The rate is measured over this much of the most recent progress.
    public static let window: Duration = .seconds(3)
    /// No figure until the samples span at least this long.
    public static let minimumSpan: Duration = .seconds(1)

    private var samples: [(at: ContinuousClock.Instant, bytes: Int64)] = []

    public init() {}

    /// Adds one progress sample. Samples older than the window are dropped, except the newest of them, which anchors
    /// the window's start. A count that goes backwards (a file fetched again) starts the measurement over.
    public mutating func record(completedBytes: Int64, at instant: ContinuousClock.Instant) {
        if let last = samples.last, completedBytes < last.bytes || instant < last.at { samples.removeAll() }
        samples.append((instant, completedBytes))
        let cutoff = instant - Self.window
        if let anchor = samples.lastIndex(where: { $0.at <= cutoff }) { samples.removeFirst(anchor) }
    }

    /// Bytes per second over the last 3 s; nil until the samples span 1 s.
    public var bytesPerSecond: Double? {
        guard let first = samples.first, let last = samples.last else { return nil }
        let span = last.at - first.at
        guard span >= Self.minimumSpan else { return nil }
        let seconds = Double(span.components.seconds) + Double(span.components.attoseconds) * 1e-18
        return Double(last.bytes - first.bytes) / seconds
    }

    /// Seconds until `totalBytes` at the current rate; nil without a rate or while the rate is zero.
    public func secondsLeft(totalBytes: Int64) -> Double? {
        guard let rate = bytesPerSecond, rate > 0, let last = samples.last else { return nil }
        return Double(max(0, totalBytes - last.bytes)) / rate
    }
}
