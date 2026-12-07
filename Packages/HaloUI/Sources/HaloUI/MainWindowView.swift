import AppKit
import SwiftUI

/// The Dictations section's columns, hosted by the main window (add-dictation-history D10, R6): the list as the
/// content column and the detail as the detail column of one three-column `NavigationSplitView`, so the divider
/// between them is the system's. When `whole` returns a view (there is no list to show: no dictations, history off,
/// or the library locked) the section is that one view beside the sidebar instead, so no column stands empty.
public struct DictationsColumns {
    let content: @MainActor () -> AnyView
    let detail: @MainActor () -> AnyView
    let whole: @MainActor () -> AnyView?

    public init<Content: View, Detail: View>(
        @ViewBuilder content: @escaping @MainActor () -> Content,
        @ViewBuilder detail: @escaping @MainActor () -> Detail,
        whole: @escaping @MainActor () -> AnyView? = { nil }
    ) {
        self.content = { AnyView(content()) }
        self.detail = { AnyView(detail()) }
        self.whole = whole
    }
}

/// The main window: Home, Meetings, Notes, and Dictations. The detail is an empty state or a top-leading list.
/// Empty sections have no button, because this build cannot start a recording or a note from here. With
/// `dictations` set, the Dictations section shows its list and detail as the content and detail columns.
public struct MainWindowView: View {
    private let snapshot: LibrarySnapshot
    private let externalSection: Binding<LibrarySection?>?
    private let dictations: DictationsColumns?
    private let openDictation: (@MainActor (String) -> Void)?
    private let openMeeting: (@MainActor (String) -> Void)?
    @State private var localSection: LibrarySection? = .home

    /// The window with its own section state, starting on Home.
    public init(snapshot: LibrarySnapshot = .empty) {
        self.snapshot = snapshot
        self.externalSection = nil
        self.dictations = nil
        self.openDictation = nil
        self.openMeeting = nil
    }

    /// The window on a section the App owns, so other surfaces can open it on Dictations. `openDictation` opens a
    /// dictation row of Home or the library list in the Dictations section; `openMeeting` opens a meeting row's
    /// meeting (add-meeting-capture D16).
    public init(
        snapshot: LibrarySnapshot = .empty, section: Binding<LibrarySection?>, dictations: DictationsColumns? = nil,
        openDictation: (@MainActor (String) -> Void)? = nil, openMeeting: (@MainActor (String) -> Void)? = nil
    ) {
        self.snapshot = snapshot
        self.externalSection = section
        self.dictations = dictations
        self.openDictation = openDictation
        self.openMeeting = openMeeting
    }

    private var section: Binding<LibrarySection?> { externalSection ?? $localSection }

    public var body: some View {
        let current = section.wrappedValue ?? .home
        Group {
            if current == .dictations, let whole = dictations?.whole() {
                NavigationSplitView {
                    sidebar
                } detail: {
                    whole
                        .navigationTitle(LibrarySection.dictations.title)
                }
            } else if current == .dictations, let dictations {
                NavigationSplitView {
                    sidebar
                } content: {
                    dictations.content()
                        .background(ContentToolbarSection())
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
            LibraryListView(rows: state.rows, openDictation: openDictation, openMeeting: openMeeting)
        }
    }
}

/// Gives the content column its own toolbar section (add-dictation-history "Snapshot review"). SwiftUI's three-column
/// `NavigationSplitView` adds a tracking separator only for the sidebar divider, so one toolbar section spans the list
/// and the detail. AppKit cannot give one soft scroll edge to two scroll views, so it draws a hard pocket (a band
/// with a hairline) across that section. A `NSTrackingSeparatorToolbarItem` on the divider after this column splits
/// the section, and each column's scroll view gets the system's soft edge. Nothing is painted or hidden.
private struct ContentToolbarSection: NSViewRepresentable {
    func makeNSView(context: Context) -> ContentToolbarSectionView { ContentToolbarSectionView() }
    func updateNSView(_ view: ContentToolbarSectionView, context: Context) {}
}

private final class ContentToolbarSectionView: NSView {
    static let separator = NSToolbarItem.Identifier("io.github.camkeith.halo.contentColumnSeparator")
    private var removalObserver: (any NSObjectProtocol)?

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        guard newWindow == nil, let toolbar = window?.toolbar else { return }
        stopObserving()
        if let index = toolbar.items.firstIndex(where: { $0.itemIdentifier == Self.separator }) {
            toolbar.removeItem(at: index)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let toolbar = window?.toolbar else { return }
        // SwiftUI rebuilds its items when the section's toolbar changes, which can drop the separator.
        stopObserving()
        removalObserver = NotificationCenter.default.addObserver(
            forName: NSToolbar.didRemoveItemNotification, object: toolbar, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleInstall() }
        }
        scheduleInstall()
    }

    isolated deinit {
        stopObserving()
    }

    private func stopObserving() {
        if let removalObserver { NotificationCenter.default.removeObserver(removalObserver) }
        removalObserver = nil
    }

    /// After SwiftUI has finished the pass that placed this view, so its own items and split view are in place.
    private func scheduleInstall() {
        DispatchQueue.main.async { [weak self] in self?.install() }
    }

    private func install() {
        guard let toolbar = window?.toolbar,
            !toolbar.items.contains(where: { $0.itemIdentifier == Self.separator })
        else { return }
        // The column is the split view's arranged subview that holds this view.
        var column: NSView = self
        while let parent = column.superview, !(parent is NSSplitView) { column = parent }
        guard let split = column.superview as? NSSplitView,
            let divider = split.arrangedSubviews.firstIndex(of: column),
            divider < split.arrangedSubviews.count - 1,
            let sidebarSeparator = toolbar.items.firstIndex(where: { $0 is NSTrackingSeparatorToolbarItem })
        else { return }
        // NSToolbar asks its delegate for the item, so a one-item delegate stands in for SwiftUI's during the insert.
        let vendor = SeparatorVendor(split: split, divider: divider)
        let delegate = toolbar.delegate
        toolbar.delegate = vendor
        toolbar.insertItem(withItemIdentifier: Self.separator, at: sidebarSeparator + 1)
        toolbar.delegate = delegate
    }
}

private final class SeparatorVendor: NSObject, NSToolbarDelegate {
    let split: NSSplitView
    let divider: Int

    init(split: NSSplitView, divider: Int) {
        self.split = split
        self.divider = divider
    }

    func toolbar(
        _ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        NSTrackingSeparatorToolbarItem(identifier: identifier, splitView: split, dividerIndex: divider)
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [] }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [ContentToolbarSectionView.separator]
    }
}

/// A non-empty section: title and timestamp, top-leading, in one scroll view. No cards, no illustrations, no gold.
private struct LibraryListView: View {
    let rows: [LibraryListRow]
    let openDictation: (@MainActor (String) -> Void)?
    let openMeeting: (@MainActor (String) -> Void)?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
                ForEach(rows) { row in
                    if let id = row.dictationID, let openDictation {
                        Button {
                            openDictation(id)
                        } label: {
                            label(row)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Opens it in Dictations")
                    } else if let id = row.meetingID, let openMeeting {
                        Button {
                            openMeeting(id)
                        } label: {
                            label(row)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Opens the meeting")
                    } else {
                        label(row)
                    }
                }
            }
            .padding(HaloTokens.Layout.contentInset)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
    }

    private func label(_ row: LibraryListRow) -> some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
            Text(row.title)
                .haloTextStyle(HaloTokens.Typography.headline)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .lineLimit(2)
            Text(row.timestamp)
                .haloTextStyle(HaloTokens.Typography.monoMeta)
                .foregroundStyle(HaloTokens.Color.ink2.color)
        }
        .frame(maxWidth: .infinity, minHeight: HaloTokens.Layout.listRow, alignment: .topLeading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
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
