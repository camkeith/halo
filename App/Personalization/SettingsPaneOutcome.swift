import HaloCore
import HaloUI

/// Only parser refusal reasons, aggregate counts and the affected pane cross the notice boundary.
enum SettingsPaneOutcome {
    case refused(ImportSummary.Kind, ImportResult.Refusal)
    case nothingToImport(ImportSummary)
    case saveFailed(ImportSummary.Kind)
    case undoFailed(ImportSummary.Kind)

    @MainActor var notice: HaloNotice {
        let kind: ImportSummary.Kind
        let operation: String
        let title: String
        let detail: String?
        switch self {
        case .refused(let pane, let reason):
            kind = pane
            operation = "import"
            title = ImportSummary.refusedTitle
            detail = reason.message(for: pane == .words ? .dictionary : .snippets)
        case .nothingToImport(let summary):
            kind = summary.kind
            operation = "import"
            title = summary.title
            detail = summary.message.isEmpty ? nil : summary.message
        case .saveFailed(let pane):
            kind = pane
            operation = "save"
            title = pane == .words ? DictionaryPaneModel.writeFailure : SnippetsPaneModel.writeFailure
            detail = nil
        case .undoFailed(let pane):
            kind = pane
            operation = "undo"
            title = pane == .words ? DictionaryPaneModel.undoFailure : SnippetsPaneModel.undoFailure
            detail = nil
        }
        let pane = kind == .words ? "dictionary" : "snippets"
        return NoticeCatalog.operationResult(key: "\(pane).\(operation)", title: title, detail: detail)
    }

    /// The Undo toast for a bulk move to Trash. The title is a count of a kind, never a word or a snippet.
    static func trashNotice(for messageKey: String) -> (key: String, title: String)? {
        switch messageKey {
        case "cleared-learned-words": ("dictionary.learned-trash", "Moved learned words to Trash.")
        case "deleted-all-words": ("dictionary.all-trash", "Moved every word to Trash.")
        case "trashed-snippets": ("snippets.trash", "Moved snippets to Trash.")
        default: nil
        }
    }
}
