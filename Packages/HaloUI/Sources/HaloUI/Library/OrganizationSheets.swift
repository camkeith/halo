import SwiftUI

/// The organization sheets (design.md D6), built here and reachable only with Notes: a title in SF Pro 13 semibold,
/// one field or list, the inline error under it (never an alert), Cancel, and a default button that is disabled
/// while the input is invalid.
struct OrganizationSheet: View {
    let sheet: LibrarySheet
    let state: LibraryWindowState
    let actions: LibraryActions
    let close: @MainActor () -> Void

    var body: some View {
        switch sheet {
        case .moveToFolder(let ids):
            MoveToFolderSheet(folders: state.snapshot.folders, noteCount: ids.count) { folderID in
                close()
                if let folderID { actions.fileNotes(ids, folderID.id) }
            }
        case .tags(let ids):
            TagsSheet(tags: state.snapshot.tags, current: tags(of: ids)) { change in
                close()
                guard let change else { return }
                for path in change.added { actions.tagNotes(ids, path) }
                for id in change.removed { actions.untagNotes(ids, id) }
            }
        case .newFolder(let parentID):
            FolderNameSheet(
                title: "New Folder", confirm: "Create", initial: "",
                siblings: state.snapshot.folders.filter { $0.parentID == parentID }, except: nil
            ) { name in
                close()
                if let name { actions.createFolder(name, parentID) }
            }
        case .renameFolder(let id):
            let folder = state.snapshot.folders.first { $0.id == id }
            FolderNameSheet(
                title: "Rename Folder", confirm: "Rename", initial: folder?.name ?? "",
                siblings: state.snapshot.folders.filter { $0.parentID == folder?.parentID }, except: id
            ) { name in
                close()
                if let name { actions.renameFolder(id, name) }
            }
        case .renameTag(let id):
            RenameTagSheet(tags: state.snapshot.tags, id: id, initial: tagPath(id)) { path in
                close()
                if let path { actions.renameTag(id, path) }
            }
        }
    }

    /// The tags any of the notes carry.
    private func tags(of noteIDs: [String]) -> [LibraryTag] {
        let ids = Set(noteIDs)
        let tagIDs = Set(state.snapshot.notes.filter { ids.contains($0.id) }.flatMap(\.tagIDs))
        return state.snapshot.tags.filter { tagIDs.contains($0.id) }.sorted { $0.path < $1.path }
    }

    private func tagPath(_ id: String) -> String {
        state.snapshot.tags.first { $0.id == id }?.path ?? ""
    }
}

/// The frame every organization sheet shares.
private struct SheetFrame<Content: View>: View {
    let title: String
    let confirm: String
    let canConfirm: Bool
    let onCancel: @MainActor () -> Void
    let onConfirm: @MainActor () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
            Text(title)
                .haloTextStyle(HaloTokens.Typography.headline)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .accessibilityAddTraits(.isHeader)
            content
            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(HaloButtonStyle(.secondary))
                Button(confirm, action: onConfirm)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(HaloButtonStyle(.primary))
                    .disabled(!canConfirm)
            }
            .padding(.top, HaloTokens.Spacing.xs)
        }
        .padding(HaloTokens.Spacing.xl)
        .frame(width: 380)
        .background(HaloTokens.Color.surface.color)
    }
}

/// A text field in the Touchstone input form: surface fill, border stroke, and the error stroke while invalid.
private struct HaloField: View {
    let placeholder: String
    @Binding var text: String
    let hasError: Bool
    var onSubmit: @MainActor () -> Void = {}

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: HaloTokens.Radius.md, style: .continuous)
        // The prompt in ink-3 (DESIGN.md Inputs): the system placeholder grey measures 3.87:1 on surface.
        TextField(text: $text, prompt: Text(placeholder).foregroundStyle(HaloTokens.Color.ink3.color)) {
            Text(placeholder)
        }
        .textFieldStyle(.plain)
        .haloTextStyle(HaloTokens.Typography.body)
        .foregroundStyle(HaloTokens.Color.ink.color)
        .padding(.horizontal, HaloTokens.Spacing.sm)
        .frame(height: 28)
        .background(HaloTokens.Color.surface.color, in: shape)
        .overlay {
            shape.strokeBorder(
                hasError ? HaloTokens.Color.error.color : HaloTokens.Color.border.color, lineWidth: 1)
        }
        .onSubmit { onSubmit() }
    }
}

/// New Folder… and Rename Folder: one name field. Errors: "A folder named 'x' already exists here." and
/// "Folder names can't contain /."
public struct FolderNameSheet: View {
    private let title: String
    private let confirm: String
    private let siblings: [LibraryFolder]
    private let except: String?
    private let done: @MainActor (String?) -> Void
    @State private var name: String

    /// `done` receives the trimmed name, or nil on Cancel.
    public init(
        title: String, confirm: String, initial: String, siblings: [LibraryFolder], except: String?,
        done: @escaping @MainActor (String?) -> Void
    ) {
        self.title = title
        self.confirm = confirm
        self.siblings = siblings
        self.except = except
        self.done = done
        _name = State(initialValue: initial)
    }

    public var body: some View {
        let error = OrganizationRules.folderNameError(name, siblings: siblings, except: except)
        let canUse = OrganizationRules.canUseFolderName(name, siblings: siblings, except: except)
        SheetFrame(title: title, confirm: confirm, canConfirm: canUse, onCancel: cancel, onConfirm: submit) {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
                HaloField(placeholder: "Folder name", text: $name, hasError: error != nil, onSubmit: submit)
                    .accessibilityLabel("Folder name")
                InlineError(message: error)
            }
        }
    }

    private func cancel() { done(nil) }

    private func submit() {
        guard OrganizationRules.canUseFolderName(name, siblings: siblings, except: except) else { return }
        done(name.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

/// Rename Tag: one path field. Errors: the tag rules and "A tag named 'x' already exists."
public struct RenameTagSheet: View {
    private let tags: [LibraryTag]
    private let id: String
    private let done: @MainActor (String?) -> Void
    @State private var path: String

    public init(tags: [LibraryTag], id: String, initial: String, done: @escaping @MainActor (String?) -> Void) {
        self.tags = tags
        self.id = id
        self.done = done
        _path = State(initialValue: initial)
    }

    public var body: some View {
        let error = OrganizationRules.renameTagError(path, tags: tags, except: id)
        let canUse = error == nil && !OrganizationRules.normalizedTag(path).isEmpty
        SheetFrame(title: "Rename Tag", confirm: "Rename", canConfirm: canUse, onCancel: cancel, onConfirm: submit) {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
                HaloField(placeholder: "Tag", text: $path, hasError: error != nil, onSubmit: submit)
                    .accessibilityLabel("Tag")
                InlineError(message: error)
            }
        }
    }

    private func cancel() { done(nil) }

    private func submit() {
        let normalized = OrganizationRules.normalizedTag(path)
        guard OrganizationRules.renameTagError(path, tags: tags, except: id) == nil, !normalized.isEmpty else { return }
        done(normalized)
    }
}

/// Move to Folder…: a searchable folder tree with "Top level" first; the default button is Move.
public struct MoveToFolderSheet: View {
    /// The chosen destination: a folder id, or nil for the top level.
    public struct Choice: Equatable, Sendable {
        public let id: String?
    }

    private let folders: [LibraryFolder]
    private let noteCount: Int
    private let done: @MainActor (Choice?) -> Void
    @State private var filter = ""
    /// A folder id, `topLevel`, or nil before a choice.
    @State private var selected: String?
    @State private var hoveredChoiceID: String?

    public init(folders: [LibraryFolder], noteCount: Int, done: @escaping @MainActor (Choice?) -> Void) {
        self.folders = folders
        self.noteCount = noteCount
        self.done = done
    }

    public var body: some View {
        SheetFrame(
            title: "Move \(ItemKind.note.count(noteCount)) to a Folder", confirm: "Move", canConfirm: selected != nil,
            onCancel: cancel, onConfirm: confirm
        ) {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
                HaloField(placeholder: "Search folders", text: $filter, hasError: false)
                    .accessibilityLabel("Search folders")
                let shape = RoundedRectangle(cornerRadius: HaloTokens.Radius.md, style: .continuous)
                let choices = rows
                let showsTopLevel = filter.isEmpty
                let hoveredRow: Int? =
                    if showsTopLevel && hoveredChoiceID == Self.topLevel { 0 } else {
                        choices.firstIndex { $0.folder.id == hoveredChoiceID }.map { $0 + (showsTopLevel ? 1 : 0) }
                    }
                List(selection: $selected) {
                    if showsTopLevel {
                        choice(title: "Top level", symbol: "tray.full", id: Self.topLevel)
                    }
                    ForEach(choices, id: \.folder.id) { row in
                        choice(title: row.folder.name, symbol: "folder", id: row.folder.id, depth: row.depth)
                    }
                }
                // Touchstone's field form, not the system's bordered list well (off the stone neutrals, a 1.85:1 edge).
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .ledgerSelection(hoveredRow: hoveredRow)
                .background(HaloTokens.Color.surface.color, in: shape)
                .clipShape(shape)
                .overlay { shape.strokeBorder(HaloTokens.Color.border.color, lineWidth: 1) }
                .frame(height: 220)
                .onChange(of: filter) { hoveredChoiceID = nil }
            }
        }
    }

    private static let topLevel = "\u{0}top-level"

    private func choice(title: String, symbol: String, id: String, depth: Int = 0) -> some View {
        Label(title, systemImage: symbol)
            .foregroundStyle(RowInk(token: HaloTokens.Color.ink))
            .padding(.leading, CGFloat(depth) * HaloTokens.Spacing.lg)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onHover { inside in
                if inside { hoveredChoiceID = id } else if hoveredChoiceID == id { hoveredChoiceID = nil }
            }
            .ledgerRow(selected: selected == id)
            .tag(id)
    }

    private func cancel() { done(nil) }

    private func confirm() {
        guard let selected else { return }
        done(Choice(id: selected == Self.topLevel ? nil : selected))
    }

    /// The tree in order, indented by depth; while filtering, matching folders only.
    private var rows: [(folder: LibraryFolder, depth: Int)] {
        var result: [(LibraryFolder, Int)] = []
        func walk(_ parent: String?, _ depth: Int) {
            for folder in folders.filter({ $0.parentID == parent })
                .sorted(by: { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
            {
                result.append((folder, depth))
                walk(folder.id, depth + 1)
            }
        }
        walk(nil, 0)
        guard !filter.isEmpty else { return result }
        return result.filter { TitleMatcher.score(filter, in: $0.0.name) != nil }.map { ($0.0, 0) }
    }
}

/// Tags…: the selection's tags as tokens, with autocomplete from existing paths. Removing a token untags; typing a
/// new path tags. The default button is Done.
public struct TagsSheet: View {
    /// What Done applies: paths to add and tag ids to remove.
    public struct Change: Equatable, Sendable {
        public let added: [String]
        public let removed: [String]
    }

    private let tags: [LibraryTag]
    private let current: [LibraryTag]
    private let done: @MainActor (Change?) -> Void
    @State private var added: [String] = []
    @State private var removed: Set<String> = []
    @State private var text: String

    public init(
        tags: [LibraryTag], current: [LibraryTag], initialText: String = "",
        done: @escaping @MainActor (Change?) -> Void
    ) {
        self.tags = tags
        self.current = current
        self.done = done
        _text = State(initialValue: initialText)
    }

    public var body: some View {
        let error = OrganizationRules.tagError(text)
        SheetFrame(
            title: "Tags", confirm: "Done", canConfirm: error == nil, onCancel: cancel, onConfirm: finish
        ) {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
                tokens
                HaloField(placeholder: "Add a tag", text: $text, hasError: error != nil, onSubmit: add)
                    .accessibilityLabel("Add a tag")
                // Suggestions sit right under the field they complete; the error line keeps its place below.
                let suggestions = self.suggestions
                if !suggestions.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(suggestions, id: \.self) { path in
                            Button("#" + path) {
                                text = path
                                add()
                            }
                            .buttonStyle(.plain)
                            .haloTextStyle(HaloTokens.Typography.body)
                            .foregroundStyle(HaloTokens.Color.ink.color)
                            .frame(height: HaloTokens.Layout.compactRow)
                        }
                    }
                }
                InlineError(message: error)
            }
        }
    }

    private var shown: [(id: String?, path: String)] {
        current.filter { !removed.contains($0.id) }.map { ($0.id, $0.path) } + added.map { (nil, $0) }
    }

    @ViewBuilder private var tokens: some View {
        let shown = self.shown
        if !shown.isEmpty {
            HStack(spacing: HaloTokens.Spacing.xs) {
                ForEach(shown, id: \.path) { token in
                    HStack(spacing: HaloTokens.Spacing.xxs) {
                        Text("#" + token.path)
                            .haloTextStyle(HaloTokens.Typography.callout)
                            .foregroundStyle(HaloTokens.Color.ink.color)
                        Button {
                            if let id = token.id { removed.insert(id) } else { added.removeAll { $0 == token.path } }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(HaloTokens.Color.ink2.color)
                                .frame(width: 16, height: 16)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove #\(token.path)")
                    }
                    .padding(.horizontal, HaloTokens.Spacing.sm)
                    .padding(.vertical, HaloTokens.Spacing.xxs)
                    .background(
                        HaloTokens.Color.sunken.color,
                        in: RoundedRectangle(cornerRadius: HaloTokens.Radius.sm, style: .continuous))
                }
            }
        }
    }

    /// Existing paths that start with the typed text and are not shown yet, at most five.
    private var suggestions: [String] {
        let typed = Lens.key(OrganizationRules.normalizedTag(text))
        guard !typed.isEmpty else { return [] }
        let shownKeys = Set(shown.map { Lens.key($0.path) })
        return tags.map(\.path)
            .filter { Lens.key($0).hasPrefix(typed) && !shownKeys.contains(Lens.key($0)) }
            .sorted()
            .prefix(5)
            .map { $0 }
    }

    private func add() {
        let path = OrganizationRules.normalizedTag(text)
        guard !path.isEmpty, OrganizationRules.tagError(path) == nil else { return }
        if let existing = current.first(where: { Lens.key($0.path) == Lens.key(path) }) {
            removed.remove(existing.id)
        } else if !added.contains(where: { Lens.key($0) == Lens.key(path) }) {
            added.append(path)
        }
        text = ""
    }

    private func cancel() { done(nil) }

    private func finish() {
        add()
        guard OrganizationRules.tagError(text) == nil else { return }
        done(Change(added: added, removed: current.map(\.id).filter(removed.contains)))
    }
}
