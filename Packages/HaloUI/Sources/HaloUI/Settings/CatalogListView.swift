import SwiftUI

/// The See All sheet's content (add-llm-service D16): every entry of the bundled catalog in the Best rows' anatomy,
/// with Download under the one cartouche. Opening it makes no network request; only Download does.
public struct CatalogListView: View {
    public static let size = CGSize(width: 560, height: 500)

    private let rows: [LanguageModelsViewState.BestRow]
    private let labLine: String?
    private let download: @MainActor (String) -> Void
    private let done: @MainActor () -> Void

    public init(
        rows: [LanguageModelsViewState.BestRow], labLine: String?, download: @escaping @MainActor (String) -> Void,
        done: @escaping @MainActor () -> Void
    ) {
        self.rows = rows
        self.labLine = labLine
        self.download = download
        self.done = done
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(LanguageModelsViewState.catalogTitle)
                .haloTextStyle(HaloTokens.Typography.titlePane)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .padding(.horizontal, HaloTokens.Spacing.xl2)
                .padding(.top, HaloTokens.Spacing.xl)
                .padding(.bottom, HaloTokens.Spacing.sm)
            Form {
                Section {
                    ForEach(rows) { row in
                        BestRowView(row: row, download: download)
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            // The grouped form insets its section by 20 pt; the margin lines it up with the title's 24 pt.
            .contentMargins(.horizontal, HaloTokens.Spacing.xs, for: .scrollContent)
            .scrollBounceBehavior(.basedOnSize)
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
                if let labLine { SettingsLine(text: labLine) }
                HStack(alignment: .center, spacing: HaloTokens.Spacing.md) {
                    LeavesMacCartouche(ModelsSettingsViewState.leavesMac)
                    Spacer(minLength: 0)
                    Button(LanguageModelsViewState.catalogDone, action: done)
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(.horizontal, HaloTokens.Spacing.xl2)
            .padding(.top, HaloTokens.Spacing.xs)
            .padding(.bottom, HaloTokens.Spacing.xl)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background(HaloTokens.Color.ground.color)
    }
}
