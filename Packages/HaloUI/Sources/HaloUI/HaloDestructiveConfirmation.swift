import SwiftUI

/// A focused sheet for confirmations that use Halo's destructive button colors.
public struct HaloDestructiveConfirmation: View {
    let title: String
    var message: String? = nil
    let confirmTitle: String
    let cancel: @MainActor () -> Void
    let confirm: @MainActor () -> Void
    /// A choice that can be undone (Move to Trash), drawn as the primary button; the destructive one moves to the
    /// leading edge, away from it.
    var alternative: (title: String, action: @MainActor () -> Void)? = nil

    public init(
        title: String, message: String? = nil, confirmTitle: String,
        cancel: @escaping @MainActor () -> Void, confirm: @escaping @MainActor () -> Void,
        alternative: (title: String, action: @MainActor () -> Void)? = nil
    ) {
        self.title = title
        self.message = message
        self.confirmTitle = confirmTitle
        self.cancel = cancel
        self.confirm = confirm
        self.alternative = alternative
    }

    @FocusState private var cancelFocused: Bool
    @State private var handled = false

    public var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
            Text(title)
                .haloTextStyle(HaloTokens.Typography.titlePane)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if let message {
                Text(message)
                    .haloTextStyle(HaloTokens.Typography.body)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: HaloTokens.Spacing.sm) {
                if alternative != nil { destructive }
                Spacer()
                Button("Cancel", role: .cancel) { handle(cancel) }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(HaloButtonStyle(.secondary))
                    .focused($cancelFocused)
                if let alternative {
                    Button(alternative.title) { handle(alternative.action) }
                        .buttonStyle(HaloButtonStyle(.primary))
                } else {
                    destructive
                }
            }
        }
        .defaultFocus($cancelFocused, true)
        .disabled(handled)
        .interactiveDismissDisabled(handled)
        .frame(width: alternative == nil ? 320 : 400)
        .padding(HaloTokens.Spacing.xl2)
        .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
    }

    private var destructive: some View {
        Button(confirmTitle, role: .destructive) { handle(confirm) }
            .buttonStyle(HaloButtonStyle(.destructive))
    }

    private func handle(_ action: @MainActor () -> Void) {
        guard !handled else { return }
        handled = true
        action()
    }
}
