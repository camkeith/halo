import SwiftUI

/// The semantic state of a check or a permission row (DESIGN.md "Row states"). Never gold.
public enum HealthStatus: String, Sendable, Equatable, CaseIterable {
    case ready, attention, problem, info
    /// Not set up yet, or waiting on macOS.
    case pending
}

/// A state glyph in its semantic color. Decorative: the row's words carry the meaning for VoiceOver.
public struct StatusGlyph: View {
    private let status: HealthStatus

    public init(_ status: HealthStatus) {
        self.status = status
    }

    public var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(color.color)
            .frame(width: 16, height: 16)
            .accessibilityHidden(true)
    }

    private var symbol: String {
        switch status {
        case .ready: "checkmark.circle.fill"
        case .attention: "exclamationmark.triangle.fill"
        case .problem: "xmark.octagon.fill"
        case .info: "info.circle"
        case .pending: "circle.dashed"
        }
    }

    private var color: ColorToken {
        switch status {
        case .ready: HaloTokens.Color.success
        case .attention: HaloTokens.Color.warning
        case .problem: HaloTokens.Color.error
        case .info, .pending: HaloTokens.Color.ink3
        }
    }
}
