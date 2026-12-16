import SwiftUI

/// The input level as an instrument scale (design.md D10): 40 ticks, 2 pt wide on a 4 pt pitch, from -60 to
/// 0 dBFS. Lit ticks are `goldInk` only while Halo is listening. A level that is not listening, such as the
/// Dictation settings meter, uses `ink`. The highest tick of the last second stays lit. Scale labels in Martian
/// Mono. The timeline pauses once the level has been below -90 dBFS for 1 s, and the meter steps without easing
/// (also under Reduce Motion).
public struct LevelMeterView: View {
    nonisolated public static let tickCount = 40
    nonisolated public static let floorDBFS = -60.0

    private static let tickWidth: CGFloat = 2
    private static let pitch: CGFloat = 4
    private static let tickHeight: CGFloat = 12
    private static let scaleWidth = CGFloat(tickCount - 1) * pitch + tickWidth
    private static let labelGap: CGFloat = 4
    private static let height = tickHeight + labelGap + HaloTokens.Typography.monoMeta.lineHeight

    private let level: Double
    private let listening: Bool

    @State private var peak = -Double.infinity
    @State private var peakAt = Date.distantPast
    @State private var quiet = false
    @State private var quietSince: Date?
    @State private var spokenValue: String
    @State private var spokenAt = Date.distantPast

    /// `level` in dBFS; anything at or below -60 lights nothing. `listening` paints lit ticks in gold.
    public init(level: Double, listening: Bool) {
        self.level = level
        self.listening = listening
        _spokenValue = State(initialValue: Self.accessibilityValue(for: level))
    }

    /// Gold while Halo is listening, otherwise ink. Settings uses ink so the pane stays free of gold.
    nonisolated public static func litColor(listening: Bool) -> ColorToken {
        listening ? HaloTokens.Color.goldInk : HaloTokens.Color.ink
    }

    /// The level rounded to 5 dB, as VoiceOver reads it: -18.4 dBFS is "-20 dB".
    nonisolated public static func accessibilityValue(for level: Double) -> String {
        guard level.isFinite, level >= floorDBFS else { return "Below -60 dB" }
        let rounded = Int((min(level, 0) / 5).rounded()) * 5
        return "\(rounded) dB"
    }

    /// The tick threshold: tick 0 is -60 dBFS and tick 39 is 0 dBFS.
    nonisolated static func threshold(ofTick index: Int) -> Double {
        floorDBFS + -floorDBFS * Double(index) / Double(tickCount - 1)
    }

    /// The number of lit ticks for a level.
    nonisolated static func litTicks(for level: Double) -> Int {
        guard level.isFinite else { return 0 }
        return (0..<tickCount).filter { threshold(ofTick: $0) <= level }.count
    }

    public var body: some View {
        TimelineView(.animation(minimumInterval: nil, paused: quiet)) { context in
            Canvas { canvas, _ in
                draw(in: &canvas, now: context.date)
            }
        }
        .frame(width: Self.scaleWidth, height: Self.height)
        .onChange(of: level, initial: true) { _, newLevel in
            record(newLevel, at: Date())
        }
        .task(id: quietSince) {
            guard let since = quietSince else { return }
            try? await Task.sleep(for: .seconds(max(0, 1 - Date().timeIntervalSince(since))))
            if !Task.isCancelled { quiet = true }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Input level")
        .accessibilityValue(spokenValue)
    }

    private func record(_ newLevel: Double, at now: Date) {
        if newLevel >= peak || now.timeIntervalSince(peakAt) > 1 {
            peak = newLevel
            peakAt = now
        }
        if newLevel < -90 {
            if quietSince == nil { quietSince = now }
        } else {
            quietSince = nil
            quiet = false
        }
        if now.timeIntervalSince(spokenAt) >= 0.5 {
            spokenValue = Self.accessibilityValue(for: newLevel)
            spokenAt = now
        }
    }

    private func draw(in canvas: inout GraphicsContext, now: Date) {
        let lit = Self.litTicks(for: level)
        let peakTick = now.timeIntervalSince(peakAt) <= 1 ? Self.litTicks(for: peak) - 1 : -1
        let litColor = Self.litColor(listening: listening).color
        let unlitColor = HaloTokens.Color.rule.color
        for index in 0..<Self.tickCount {
            let rect = CGRect(x: CGFloat(index) * Self.pitch, y: 0, width: Self.tickWidth, height: Self.tickHeight)
            let on = index < lit || index == peakTick
            canvas.fill(Path(rect), with: .color(on ? litColor : unlitColor))
        }
        let labels: [(text: String, tick: Int, anchor: UnitPoint)] = [
            ("-60", 0, .topLeading), ("-40", 13, .top), ("-20", 26, .top), ("0", 39, .topTrailing),
        ]
        let y = Self.tickHeight + Self.labelGap
        for label in labels {
            let x: CGFloat =
                switch label.anchor {
                case .topLeading: 0
                case .topTrailing: Self.scaleWidth
                default: CGFloat(label.tick) * Self.pitch + Self.tickWidth / 2
                }
            let text = Text(label.text)
                .font(HaloFonts.font(HaloTokens.Typography.monoMeta))
                .foregroundStyle(HaloTokens.Color.ink3.color)
            canvas.draw(text, at: CGPoint(x: x, y: y), anchor: label.anchor)
        }
    }
}
