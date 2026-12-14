import Foundation

/// The elapsed-time ruler under the waveform (add-transcript-player D10). Positions inside a recording are durations
/// (`m:ss`, `h:mm:ss` from one hour), never a clock time (common rule CLOCK TIMES).
public enum TimeRuler {
    /// The candidate steps between labelled ticks, in seconds.
    public static let steps: [Double] = [1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600]
    public static let minimumLabelSpacing = 48.0
    public static let minimumMinorSpacing = 8.0
    /// The last label is dropped when it would sit this close to the end.
    public static let endMargin = 24.0

    public struct Tick: Sendable, Equatable {
        public var seconds: Double
        public var x: Double
        public var isMajor: Bool
        /// Nil for a minor tick and for a major tick whose label was dropped near the end.
        public var label: String?
    }

    /// The step for a recording of `duration` seconds drawn `width` points wide: the smallest whose labels are at
    /// least 48 pt apart, or one hour.
    public static func step(duration: Double, width: Double) -> Double {
        guard duration > 0, width > 0 else { return steps[0] }
        let pointsPerSecond = width / duration
        return steps.first { $0 * pointsPerSecond >= minimumLabelSpacing } ?? steps[steps.count - 1]
    }

    /// The ticks for a recording of `duration` seconds drawn `width` points wide.
    public static func ticks(duration: Double, width: Double) -> [Tick] {
        guard duration > 0, width > 0 else { return [] }
        let pointsPerSecond = width / duration
        let step = step(duration: duration, width: width)
        let minor: Double? = [step / 5, step / 2].first { $0 * pointsPerSecond >= minimumMinorSpacing && $0 >= 0.5 }
        var ticks: [Tick] = []
        let majorCount = Int((duration / step).rounded(.down))
        for index in 0...majorCount {
            let seconds = Double(index) * step
            let x = seconds * pointsPerSecond
            let label = (index > 0 && x > width - endMargin) ? nil : label(seconds: seconds)
            ticks.append(Tick(seconds: seconds, x: x, isMajor: true, label: label))
            if let minor {
                let perStep = Int((step / minor).rounded())
                for sub in 1..<perStep {
                    let minorSeconds = seconds + Double(sub) * minor
                    guard minorSeconds <= duration else { break }
                    ticks.append(
                        Tick(seconds: minorSeconds, x: minorSeconds * pointsPerSecond, isMajor: false, label: nil))
                }
            }
        }
        return ticks
    }

    /// `0:07`, `12:04`, `1:02:09`: an elapsed time, whole seconds rounded down.
    public static func label(seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let rest = total % 60
        let twoDigits = { (value: Int) in value < 10 ? "0\(value)" : "\(value)" }
        if hours > 0 { return "\(hours):\(twoDigits(minutes)):\(twoDigits(rest))" }
        return "\(minutes):\(twoDigits(rest))"
    }
}
