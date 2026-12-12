import SwiftUI

/// The chrome every Settings pane shares (add-dictation design.md D11): one grouped `Form` that owns its scroll view
/// and fills the window, its content background hidden so `ground` runs under the toolbar, and 24 pt between its
/// content and the window's sides.
public struct SettingsPane<Content: View>: View {
    static var sideInset: CGFloat { HaloTokens.Spacing.xl2 }
    /// The grouped form's own section inset on macOS 26 (measured in the Settings snapshots).
    static var groupedFormInset: CGFloat { HaloTokens.Spacing.xl }

    private let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        Form {
            content
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        // A grouped form insets its sections by 20 pt inside the scroll content, so the margin adds the rest.
        .contentMargins(.horizontal, Self.sideInset - Self.groupedFormInset, for: .scrollContent)
        .scrollBounceBehavior(.basedOnSize)
        .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
        .overlay(alignment: .top) {
            // The window's titlebar is transparent, so AppKit draws no band under the toolbar; ground covers the
            // toolbar's area instead, and the rows scroll under it with no hairline.
            Color.clear
                .frame(height: 0)
                .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .top)
                .allowsHitTesting(false)
        }
    }
}

/// A secondary line inside a Settings section (an availability or device line), in `ink2`.
struct SettingsLine: View {
    let text: String

    var body: some View {
        Text(text)
            .haloTextStyle(HaloTokens.Typography.callout)
            .foregroundStyle(HaloTokens.Color.ink2.color)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A line with its one action on the trailing side.
struct SettingsActionLine: View {
    let text: String
    let title: String
    let action: @MainActor () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.md) {
            SettingsLine(text: text)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(title, action: action)
        }
    }
}
