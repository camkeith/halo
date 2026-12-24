import SwiftUI

/// The launch Terms sheet (update-legal-terms OD-15): Agree records the bundled terms, Quit leaves Halo. It is not
/// dismissible any other way. Both document names are links that stay inside Halo.
public struct TermsAssentSheet: View {
    public static let title = "Terms of Service"
    public static let message =
        "By clicking Agree, you agree to the Terms of Service, which include binding individual arbitration and a waiver of class actions and jury trials (you can opt out within 30 days), and you acknowledge the Privacy Policy."
    public static let agreeTitle = "Agree"
    public static let quitTitle = "Quit"
    public static let width: CGFloat = 480

    private let openTerms: @MainActor () -> Void
    private let openPrivacy: @MainActor () -> Void
    private let agree: @MainActor () -> Void
    private let quit: @MainActor () -> Void

    public init(
        openTerms: @escaping @MainActor () -> Void, openPrivacy: @escaping @MainActor () -> Void,
        agree: @escaping @MainActor () -> Void, quit: @escaping @MainActor () -> Void
    ) {
        self.openTerms = openTerms
        self.openPrivacy = openPrivacy
        self.agree = agree
        self.quit = quit
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
            Text(Self.title)
                .haloTextStyle(HaloTokens.Typography.headline)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .accessibilityAddTraits(.isHeader)
            Text(LegalAssentText.attributed(Self.message))
                .haloTextStyle(HaloTokens.Typography.body)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .tint(HaloTokens.Color.ink.color)
                .fixedSize(horizontal: false, vertical: true)
                .environment(
                    \.openURL,
                    OpenURLAction { url in
                        LegalAssentText.handle(url, openTerms: openTerms, openPrivacy: openPrivacy)
                        return .handled
                    })
            HStack(spacing: HaloTokens.Spacing.sm) {
                Spacer(minLength: HaloTokens.Spacing.md)
                Button(Self.quitTitle, action: quit)
                    .buttonStyle(HaloButtonStyle(.secondary))
                Button(Self.agreeTitle, action: agree)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(HaloButtonStyle(.primary))
            }
        }
        .padding(HaloTokens.Spacing.xl2)
        .frame(width: Self.width, alignment: .leading)
        .frame(minHeight: 200)
        .background(HaloTokens.Color.surface.color, ignoresSafeAreaEdges: .all)
        .interactiveDismissDisabled(true)
    }
}
