import Accelerate
import Foundation

/// A recording reduced to 100 peak values per second (add-transcript-player D10): the maximum absolute sample of each
/// 10 ms window. It is fed in chunks lent from the decrypted buffer, so it never holds samples, only peaks. The player
/// draws it as one filled contour, never bars, and never live.
public struct WaveformEnvelope: Sendable, Equatable {
    public static let peaksPerSecond = 100
    public static let samplesPerPeak = SpeechAudioFormat.sampleRate / peaksPerSecond
    /// A column spanning more than this many peaks (1 s) takes the percentile instead of the maximum.
    public static let maximumPeaksPerColumn = peaksPerSecond
    public static let percentile = 0.9
    /// The decibel range the contour shows: -50 dBFS is the floor, 0 dBFS the full height.
    public static let floorDecibels = -50.0

    public private(set) var peaks: [Float] = []
    private var pendingPeak: Float = 0
    private var pendingCount = 0

    public init() {}

    /// An envelope from known peaks (fixtures and tests).
    public init(peaks: [Float]) { self.peaks = peaks }

    /// Adds the next chunk of samples; a partial 10 ms window carries into the next chunk.
    public mutating func append(_ samples: UnsafeBufferPointer<Float>) {
        guard let base = samples.baseAddress, !samples.isEmpty else { return }
        var offset = 0
        // Finish a window the previous chunk started.
        if pendingCount > 0 {
            let take = min(Self.samplesPerPeak - pendingCount, samples.count)
            pendingPeak = max(pendingPeak, Self.maximumMagnitude(base, count: take))
            pendingCount += take
            offset = take
            guard pendingCount == Self.samplesPerPeak else { return }
            peaks.append(pendingPeak)
            pendingPeak = 0
            pendingCount = 0
        }
        let whole = (samples.count - offset) / Self.samplesPerPeak
        peaks.reserveCapacity(peaks.count + whole + 1)
        for _ in 0..<whole {
            peaks.append(Self.maximumMagnitude(base + offset, count: Self.samplesPerPeak))
            offset += Self.samplesPerPeak
        }
        let rest = samples.count - offset
        if rest > 0 {
            pendingPeak = Self.maximumMagnitude(base + offset, count: rest)
            pendingCount = rest
        }
    }

    private static func maximumMagnitude(_ pointer: UnsafePointer<Float>, count: Int) -> Float {
        var result: Float = 0
        vDSP_maxmgv(pointer, 1, &result, vDSP_Length(count))
        return result
    }

    /// Ends the feed: a trailing partial window becomes the last peak.
    public mutating func finish() {
        if pendingCount > 0 { peaks.append(pendingPeak) }
        pendingPeak = 0
        pendingCount = 0
    }

    /// The recording's length the peaks describe, in seconds.
    public var seconds: Double { Double(peaks.count) / Double(Self.peaksPerSecond) }

    /// One amplitude per column for a contour `width` points wide with one column per `pointsPerColumn` points. A
    /// column spanning 1 s of audio or less takes the maximum of its peaks; above that it takes the 90th percentile, so
    /// a mostly silent stretch of a long recording drops to the floor instead of saturating (D10).
    public func columns(width: Double, pointsPerColumn: Double = 2) -> [Float] {
        guard !peaks.isEmpty, width > 0, pointsPerColumn > 0 else { return [] }
        let count = max(1, Int(width / pointsPerColumn))
        let perColumn = Double(peaks.count) / Double(count)
        var result: [Float] = []
        result.reserveCapacity(count)
        var scratch: [Float] = []
        for column in 0..<count {
            let lower = Int((Double(column) * perColumn).rounded(.down))
            let upper = max(lower + 1, min(peaks.count, Int((Double(column + 1) * perColumn).rounded(.down))))
            let slice = peaks[min(lower, peaks.count - 1)..<min(upper, peaks.count)]
            if slice.count <= Self.maximumPeaksPerColumn {
                result.append(slice.max() ?? 0)
            } else {
                scratch.removeAll(keepingCapacity: true)
                scratch.append(contentsOf: slice)
                scratch.sort()
                let index = min(scratch.count - 1, Int((Double(scratch.count - 1) * Self.percentile).rounded()))
                result.append(scratch[index])
            }
        }
        return result
    }

    /// The contour height for `amplitude` as a share of the full height, through decibels: -50 dBFS and below is 0,
    /// 0 dBFS is 1. The view keeps a 1 pt floor so silence still draws a line.
    public static func level(_ amplitude: Float) -> Double {
        guard amplitude > 0 else { return 0 }
        let decibels = 20 * log10(Double(amplitude))
        return min(1, max(0, (decibels - floorDecibels) / -floorDecibels))
    }

    /// Point height of a column in a contour `height` points tall, at least `floor` points.
    public static func height(_ amplitude: Float, in height: Double, floor: Double = 1) -> Double {
        max(floor, level(amplitude) * height)
    }
}
