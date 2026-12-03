import SwiftUI

/// The detail column before there is anything to show: a scrolling, top-leading detail whose `ground`
/// runs under the floating sidebar and the toolbar, while the text stays inside the safe area.
/// Never centered (DESIGN.md).
public struct EmptyStateView: View {
    public init() {}

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
                Text("Nothing here yet")
                    .haloTextStyle(HaloTokens.Typography.titleEmpty)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                Text("Dictations and meetings you record on this Mac appear here.")
                    .haloTextStyle(HaloTokens.Typography.body)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
            }
            .padding(HaloTokens.Layout.contentInset)
            .frame(
                idealWidth: HaloTokens.Layout.readingMeasure,
                maxWidth: .infinity,
                alignment: .topLeading
            )
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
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
