import HaloUI
import SwiftUI

/// The main window's owner seam (design.md D3, D18): another change returns its view for an item or a section root
/// here, so HaloUI never imports its types. Nil keeps the built-in view. `add-dictation-history` owns the Dictations
/// section root (its list) and the dictation item view (its detail), pushed onto the window's navigation stack.
enum LibraryOwnerViews {
    /// A window with no library (a test host's own launch) has no Ask, which needs the library for its chats.
    nonisolated static let liveRegistry = LibrarySectionRegistry(
        shipped: LibrarySectionRegistry.shipping.shipped.subtracting([.ask]))

    /// The sections whose root an owner supplies, for `LibraryWindowState.ownedSections`.
    static let sections: Set<LibrarySection> = [.dictations]

    /// Missing owners leave their references to the built-in view.
    static func make(library: LibraryWindowModel, dictations: DictationsModel?, ask: AskSession? = nil)
        -> @MainActor (LibraryItemRef) -> AnyView?
    {
        let actions = dictations.map { Self.actions(library: library, dictations: $0) }
        let focusSearch: @MainActor () -> Void = { [weak library] in library?.perform(.search) }
        return { ref in
            switch ref {
            case .section(.ask):
                ask.map { AnyView(AskOwnerView(session: $0, library: library, dictations: dictations)) }
            case .section(.dictations):
                if let dictations, let actions {
                    AnyView(DictationsSectionRoot(model: dictations, actions: actions, focusSearch: focusSearch))
                } else {
                    nil
                }
            case .item(.dictation, let id):
                if let dictations, let actions {
                    AnyView(DictationItemRoot(model: dictations, id: id, actions: actions))
                } else {
                    nil
                }
            default:
                nil
            }
        }
    }

    /// Fixed owners for snapshot entries and tests: `state` drawn with no-op actions, never a store. `deleting` opens
    /// the list's Delete confirmation for that dictation.
    static func fixed(
        _ state: DictationsViewState, actions: DictationsActions = DictationsActions(), deleting: String? = nil
    ) -> @MainActor (LibraryItemRef) -> AnyView? {
        { ref in
            switch ref {
            case .section(.dictations):
                AnyView(
                    DictationListView(state: state, actions: actions, focusSearch: {}, deleting: deleting))
            case .item(.dictation, let id):
                AnyView(DictationDetailColumn(detail: state.detail?.id == id ? state.detail : nil, actions: actions))
            default:
                nil
            }
        }
    }

    /// Correct… for `id` from a menu (add-personalization D11): pushes its detail unless it shows, and asks the
    /// detail for the sheet.
    static func requestCorrect(_ id: String, library: LibraryWindowModel, dictations: DictationsModel) {
        guard dictations.canCorrect(id: id) else { return }
        if library.state.path.last != .item(.dictation, id) { library.state.open(.item(.dictation, id)) }
        dictations.requestCorrect(id: id)
    }

    /// The dictation Edit › Correct Dictation… acts on: the shown detail's, or the list's selection in Dictations;
    /// nil when there is none or it has no text to correct.
    static func correctableDictation(library: LibraryWindowModel, dictations: DictationsModel?) -> String? {
        guard let dictations, library.state.overlay == nil else { return nil }
        let id: String? =
            if case .item(.dictation, let item)? = library.state.path.last {
                item
            } else if library.state.path.isEmpty, library.state.destination == .section(.dictations) {
                dictations.selection
            } else {
                nil
            }
        return id.flatMap { dictations.canCorrect(id: $0) ? $0 : nil }
    }

    /// The dictation the Controls menu plays (add-transcript-player D13): the shown detail's, or the one selected in
    /// Dictations; nil elsewhere and when its audio is gone. The List, the Calendar and search results select in the
    /// library's state, history's own list in its model.
    static func playableDictation(library: LibraryWindowModel, dictations: DictationsModel?) -> String? {
        guard let dictations, library.state.overlay == nil else { return nil }
        let state = library.state
        let id: String? =
            if case .item(.dictation, let item)? = state.path.last {
                item
            } else if !state.path.isEmpty || state.destination != .section(.dictations) {
                nil
            } else if state.mode == .timeline, !state.showsSearchResults {
                dictations.selection
            } else if case .item(.dictation, let item)? = state.orderedSelection.first, state.selection.count == 1 {
                item
            } else {
                nil
            }
        return id.flatMap { dictations.canPlay(id: $0) ? $0 : nil }
    }

    /// The model's actions, with Open pushing the detail and a successful Delete popping the deleted dictation's
    /// detail.
    private static func actions(library: LibraryWindowModel, dictations: DictationsModel) -> DictationsActions {
        var actions = dictations.actions
        actions.open = { [weak library] id in
            guard let library, library.state.path.isEmpty else { return }
            library.state.open(.item(.dictation, id))
        }
        actions.requestCorrect = { [weak library, weak dictations] id in
            guard let library, let dictations else { return }
            requestCorrect(id, library: library, dictations: dictations)
        }
        actions.delete = { [weak library, weak dictations] id in
            Task {
                guard let dictations else { return }
                await dictations.delete(id: id)
                guard !dictations.summaries.contains(where: { $0.id == id }) else { return }
                library?.state.path.removeAll { $0 == .item(.dictation, id) }
            }
        }
        return actions
    }
}

/// The Dictations section root over the live model. The window's toolbar field searches the library, and its
/// results replace this root while a query is active (D3, D9); ⌘F in the list focuses that field.
private struct DictationsSectionRoot: View {
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverRunning
    let model: DictationsModel
    let actions: DictationsActions
    let focusSearch: @MainActor () -> Void

    var body: some View {
        DictationListView(
            state: model.state(voiceOverRunning: voiceOverRunning), actions: actions, focusSearch: focusSearch)
    }
}

/// One dictation's detail, pushed over the list. It selects its dictation in the model, so the list keeps the
/// selection on Back.
private struct DictationItemRoot: View {
    let model: DictationsModel
    let id: String
    let actions: DictationsActions

    var body: some View {
        let detail = model.state.detail
        DictationDetailColumn(detail: detail?.id == id ? detail : nil, actions: actions)
            .task(id: id) { await model.select(id: id) }
    }
}

/// The detail, or the ground in its own scroll view while it loads (fix-main-window-chrome D3).
struct DictationDetailColumn: View {
    let detail: DictationDetailState?
    var actions = DictationsActions()

    var body: some View {
        Group {
            if let detail {
                DictationDetailView(state: detail, actions: actions)
                    .ignoresSafeArea()
            } else {
                DictationNoSelectionView()
            }
        }
        .navigationTitle(ItemKind.dictation.title)
    }
}
