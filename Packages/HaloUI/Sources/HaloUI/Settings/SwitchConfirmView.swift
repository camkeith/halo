import SwiftUI

/// The Use as Main Model... popover's content (add-llm-service D16): the question, one cost sentence first, then
/// Cancel and Switch. A refused switch (a failed quick check) keeps Switch off and says why.
public struct SwitchConfirmView: View {
    public static let width: CGFloat = 320

    private let popover: LanguageModelsViewState.SwitchPopover
    private let cancel: @MainActor () -> Void
    private let confirm: @MainActor () -> Void

    public init(
        popover: LanguageModelsViewState.SwitchPopover, cancel: @escaping @MainActor () -> Void,
        confirm: @escaping @MainActor () -> Void
    ) {
        self.popover = popover
        self.cancel = cancel
        self.confirm = confirm
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
            Text(popover.title)
                .haloTextStyle(HaloTokens.Typography.headline)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .fixedSize(horizontal: false, vertical: true)
            Text(popover.cost)
                .haloTextStyle(HaloTokens.Typography.callout)
                .foregroundStyle(HaloTokens.Color.ink2.color)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: HaloTokens.Spacing.sm) {
                Spacer(minLength: 0)
                Button(LanguageModelsViewState.cancelTitle, action: cancel)
                    .keyboardShortcut(.cancelAction)
                Button(LanguageModelsViewState.switchTitle, action: confirm)
                    .buttonStyle(HaloButtonStyle(.primary, size: .small))
                    .disabled(!popover.switchEnabled)
            }
        }
        .padding(HaloTokens.Spacing.lg)
        .frame(width: Self.width, alignment: .leading)
        .background(HaloTokens.Color.surface.color)
    }
}
