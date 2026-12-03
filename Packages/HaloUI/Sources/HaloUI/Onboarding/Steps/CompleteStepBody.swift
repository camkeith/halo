import SwiftUI

/// The Complete step's rows (design.md D13): each permission's state, each model's hallmark or state, and the
/// fastest test.
struct CompleteStepBody: View {
    let rows: [CompletionRow]

    var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
            ForEach(rows) { row in
                HStack(spacing: HaloTokens.Spacing.md) {
                    Text(row.name)
                        .haloTextStyle(HaloTokens.Typography.label)
                        .foregroundStyle(HaloTokens.Color.ink.color)
                        .frame(width: 112, alignment: .leading)
                    switch row.kind {
                    case .status(let status):
                        HStack(spacing: HaloTokens.Spacing.sm) {
                            StatusGlyph(status)
                            Text(row.value)
                                .haloTextStyle(HaloTokens.Typography.callout)
                                .foregroundStyle(HaloTokens.Color.ink2.color)
                        }
                    case .hallmark:
                        HallmarkView(text: row.value)
                    case .figure:
                        Text(row.value)
                            .haloTextStyle(HaloTokens.Typography.monoMeta)
                            .foregroundStyle(HaloTokens.Color.ink.color)
                    }
                }
                .frame(minHeight: 22)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(row.name)
                .accessibilityValue(row.value)
            }
        }
    }
}
