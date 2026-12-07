import SwiftUI

/// The main window: the shipped sections of `LibrarySectionRegistry.shipping`. The detail is an empty state or a
/// top-leading list. Empty sections have no button, because this build cannot start a recording or a note from here.
public struct MainWindowView: View {
    private let snapshot: LibrarySnapshot
    @State private var section: LibrarySection? = .home

    public init(snapshot: LibrarySnapshot = .empty) {
        self.snapshot = snapshot
    }

    public var body: some View {
        let state = LibraryViewState(section: section ?? .home, snapshot: snapshot)
        NavigationSplitView {
            List(selection: $section) {
                ForEach(LibrarySectionRegistry.shipping.visibleSections, id: \.self) { item in
                    Label(item.title, systemImage: item.systemImage)
                        .tag(item)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(
                min: HaloTokens.Layout.sidebarMin,
                ideal: HaloTokens.Layout.sidebarIdeal,
                max: HaloTokens.Layout.sidebarMax
            )
        } detail: {
            detail(state)
                .navigationTitle(state.navigationTitle)
        }
        // The hosting controller makes this the window's minimum size (design.md R17).
        .frame(minWidth: HaloTokens.Layout.mainWindowWidthMin, minHeight: HaloTokens.Layout.mainWindowHeightMin)
    }

    @ViewBuilder private func detail(_ state: LibraryViewState) -> some View {
        if state.isEmpty {
            EmptyStateView(title: state.emptyTitle, sentence: state.emptySentence)
        } else {
            LibraryListView(rows: state.rows)
        }
    }
}

/// A non-empty section: title and timestamp, top-leading, in one scroll view. No cards, no illustrations, no gold.
private struct LibraryListView: View {
    let rows: [LibraryListRow]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
                ForEach(rows) { row in
                    VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
                        Text(row.title)
                            .haloTextStyle(HaloTokens.Typography.headline)
                            .foregroundStyle(HaloTokens.Color.ink.color)
                        Text(row.timestamp)
                            .haloTextStyle(HaloTokens.Typography.monoMeta)
                            .foregroundStyle(HaloTokens.Color.ink2.color)
                    }
                    .frame(maxWidth: .infinity, minHeight: HaloTokens.Layout.listRow, alignment: .topLeading)
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(HaloTokens.Layout.contentInset)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
    }
}

#Preview("Light") {
    let _ = try? HaloFonts.registerBundledFonts()
    MainWindowView()
        .preferredColorScheme(.light)
}

#Preview("Dark") {
    let _ = try? HaloFonts.registerBundledFonts()
    MainWindowView()
        .preferredColorScheme(.dark)
}

#Preview("Filled") {
    let _ = try? HaloFonts.registerBundledFonts()
    let older = Date(timeIntervalSince1970: 1_700_000_000)
    let newer = Date(timeIntervalSince1970: 1_700_000_300)
    MainWindowView(
        snapshot: LibrarySnapshot(
            meetings: [LibraryItem(id: "m", title: "Standup", createdAt: older)],
            notes: [LibraryItem(id: "n", title: "Shopping", createdAt: newer)],
            dictations: [LibraryItem(id: "d", title: "Dictation", createdAt: older)]
        )
    )
}
