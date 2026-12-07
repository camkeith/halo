import SwiftUI

/// The Dictations section's columns, hosted by the main window (add-dictation-history D10, R6): the list as the
/// content column and the detail as the detail column of one three-column `NavigationSplitView`, so the divider
/// between them is the system's.
public struct DictationsColumns {
    let content: @MainActor () -> AnyView
    let detail: @MainActor () -> AnyView

    public init<Content: View, Detail: View>(
        @ViewBuilder content: @escaping @MainActor () -> Content,
        @ViewBuilder detail: @escaping @MainActor () -> Detail
    ) {
        self.content = { AnyView(content()) }
        self.detail = { AnyView(detail()) }
    }
}

/// The main window: Home, Meetings, Notes, and Dictations. The detail is an empty state or a top-leading list.
/// Empty sections have no button, because this build cannot start a recording or a note from here. With
/// `dictations` set, the Dictations section shows its list and detail as the content and detail columns.
public struct MainWindowView: View {
    private let snapshot: LibrarySnapshot
    private let externalSection: Binding<LibrarySection?>?
    private let dictations: DictationsColumns?
    @State private var localSection: LibrarySection? = .home

    /// The window with its own section state, starting on Home.
    public init(snapshot: LibrarySnapshot = .empty) {
        self.snapshot = snapshot
        self.externalSection = nil
        self.dictations = nil
    }

    /// The window on a section the App owns, so other surfaces can open it on Dictations.
    public init(
        snapshot: LibrarySnapshot = .empty, section: Binding<LibrarySection?>, dictations: DictationsColumns? = nil
    ) {
        self.snapshot = snapshot
        self.externalSection = section
        self.dictations = dictations
    }

    private var section: Binding<LibrarySection?> { externalSection ?? $localSection }

    public var body: some View {
        let current = section.wrappedValue ?? .home
        Group {
            if current == .dictations, let dictations {
                NavigationSplitView {
                    sidebar
                } content: {
                    dictations.content()
                        .navigationSplitViewColumnWidth(
                            min: HaloTokens.Layout.contentListMin,
                            ideal: HaloTokens.Layout.contentListIdeal,
                            max: HaloTokens.Layout.contentListMax
                        )
                } detail: {
                    dictations.detail()
                        .navigationTitle(LibrarySection.dictations.title)
                }
            } else {
                let state = LibraryViewState(section: current, snapshot: snapshot)
                NavigationSplitView {
                    sidebar
                } detail: {
                    detail(state)
                        .navigationTitle(state.navigationTitle)
                }
            }
        }
        // The hosting controller makes this the window's minimum size (design.md R17).
        .frame(minWidth: HaloTokens.Layout.mainWindowWidthMin, minHeight: HaloTokens.Layout.mainWindowHeightMin)
    }

    private var sidebar: some View {
        List(selection: section) {
            ForEach(LibrarySection.allCases, id: \.self) { item in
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
