import SwiftUI

/// The Diagnostics window's content (design.md D11): one scroll view painting `ground` under the safe areas, a
/// section per area, each row with its name, state glyph and words (never gold), the consequence and at most one
/// fix; the footer with the time of the last check and Copy Report is a safe area bar, so rows scroll under it
/// through the system's soft scroll edge effect and a fade into `ground` instead of being cut by an opaque band.
public struct DiagnosticsView: View {
    private let state: DiagnosticsViewState
    private let actions: DiagnosticsActions

    private static let side = HaloTokens.Spacing.xl3

    public init(state: DiagnosticsViewState, actions: DiagnosticsActions) {
        self.state = state
        self.actions = actions
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: HaloTokens.Layout.sectionGap) {
                ForEach(state.sections) { section in
                    VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
                        Text(section.title)
                            .haloTextStyle(HaloTokens.Typography.titlePane)
                            .foregroundStyle(HaloTokens.Color.ink.color)
                            .accessibilityAddTraits(.isHeader)
                        VStack(alignment: .leading, spacing: HaloTokens.Spacing.lg) {
                            ForEach(section.rows) { row in
                                DiagnosticsRowView(row: row, fix: actions.fix)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, Self.side)
            .padding(.top, HaloTokens.Spacing.xl2)
            .padding(.bottom, HaloTokens.Spacing.xl2)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollEdgeEffectStyle(.soft, for: .bottom)
        .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
        .safeAreaBar(edge: .bottom, spacing: 0) {
            HStack(spacing: HaloTokens.Spacing.md) {
                Text(state.checkedAtText)
                    .haloTextStyle(HaloTokens.Typography.monoMeta)
                    .foregroundStyle(HaloTokens.Color.ink3.color)
                Spacer(minLength: HaloTokens.Spacing.md)
                Button(state.copyReportTitle) { actions.copyReport() }
                    .buttonStyle(HaloButtonStyle(.secondary))
            }
            .padding(.horizontal, Self.side)
            .padding(.top, HaloTokens.Spacing.md)
            .padding(.bottom, HaloTokens.Spacing.xl2)
            // Rows fade into ground over the bar's top edge, so none shows through the time or the button.
            .background {
                LinearGradient(
                    stops: [
                        .init(color: HaloTokens.Color.ground.color.opacity(0), location: 0),
                        .init(color: HaloTokens.Color.ground.color, location: 0.3),
                    ],
                    startPoint: .top, endPoint: .bottom
                )
                .ignoresSafeArea(edges: .bottom)
            }
        }
    }
}

private struct DiagnosticsRowView: View {
    let row: DiagnosticsViewState.Row
    let fix: @MainActor @Sendable (String) -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.md) {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
                HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.md) {
                    Text(row.name)
                        .haloTextStyle(HaloTokens.Typography.label)
                        .foregroundStyle(HaloTokens.Color.ink.color)
                        .frame(width: 168, alignment: .leading)
                    HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
                        StatusGlyph(row.status)
                            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                        Text(row.words)
                            .haloTextStyle(HaloTokens.Typography.body)
                            .foregroundStyle(HaloTokens.Color.ink.color)
                            .fixedSize(horizontal: false, vertical: true)
                        if let hallmark = row.hallmark {
                            HallmarkView(text: hallmark)
                        }
                    }
                }
                if let consequence = row.consequence {
                    Text(consequence)
                        .haloTextStyle(HaloTokens.Typography.callout)
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 168 + HaloTokens.Spacing.md)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(row.accessibilityLabel)
            .accessibilityValue(row.accessibilityValue)
            if let rowFix = row.fix {
                Button {
                    fix(rowFix.id)
                } label: {
                    if let symbol = rowFix.symbol {
                        Label(rowFix.title, systemImage: symbol)
                    } else {
                        Text(rowFix.title)
                    }
                }
                .buttonStyle(HaloButtonStyle(.secondary))
            }
        }
    }
}
