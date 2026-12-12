import SwiftUI

/// A focused sheet for confirmations that use Halo's destructive button colors.
struct HaloDestructiveConfirmation: View {
    let title: String
    var message: String? = nil
    let confirmTitle: String
    let cancel: @MainActor () -> Void
    let confirm: @MainActor () -> Void

    @FocusState private var cancelFocused: Bool

    var body: some View {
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
                Spacer()
                Button("Cancel", role: .cancel, action: cancel)
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(HaloButtonStyle(.secondary))
                    .focused($cancelFocused)
                Button(confirmTitle, role: .destructive, action: confirm)
                    .buttonStyle(HaloButtonStyle(.destructive))
            }
        }
        .defaultFocus($cancelFocused, true)
        .frame(width: 320)
        .padding(HaloTokens.Spacing.xl2)
        .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
    }
}
