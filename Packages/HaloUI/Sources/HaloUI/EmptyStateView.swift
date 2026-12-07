import SwiftUI

/// The detail column before there is anything to show: a scrolling, top-leading detail whose `ground`
/// runs under the floating sidebar and the toolbar, while the text stays inside the safe area.
/// The title is Archivo and the sentence is SF Pro. Never centered. One optional action (DESIGN.md "Empty states
/// use ... one action"); without `actionTitle` there is no button.
public struct EmptyStateView: View {
    private let title: String
    private let sentence: String
    private let actionTitle: String?
    private let action: (() -> Void)?

    public init(
        title: String = "Nothing here yet",
        sentence: String = "Dictations and meetings you record on this Mac appear here.",
        actionTitle: String? = nil,
        action: (() -> Void)? = nil
    ) {
        self.title = title
        self.sentence = sentence
        self.actionTitle = actionTitle
        self.action = action
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
                Text(title)
                    .haloTextStyle(HaloTokens.Typography.titleEmpty)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                if !sentence.isEmpty {
                    Text(sentence)
                        .haloTextStyle(HaloTokens.Typography.body)
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                }
                if let actionTitle, let action {
                    Button(actionTitle, action: action)
                        .buttonStyle(HaloButtonStyle(.secondary))
                        .padding(.top, HaloTokens.Spacing.sm)
                }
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
