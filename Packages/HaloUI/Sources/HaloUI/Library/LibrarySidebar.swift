import SwiftUI

/// The sidebar (design.md D2): the visible primary sections with no header, then the Library group (Memory, Folders and
/// Tags as disclosure trees, Trash), then the footer. Each primary row names its Command-digit in its help tag,
/// never inside the row (DESIGN.md Sidebar). Counts are ink-2.
struct LibrarySidebar: View {
    @Binding var state: LibraryWindowState
    let actions: LibraryActions
    let accessory: AnyView?
    let footerAccessory: AnyView?

    @State private var foldersExpanded = true
    @State private var tagsExpanded = true

    var body: some View {
        // The footer sits below the list, not over it: a long list (Calendar's calendars) scrolled under an inset
        // footer and showed through it.
        VStack(spacing: 0) {
            list
            VStack(spacing: 0) {
                if let footerAccessory { footerAccessory }
                SidebarFooter(footer: state.footer, open: actions.openModelSettings)
            }
        }
    }

    private var list: some View {
        List(selection: selection) {
            ForEach(state.registry.visibleSections(in: .primary), id: \.self) { section in
                SidebarRow(
                    title: section.title, systemImage: section.systemImage,
                    count: section == .ask ? state.askWorkingCount : section == .inbox ? state.inboxCount : nil,
                    countKind: section == .ask ? .chat : nil
                )
                .sidebarHover(selected: state.destination == .section(section))
                .help(help(for: section))
                .tag(LibraryDestination.section(section))
            }
            let library = state.registry.visibleSections(in: .library, trashCount: state.trash.count)
            if !library.isEmpty {
                Section("Library") {
                    if library.contains(.memory) {
                        SidebarRow(
                            title: LibrarySection.memory.title, systemImage: LibrarySection.memory.systemImage,
                            count: nil
                        )
                        .sidebarHover(selected: state.destination == .section(.memory))
                        .tag(LibraryDestination.section(.memory))
                    }
                    if library.contains(.folders) { folders }
                    if library.contains(.tags) { tags }
                    if library.contains(.trash), state.showsTrash {
                        SidebarRow(
                            title: LibrarySection.trash.title, systemImage: LibrarySection.trash.systemImage,
                            count: state.trash.count, countKind: nil
                        )
                        .sidebarHover(selected: state.destination == .section(.trash))
                        .tag(LibraryDestination.section(.trash))
                    }
                }
            }
            ForEach(state.registry.visibleSections(in: .sources), id: \.self) { section in
                SidebarRow(title: section.title, systemImage: section.systemImage, count: nil)
                    .sidebarHover(selected: state.destination == .section(section))
                    .tag(LibraryDestination.section(section))
            }
            if let accessory { accessory }
        }
        .listStyle(.sidebar)
        // Command-F with the sidebar focused focuses the toolbar search, as it does in the section's list (K9).
        .onKeyPress(phases: .down) { press in
            guard press.modifiers == .command, press.characters == "f" else { return .ignored }
            state.focusSearchRequest += 1
            return .handled
        }
    }

    private var selection: Binding<LibraryDestination?> {
        Binding(get: { state.destination }, set: { if let destination = $0 { state.select(destination) } })
    }

    private func help(for section: LibrarySection) -> String {
        guard let digit = state.registry.primaryShortcutDigit(for: section) else { return section.title }
        return "\(section.title) (\(LibraryShortcuts.section(digit: digit).display))"
    }

    private var folders: some View {
        DisclosureGroup(isExpanded: $foldersExpanded) {
            ForEach(children(of: nil)) { folder in
                FolderRow(folder: folder, state: $state, actions: actions)
            }
        } label: {
            SidebarRow(title: LibrarySection.folders.title, systemImage: LibrarySection.folders.systemImage, count: nil)
                .sidebarHover(selected: state.destination == .section(.folders))
                .contextMenu {
                    Button("New Folder…") { state.sheet = .newFolder(parentID: nil) }
                }
        }
        .tag(LibraryDestination.section(.folders))
    }

    private var tags: some View {
        DisclosureGroup(isExpanded: $tagsExpanded) {
            ForEach(TagTree.build(state.snapshot.tags)) { node in
                TagRow(node: node, state: $state, actions: actions)
            }
        } label: {
            SidebarRow(title: LibrarySection.tags.title, systemImage: LibrarySection.tags.systemImage, count: nil)
                .sidebarHover(selected: state.destination == .section(.tags))
        }
        .tag(LibraryDestination.section(.tags))
    }

    private func children(of parentID: String?) -> [LibraryFolder] {
        state.snapshot.folders.filter { $0.parentID == parentID }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

/// A sidebar count: ink-2, or on-graphite while the row draws the prominent selection.
struct SidebarCountInk: ShapeStyle {
    func resolve(in environment: EnvironmentValues) -> Color {
        (environment.backgroundProminence == .increased ? HaloTokens.Color.onGraphite : HaloTokens.Color.ink2).color
    }
}

/// A sidebar row with an optional ink-2 count on the trailing edge.
private struct SidebarRow: View {
    let title: String
    let systemImage: String
    let count: Int?
    var countKind: ItemKind? = .note

    var body: some View {
        HStack {
            Label(title, systemImage: systemImage)
            Spacer(minLength: HaloTokens.Spacing.sm)
            if let count, count > 0 {
                Text(count.formatted())
                    .haloTextStyle(HaloTokens.Typography.callout)
                    .monospacedDigit()
                    .foregroundStyle(SidebarCountInk())
                    .accessibilityLabel(countKind?.count(count) ?? "\(count) \(count == 1 ? "item" : "items")")
            }
        }
    }
}

/// One folder and its children. A drop of note rows files them here (D6).
private struct FolderRow: View {
    let folder: LibraryFolder
    @Binding var state: LibraryWindowState
    let actions: LibraryActions

    @State private var expanded = true

    var body: some View {
        let children = state.snapshot.folders.filter { $0.parentID == folder.id }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if children.isEmpty {
            row
        } else {
            DisclosureGroup(isExpanded: $expanded) {
                ForEach(children) { child in
                    FolderRow(folder: child, state: $state, actions: actions)
                }
            } label: {
                row
            }
            .tag(LibraryDestination.folder(folder.id))
        }
    }

    private var row: some View {
        SidebarRow(
            title: folder.name, systemImage: "folder", count: folder.noteCount
        )
        .sidebarHover(selected: state.destination == .folder(folder.id))
        .tag(LibraryDestination.folder(folder.id))
        .contextMenu {
            Button("New Folder…") { state.sheet = .newFolder(parentID: folder.id) }
            Button("Rename Folder…") { state.sheet = .renameFolder(id: folder.id) }
            Divider()
            Button("Delete Folder…") { state.alert = .deleteFolder(id: folder.id) }
        }
        .dropDestination(for: String.self) { rowIDs, _ in
            let notes = NoteDrag.noteIDs(rowIDs)
            guard !notes.isEmpty else { return false }
            actions.fileNotes(notes, folder.id)
            return true
        }
    }
}

/// One tag node and its children. Implied parents have no tag of their own, so no rename or delete (D11).
private struct TagRow: View {
    let node: TagNode
    @Binding var state: LibraryWindowState
    let actions: LibraryActions

    @State private var expanded = true

    var body: some View {
        if node.children.isEmpty {
            row
        } else {
            DisclosureGroup(isExpanded: $expanded) {
                ForEach(node.children) { child in
                    TagRow(node: child, state: $state, actions: actions)
                }
            } label: {
                row
            }
            .tag(LibraryDestination.tag(node.path))
        }
    }

    private var row: some View {
        SidebarRow(title: node.name, systemImage: "number", count: node.noteCount)
            .sidebarHover(selected: state.destination == .tag(node.path))
            .tag(LibraryDestination.tag(node.path))
            .contextMenu {
                if let id = node.tagID {
                    Button("Rename Tag…") { state.sheet = .renameTag(id: id) }
                    Divider()
                    Button("Delete Tag…") { state.alert = .deleteTag(id: id) }
                }
            }
            .dropDestination(for: String.self) { rowIDs, _ in
                let notes = NoteDrag.noteIDs(rowIDs)
                guard !notes.isEmpty else { return false }
                actions.tagNotes(notes, node.path)
                return true
            }
    }
}

/// The sidebar rows' hover (owner rule HOVER STATES, QA round 1 F6): the source list draws no hover of its own, so an
/// unselected row shows half the sidebar selection fill in the selection's shape, one quiet step below it. It fades
/// in over `wind` and out over the slightly slower `quick`; Reduce Motion makes it instant. A selected row shows only
/// its selection.
enum SidebarHover {
    static func fillVisible(hovering: Bool, selected: Bool) -> Bool { hovering && !selected }

    static func animation(entering: Bool, reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .easeOut(duration: entering ? HaloTokens.Motion.wind : HaloTokens.Motion.quick)
    }
}

private struct SidebarHoverModifier: ViewModifier {
    let selected: Bool
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                // The source list's selection shape: 6 pt past the row's content on each side and the full 32 pt row.
                RoundedRectangle(cornerRadius: HaloTokens.Radius.lg, style: .continuous)
                    .fill(HaloTokens.Color.sidebarSelection.color.opacity(0.5))
                    .padding(.horizontal, -(HaloTokens.Spacing.sm - HaloTokens.Spacing.xxs))
                    .padding(.vertical, -HaloTokens.Spacing.sm)
                    .opacity(SidebarHover.fillVisible(hovering: hovering, selected: selected) ? 1 : 0)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .onHover { inside in
                withAnimation(SidebarHover.animation(entering: inside, reduceMotion: reduceMotion)) {
                    hovering = inside
                }
            }
    }
}

extension View {
    fileprivate func sidebarHover(selected: Bool) -> some View { modifier(SidebarHoverModifier(selected: selected)) }
}

/// Rows drag their `<kind>:<id>`; only notes can be filed or tagged.
enum NoteDrag {
    static func noteIDs(_ rowIDs: [String]) -> [String] {
        rowIDs.compactMap { rowID in
            guard case .item(.note, let id) = LibraryWindowState.route(rowID: rowID) else { return nil }
            return id
        }
    }
}

/// The footer (D2): the installed dictation model in Martian Mono over "On this Mac", which opens Settings › Models;
/// with no model, a secondary button "Get a speech model" that opens it, since dictation needs one.
private struct SidebarFooter: View {
    let footer: LibraryFooter
    let open: @MainActor () -> Void
    @State private var hovering = false

    var body: some View {
        Group {
            if footer.modelName != nil {
                Button(action: open) {
                    VStack(alignment: .leading, spacing: HaloTokens.Spacing.xxs) {
                        Text(footer.title)
                            .haloTextStyle(HaloTokens.Typography.monoMeta)
                            .foregroundStyle(HaloTokens.Color.ink.color)
                        if let subtitle = footer.subtitle {
                            Text(subtitle)
                                .haloTextStyle(HaloTokens.Typography.caption)
                                .foregroundStyle(HaloTokens.Color.ink2.color)
                        }
                    }
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background {
                        if hovering {
                            RoundedRectangle(cornerRadius: HaloTokens.Radius.md)
                                .fill(HaloTokens.Color.selection.color.opacity(0.6))
                                .allowsHitTesting(false)
                        }
                    }
                    .contentShape(Rectangle())
                    .onHover { hovering = $0 }
                }
                .buttonStyle(.plain)
            } else {
                Button(action: open) {
                    Label(footer.title, systemImage: "arrow.down.circle")
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .buttonStyle(HaloButtonStyle(.secondary, size: .small))
            }
        }
        // The footer takes the column's width and never asks for more, so the sidebar keeps its width whatever the
        // footer says (a status change never moves the layout).
        .frame(minWidth: 0, idealWidth: 0, maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, HaloTokens.Layout.contentInset)
        .padding(.vertical, HaloTokens.Spacing.md)
        .accessibilityLabel(footer.accessibilityLabel)
        .help("Models settings")
    }
}
