import AppKit

@testable import HaloUI

/// A playback source with fixed answers.
@MainActor final class FakePlaybackSource: TranscriptPlaybackSource {
    var playbackPosition: Double = 0
    var levels: [Double] = []
    var words: [String] = ["send", "the", "report"]
    var highlight: ReadingHighlight?

    func waveformLevels(columns: Int) -> [Double] {
        levels.isEmpty ? [] : (0..<columns).map { levels[$0 % levels.count] }
    }

    var ticks: [PlayerTick]?

    func rulerTicks(width: Double) -> [PlayerTick] {
        ticks ?? [PlayerTick(x: 0, isMajor: true, label: "0:00"), PlayerTick(x: width / 2, isMajor: false, label: nil)]
    }

    func spokenWords(near seconds: Double) -> [String] { words }
    func readingHighlight(at seconds: Double) -> ReadingHighlight? { highlight }
    func wordStart(at location: Int) -> Double? { Double(location) / 10 }
    /// Words start every half second; nil for an untimed recording.
    var wordStarts: [Double]? = [0, 0.5, 1]
    func wordStart(from seconds: Double, forward: Bool) -> Double? {
        forward ? wordStarts?.first { $0 > seconds } : wordStarts?.last { $0 < seconds }
    }
}

/// Counts haptic ticks.
@MainActor final class CountingHaptics: HapticPerformer {
    var count = 0
    func performNotch() { count += 1 }
}

/// Every sublayer of `layer`, depth first.
func allLayers(_ layer: CALayer) -> [CALayer] {
    [layer] + (layer.sublayers ?? []).flatMap(allLayers)
}
