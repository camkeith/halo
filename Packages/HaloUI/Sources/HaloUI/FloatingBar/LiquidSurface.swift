import CoreGraphics
import Foundation

/// The Listening fill's liquid top edge (update-live-mark-surface D1 to D4). The wave follows how fast the fill
/// changes, not the fill: speech laps, and a steady level or silence settles flat. Nothing here moves on its own;
/// the mark's display link is the only caller of `step`, and the crests drift only while the edge is not flat.
/// Sizes are fractions of the ribbon, so the motion is the same at every ribbon height.
struct LiquidSurface: Equatable {
    private typealias Token = HaloTokens.LiveSurface

    /// Segments across the ribbon box: 21 per wavelength, so straight segments stay within 0.06 pt of the sine on
    /// the onboarding plate.
    static let segments = 32

    /// The wave's height as a fraction of the maximum, before the flat threshold.
    private var swell: CGFloat = 0
    /// The fill, followed over `rateWindow`. The gap between the two is the rate of change. Comparing one frame with
    /// the next would not do: the level steps once per audio cycle, so a step inside one frame reads as a burst.
    private var followed: CGFloat?
    private var lastFrame: TimeInterval = 0
    /// Radians. Advances only while the edge is a wave.
    private(set) var phase: CGFloat = 0

    /// True when the edge is drawn as a straight line.
    var isFlat: Bool { swell < Token.flatRatio }

    mutating func reset() { self = LiquidSurface() }

    /// One display link frame. The first after a reset only records the fill.
    mutating func step(fill: CGFloat, at time: TimeInterval) {
        guard let previous = followed else {
            followed = fill
            lastFrame = time
            return
        }
        // A dropped frame or a 60 Hz link changes the step, never the motion.
        let dt = CGFloat(min(max(time - lastFrame, 1.0 / 240), 1.0 / 30))
        lastFrame = time
        let next = previous + (fill - previous) * (1 - exp(-dt / Token.rateWindow))
        followed = next
        let rate = abs(fill - next) / Token.rateWindow
        let target = min(max((rate - Token.deadRate) / (Token.fullRate - Token.deadRate), 0), 1)
        let tau = target > swell ? Token.attack : Token.decay
        swell += (target - swell) * (1 - exp(-dt / tau))
        if isFlat {
            if target < Token.flatRatio { swell = 0 }
        } else {
            let turn = 2 * CGFloat.pi
            phase = (phase + turn * Token.cycles * Token.driftWidthsPerSecond * dt)
                .truncatingRemainder(dividingBy: turn)
        }
    }

    /// The wave's height in points: at most 1.25 on the 18 pt ribbon, and never past the ribbon's top or bottom, so
    /// an empty ribbon stays empty and a full one full.
    func amplitude(waterline: CGFloat, ribbonHeight: CGFloat) -> CGFloat {
        guard !isFlat else { return 0 }
        let height = swell * Token.maxAmplitude * ribbonHeight / HourglassSamples.canvas
        return max(0, min(height, waterline, ribbonHeight - waterline))
    }

    static func sampleBuffer() -> [CGPoint] { Array(repeating: .zero, count: segments + 5) }

    /// The mask for a fill up to `waterline` in a ribbon box `side` points square: a rectangle when the edge is flat,
    /// otherwise a polygon whose top is the sine. It reaches 1 pt past the box, so the ribbon alone clips the gold.
    /// `samples` is the caller's `sampleBuffer()`, overwritten here.
    static func path(
        side: CGFloat, waterline: CGFloat, amplitude: CGFloat, phase: CGFloat, samples: inout [CGPoint]
    ) -> CGPath {
        guard waterline > 0 else { return CGPath(rect: .zero, transform: nil) }
        guard amplitude > 0 else {
            let top = waterline < side ? waterline : side + 1
            return CGPath(rect: CGRect(x: -1, y: -1, width: side + 2, height: top + 1), transform: nil)
        }
        let turn = 2 * CGFloat.pi
        for index in 0...segments {
            let x = CGFloat(index) / CGFloat(segments)
            samples[index] = CGPoint(
                x: x * side, y: waterline + amplitude * sin(turn * Token.cycles * x - phase))
        }
        samples[segments + 1] = CGPoint(x: side + 1, y: samples[segments].y)
        samples[segments + 2] = CGPoint(x: side + 1, y: -1)
        samples[segments + 3] = CGPoint(x: -1, y: -1)
        samples[segments + 4] = CGPoint(x: -1, y: samples[0].y)
        let path = CGMutablePath()
        path.addLines(between: samples)
        path.closeSubpath()
        return path
    }
}
