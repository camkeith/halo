import SwiftUI

/// The closed island's working-chat indicator. The host owns visibility and the 30-second delay.
public struct AskWorkingRing: View {
    static let ink = HaloTokens.Color.ink2
    private static let diameter: CGFloat = 12
    private static let lineWidth: CGFloat = 1
    private static let secondsPerTurn = 2.4

    private let count: Int
    private let writing: Bool
    private let reduceMotion: Bool
    private let onOpen: () -> Void
    @State private var phase: Double = 0
    @State private var startedAt: ContinuousClock.Instant?

    public init(count: Int, writing: Bool, reduceMotion: Bool, onOpen: @escaping () -> Void = {}) {
        self.count = count
        self.writing = writing
        self.reduceMotion = reduceMotion
        self.onOpen = onOpen
    }

    var countText: String { count.formatted() }

    var accessibilityValue: String {
        let chats = count == 1 ? "\(countText) chat" : "\(countText) chats"
        return writing ? "Writing in \(chats)" : "\(chats) waiting"
    }

    var angularVelocity: Double { writing && !reduceMotion ? 360 / Self.secondsPerTurn : 0 }

    public var body: some View {
        Button(action: onOpen) {
            HStack(spacing: HaloTokens.Spacing.xs) {
                TimelineView(.animation(paused: angularVelocity == 0)) { _ in
                    ZStack {
                        Circle().strokeBorder(Self.ink.color.opacity(0.35), lineWidth: Self.lineWidth)
                        Circle().inset(by: Self.lineWidth / 2).trim(from: 0, to: 0.25)
                            .stroke(Self.ink.color, lineWidth: Self.lineWidth)
                            .rotationEffect(.degrees(angle(at: .now)))
                    }
                    .frame(width: Self.diameter, height: Self.diameter)
                }
                Text(countText)
                    .haloTextStyle(HaloTokens.Typography.monoMeta)
                    .foregroundStyle(Self.ink.color)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Open chats")
        .accessibilityValue(accessibilityValue)
        .onChange(of: angularVelocity, initial: true) { old, new in
            let now = ContinuousClock.now
            phase = angle(at: now, velocity: old)
            startedAt = new == 0 ? nil : now
        }
    }

    private func angle(at now: ContinuousClock.Instant, velocity: Double? = nil) -> Double {
        guard let startedAt else { return phase }
        let elapsed = (now - startedAt).components
        let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
        return (phase + seconds * (velocity ?? angularVelocity)).truncatingRemainder(dividingBy: 360)
    }
}
