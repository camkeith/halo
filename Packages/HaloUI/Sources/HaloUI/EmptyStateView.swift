import SwiftUI

/// The detail column before there is anything to show. Top-leading, never centered (DESIGN.md).
public struct EmptyStateView: View {
    public init() {}

    public var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
            Text("Nothing here yet")
                .haloTextStyle(HaloTokens.Typography.titleEmpty)
                .foregroundStyle(HaloTokens.Color.ink.color)
            Text("Dictation and meetings arrive in later builds.")
                .haloTextStyle(HaloTokens.Typography.body)
                .foregroundStyle(HaloTokens.Color.ink2.color)
        }
        .padding(HaloTokens.Layout.contentInset)
        .frame(
            idealWidth: HaloTokens.Layout.readingMeasure,
            maxWidth: .infinity,
            maxHeight: .infinity,
            alignment: .topLeading
        )
        .background(HaloTokens.Color.ground.color)
    }
}

#Preview("Light") {
    let _ = try? HaloFonts.registerBundledFonts()
    EmptyStateView()
        .preferredColorScheme(.light)
}

#Preview("Dark") {
    let _ = try? HaloFonts.registerBundledFonts()
    EmptyStateView()
        .preferredColorScheme(.dark)
}
