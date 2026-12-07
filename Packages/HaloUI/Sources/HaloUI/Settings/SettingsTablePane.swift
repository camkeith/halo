import SwiftUI

/// The chrome of the Settings panes that list rows (Dictionary and Snippets, add-personalization D16): a header, the
/// list and a footer. The list is the pane's only scroll view and fills the window; the header and footer are bars in
/// its safe area, so the rows scroll under them behind the system's soft scroll edge effect and a fade into `ground`,
/// never a hard cut, and the ground runs under the toolbar with no band.
struct SettingsTablePane<Header: View, Content: View, Footer: View>: View {
    /// What a `.inset` table adds to its own 16 pt so its rows line up with the header's 24 pt.
    static var tableMargin: CGFloat { SettingsPane<EmptyView>.sideInset - HaloTokens.Spacing.lg }

    @ViewBuilder let header: Header
    @ViewBuilder let content: Content
    @ViewBuilder let footer: Footer

    var body: some View {
        content
            .scrollContentBackground(.hidden)
            .scrollEdgeEffectStyle(.soft, for: .vertical)
            .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
            .safeAreaBar(edge: .top, spacing: 0) {
                header
                    .padding(.horizontal, SettingsPane<EmptyView>.sideInset)
                    .padding(.top, HaloTokens.Spacing.sm)
                    .padding(.bottom, HaloTokens.Spacing.md)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background { Self.fade(from: .top).ignoresSafeArea(edges: .top) }
            }
            .safeAreaBar(edge: .bottom, spacing: 0) {
                footer
                    .padding(.horizontal, SettingsPane<EmptyView>.sideInset)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background { Self.fade(from: .bottom).ignoresSafeArea(edges: .bottom) }
            }
    }

    /// `ground` behind a bar's controls, fading out toward the rows, so a row passing under it dissolves.
    private static func fade(from edge: VerticalEdge) -> some View {
        let ground = HaloTokens.Color.ground.color
        let stops: [Gradient.Stop] = [
            .init(color: ground, location: 0), .init(color: ground, location: 0.7),
            .init(color: ground.opacity(0), location: 1),
        ]
        return LinearGradient(
            stops: stops, startPoint: edge == .top ? .top : .bottom, endPoint: edge == .top ? .bottom : .top)
    }
}

/// A table pane's empty state, inside the list's place under the header (DESIGN.md "Empty states"): the Archivo
/// title, one sentence, one action and a footnote, top-leading, never centered. Its scroll view is the pane's one.
struct SettingsTableEmptyState: View {
    let title: String
    let sentence: String
    var actionTitle: String?
    var footnote: String?
    var action: @MainActor () -> Void = {}

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
                Text(title)
                    .haloTextStyle(HaloTokens.Typography.titleEmpty)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                    .accessibilityAddTraits(.isHeader)
                Text(sentence)
                    .haloTextStyle(HaloTokens.Typography.body)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                    .fixedSize(horizontal: false, vertical: true)
                if let actionTitle {
                    Button(actionTitle, action: action)
                        .buttonStyle(HaloButtonStyle(.secondary))
                        .padding(.top, HaloTokens.Spacing.sm)
                }
                if let footnote {
                    SettingsLine(text: footnote)
                        .padding(.top, HaloTokens.Spacing.md)
                }
            }
            .padding(.horizontal, SettingsPane<EmptyView>.sideInset)
            .padding(.top, HaloTokens.Spacing.xl2)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}
