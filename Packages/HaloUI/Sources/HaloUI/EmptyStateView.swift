import SwiftUI

/// The detail column before there is anything to show: a scrolling, top-leading detail whose `ground`
/// runs under the floating sidebar and the toolbar, while the text stays inside the safe area.
/// The title is Archivo and the sentence is SF Pro. Never centered, and no button (DESIGN.md).
public struct EmptyStateView: View {
    private let title: String
    private let sentence: String

    public init(
        title: String = "Nothing here yet",
        sentence: String = "Dictations and meetings you record on this Mac appear here."
    ) {
        self.title = title
        self.sentence = sentence
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
                Text(title)
                    .haloTextStyle(HaloTokens.Typography.titleEmpty)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                Text(sentence)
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
