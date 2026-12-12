import SwiftUI

/// The shared card for notices in a Halo window and on the nonactivating notification panel.
public struct NotificationToast: View {
    private enum Control: Hashable {
        case action
        case dismiss
    }

    private let message: String
    private let detail: String?
    private let actionTitle: String?
    private let actionHint: String?
    private let onAction: (() -> Void)?
    private let onDismiss: () -> Void
    private let onHoverChanged: (Bool) -> Void
    private let onFocusChanged: (Bool) -> Void
    @FocusState private var focusedControl: Control?
    @Environment(\.colorSchemeContrast) private var contrast

    public init(
        message: String, detail: String? = nil, actionTitle: String? = nil, actionHint: String? = nil,
        onAction: (() -> Void)? = nil, onDismiss: @escaping () -> Void,
        onHoverChanged: @escaping (Bool) -> Void = { _ in },
        onFocusChanged: @escaping (Bool) -> Void = { _ in }
    ) {
        self.message = message
        self.detail = detail
        self.actionTitle = actionTitle
        self.actionHint = actionHint
        self.onAction = onAction
        self.onDismiss = onDismiss
        self.onHoverChanged = onHoverChanged
        self.onFocusChanged = onFocusChanged
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: HaloTokens.Radius.xl, style: .continuous)
        let outline = contrast == .increased ? HaloTokens.Color.border : HaloTokens.Color.rule

        VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
            HStack(alignment: .top, spacing: HaloTokens.Spacing.sm) {
                VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
                    Text(verbatim: message)
                        .haloTextStyle(HaloTokens.Typography.headline)
                        .foregroundStyle(HaloTokens.Color.ink.color)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(Text(verbatim: message))

                    if let detail, !detail.isEmpty {
                        Text(verbatim: detail)
                            .haloTextStyle(HaloTokens.Typography.body)
                            .foregroundStyle(HaloTokens.Color.ink2.color)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel(Text(verbatim: detail))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 16)
                }
                .buttonStyle(HaloButtonStyle(.plain, size: .small))
                .accessibilityLabel("Dismiss notification")
                .help("Dismiss notification")
                .focused($focusedControl, equals: .dismiss)
            }

            if let actionTitle, !actionTitle.isEmpty, let onAction {
                Button(action: onAction) { Text(verbatim: actionTitle) }
                    .buttonStyle(HaloButtonStyle(.secondary, size: .small))
                    .accessibilityHint(Text(verbatim: actionHint ?? ""))
                    .focused($focusedControl, equals: .action)
            }
        }
        .padding(HaloTokens.Spacing.md)
        .frame(minWidth: 0, maxWidth: 360, alignment: .leading)
        .background(HaloTokens.Color.surface.color, in: shape)
        .overlay { shape.strokeBorder(outline.color, lineWidth: 1).allowsHitTesting(false) }
        .contentShape(shape)
        .onHover(perform: onHoverChanged)
        .onChange(of: focusedControl != nil) { _, focused in onFocusChanged(focused) }
        .accessibilityElement(children: .contain)
    }
}
