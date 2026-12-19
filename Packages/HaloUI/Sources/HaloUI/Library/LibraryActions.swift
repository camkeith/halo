import Foundation

/// The store and system work the main window asks the App for (design.md D1). Navigation, selection and the Lens
/// change through the state binding instead. `none` does nothing, for snapshots and previews.
public struct LibraryActions {
    /// Copies the dictations' text (cleaned, else raw), in this order, joined by one blank line (D3).
    public var copyDictations: @MainActor ([String]) -> Void
    /// Opens the store again and reloads (D20).
    public var tryAgain: @MainActor () -> Void
    /// The sidebar footer: Settings › Models.
    public var openModelSettings: @MainActor () -> Void
    /// The empty states' "Dictation Settings…": Settings › Dictation.
    public var openDictationSettings: @MainActor () -> Void
    /// The Meetings empty state's Record Now: starts a meeting (add-meeting-capture D16).
    public var recordMeeting: @MainActor () -> Void
    /// Home's offer to teach Halo the person's words, and its close button (add-word-calibration D15).
    public var teachWords: @MainActor () -> Void
    public var dismissTeachWords: @MainActor () -> Void
    /// A palette command only the App can carry out.
    public var command: @MainActor (LibraryAppCommand) -> Void
    /// New Note: "Untitled" in the folder, opened with its title selected (add-notes-editor D18).
    public var newNote: @MainActor (_ folderID: String?) -> Void
    /// Move to Trash on notes and dictations (add-trash-everywhere D9). Never asks.
    public var moveToTrash: @MainActor ([String]) -> Void
    /// Delete Immediately after its confirmation, by kind-prefixed row id (add-trash-everywhere D5).
    public var deleteImmediately: @MainActor ([String]) -> Void
    /// The Undo button of the notice after a Move to Trash (add-trash-everywhere D7).
    public var undoNotice: @MainActor () -> Void
    /// Organization, Notes only (D6, D12).
    public var fileNotes: @MainActor (_ noteIDs: [String], _ folderID: String?) -> Void
    public var tagNotes: @MainActor (_ noteIDs: [String], _ path: String) -> Void
    public var untagNotes: @MainActor (_ noteIDs: [String], _ tagID: String) -> Void
    public var createFolder: @MainActor (_ name: String, _ parentID: String?) -> Void
    public var renameFolder: @MainActor (_ id: String, _ name: String) -> Void
    public var deleteFolder: @MainActor (_ id: String) -> Void
    public var renameTag: @MainActor (_ id: String, _ path: String) -> Void
    public var deleteTag: @MainActor (_ id: String) -> Void
    /// Trash (D13). Restore, Put Back and Delete Now take the kind-prefixed ids of the displayed Trash rows.
    public var restore: @MainActor ([String]) -> Void
    public var deleteNow: @MainActor (String) -> Void
    public var emptyTrash: @MainActor () -> Void
    /// Erases a chat that is not in Trash, after Delete Immediately… was confirmed (add-ask D14).
    public var deleteChat: @MainActor (_ id: String) -> Void
    /// The memories that a deletion takes, for its question (add-agent-memory D6).
    public var memories: @MainActor (LibraryAlert) -> DeletionExtra? = { _ in nil }

    public init(
        copyDictations: @escaping @MainActor ([String]) -> Void = { _ in },
        tryAgain: @escaping @MainActor () -> Void = {},
        openModelSettings: @escaping @MainActor () -> Void = {},
        openDictationSettings: @escaping @MainActor () -> Void = {},
        recordMeeting: @escaping @MainActor () -> Void = {},
        teachWords: @escaping @MainActor () -> Void = {},
        dismissTeachWords: @escaping @MainActor () -> Void = {},
        command: @escaping @MainActor (LibraryAppCommand) -> Void = { _ in },
        newNote: @escaping @MainActor (String?) -> Void = { _ in },
        moveToTrash: @escaping @MainActor ([String]) -> Void = { _ in },
        deleteImmediately: @escaping @MainActor ([String]) -> Void = { _ in },
        undoNotice: @escaping @MainActor () -> Void = {},
        fileNotes: @escaping @MainActor ([String], String?) -> Void = { _, _ in },
        tagNotes: @escaping @MainActor ([String], String) -> Void = { _, _ in },
        untagNotes: @escaping @MainActor ([String], String) -> Void = { _, _ in },
        createFolder: @escaping @MainActor (String, String?) -> Void = { _, _ in },
        renameFolder: @escaping @MainActor (String, String) -> Void = { _, _ in },
        deleteFolder: @escaping @MainActor (String) -> Void = { _ in },
        renameTag: @escaping @MainActor (String, String) -> Void = { _, _ in },
        deleteTag: @escaping @MainActor (String) -> Void = { _ in },
        restore: @escaping @MainActor ([String]) -> Void = { _ in },
        deleteNow: @escaping @MainActor (String) -> Void = { _ in },
        emptyTrash: @escaping @MainActor () -> Void = {},
        deleteChat: @escaping @MainActor (String) -> Void = { _ in }
    ) {
        self.copyDictations = copyDictations
        self.tryAgain = tryAgain
        self.openModelSettings = openModelSettings
        self.openDictationSettings = openDictationSettings
        self.recordMeeting = recordMeeting
        self.teachWords = teachWords
        self.dismissTeachWords = dismissTeachWords
        self.command = command
        self.newNote = newNote
        self.moveToTrash = moveToTrash
        self.deleteImmediately = deleteImmediately
        self.undoNotice = undoNotice
        self.fileNotes = fileNotes
        self.tagNotes = tagNotes
        self.untagNotes = untagNotes
        self.createFolder = createFolder
        self.renameFolder = renameFolder
        self.deleteFolder = deleteFolder
        self.renameTag = renameTag
        self.deleteTag = deleteTag
        self.restore = restore
        self.deleteNow = deleteNow
        self.emptyTrash = emptyTrash
        self.deleteChat = deleteChat
    }

    /// Does nothing: snapshots and previews.
    @MainActor public static let none = LibraryActions()
}

/// The inline errors of the organization sheets (D6), checked before the default button enables. The store
/// checks the same rules again (D11).
public enum OrganizationRules {
    public static let maxFolderName = 120

    /// The error under a folder name field, or nil when `name` can be used among `siblings` (excluding `except`).
    public static func folderNameError(_ name: String, siblings: [LibraryFolder], except id: String? = nil)
        -> String?
    {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains("/") { return "Folder names can't contain /." }
        if trimmed.count > maxFolderName { return "Folder names are at most \(maxFolderName) characters." }
        let key = Lens.key(trimmed)
        if siblings.contains(where: { $0.id != id && Lens.key($0.name) == key }) {
            return "A folder named '\(trimmed)' already exists here."
        }
        return nil
    }

    /// Whether the default button can act: a usable, non-empty name.
    public static func canUseFolderName(_ name: String, siblings: [LibraryFolder], except id: String? = nil) -> Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && folderNameError(name, siblings: siblings, except: id) == nil
    }

    /// A tag path without its leading `#`, trimmed.
    public static func normalizedTag(_ path: String) -> String {
        var trimmed = Substring(path.trimmingCharacters(in: .whitespacesAndNewlines))
        if trimmed.first == "#" { trimmed = trimmed.dropFirst() }
        return String(trimmed)
    }

    /// The error under a tag field, or nil for a valid path (Obsidian's rules, D11). Empty text has no error.
    public static func tagError(_ path: String) -> String? {
        let normalized = normalizedTag(path)
        guard !normalized.isEmpty else { return nil }
        let levels = normalized.split(separator: "/", omittingEmptySubsequences: false)
        let valid = levels.allSatisfy { level in
            !level.isEmpty && level.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
        }
        if !valid { return "Tags use letters, digits, _ and -, with / between levels." }
        if !normalized.contains(where: { !$0.isNumber && $0 != "/" }) { return "A tag needs at least one letter." }
        return nil
    }

    /// The error under Rename Tag's field: the rules, then a taken path. Renaming rewrites the descendants too
    /// (`project` to `work` turns `project/halo` into `work/halo`), so each new path is checked against the tags
    /// outside the renamed subtree, as the store does.
    public static func renameTagError(_ path: String, tags: [LibraryTag], except id: String) -> String? {
        if let error = tagError(path) { return error }
        let newPath = normalizedTag(path)
        var renamed: Set<String> = [id]
        var newPaths = [newPath]
        if let old = tags.first(where: { $0.id == id }) {
            let oldKey = Lens.key(old.path)
            let oldLevels = old.path.split(separator: "/").count
            for tag in tags where tag.id != id && Lens.key(tag.path).hasPrefix(oldKey + "/") {
                renamed.insert(tag.id)
                let rest = tag.path.split(separator: "/").dropFirst(oldLevels).map(String.init)
                newPaths.append(([newPath] + rest).joined(separator: "/"))
            }
        }
        for candidate in newPaths {
            let key = Lens.key(candidate)
            if let taken = tags.first(where: { !renamed.contains($0.id) && Lens.key($0.path) == key }) {
                return "A tag named '\(taken.path)' already exists."
            }
        }
        return nil
    }
}
