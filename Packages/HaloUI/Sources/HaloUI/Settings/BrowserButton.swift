import SwiftUI

/// A control that leaves the Mac. The arrow and the hint say it opens in the browser. The fill is the system
/// button, tinted graphite by the app accent. It is never gold.
public struct BrowserButton: View {
    private let title: String
    private let action: @MainActor () -> Void

    public init(_ title: String, action: @escaping @MainActor () -> Void) {
        self.title = title
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: HaloTokens.Spacing.xs) {
                Text(title)
                Image(systemName: "arrow.up.right")
                    .accessibilityHidden(true)
            }
        }
        .accessibilityHint("Opens in your browser")
    }
}
