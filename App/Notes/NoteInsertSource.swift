import AppKit
import HaloCore
import HaloData
import HaloNotes
import HaloUI

/// What the note's plus button offers, read from the library (add-small-requests D3): related items and recent ones
/// before anything is typed, then full-text results. Nothing typed or shown here is logged.
@MainActor struct NoteInsertSource {
    static let related = "Related to This Note"
    static let recent = "Recent"
    static let results = "Results"
    private static let recentLimit = 20
    private static let relatedLimit = 5

    let store: LocalStore
    /// The note being edited: never offered, and its title finds the related items.
    let noteID: String
    let title: String
    let calendar: Calendar
    let now: Date

    func sections(query: String, kinds: Set<InsertItem.Kind>) async -> [InsertSection] {
        do {
            guard query.isEmpty else {
                return [InsertSection(title: Self.results, items: try await search(query, kinds: kinds).map(item))]
            }
            let related = try await relatedHits(kinds: kinds)
            let shown = Set(related.map(\.id))
            let recent = try await recentItems(kinds: kinds).filter { !shown.contains($0.itemID) }
            return [
                InsertSection(title: Self.related, items: related.map(item)),
                InsertSection(title: Self.recent, items: Array(recent.prefix(Self.recentLimit))),
            ]
        } catch {
            HaloLog.notes.notice("notes insert list failed reason=\(DictationHistory.reason(error), privacy: .public)")
            return []
        }
    }

    private func search(_ text: String, kinds: Set<InsertItem.Kind>, limit: Int = 30) async throws -> [SearchHit] {
        let scopes = Set(kinds.compactMap(Self.scope))
        let query = SearchQuery.parse(text, visibleKinds: scopes)
        let found = try await store.searchLibrary(query, kinds: scopes, calendar: calendar, limit: limit)
        return found.groups.flatMap(\.hits).filter { $0.id != noteID }
    }

    /// The items that share the most words with this note's title, newest first among equals.
    private func relatedHits(kinds: Set<InsertItem.Kind>) async throws -> [SearchHit] {
        var counts: [String: (hit: SearchHit, words: Int)] = [:]
        for word in Self.searchWords(title) {
            for hit in try await search(word, kinds: kinds, limit: 10) {
                counts["\(hit.kind):\(hit.id)", default: (hit, 0)].words += 1
            }
        }
        return counts.values.sorted { ($0.words, $0.hit.createdAt) > ($1.words, $1.hit.createdAt) }
            .prefix(Self.relatedLimit).map(\.hit)
    }

    /// Up to four words of a title worth looking up. A new note's "Untitled" has none.
    static func searchWords(_ title: String) -> [String] {
        var seen: Set<String> = []
        return title.lowercased().split { !$0.isLetter }.map(String.init)
            .filter { $0.count >= 4 && $0 != "untitled" && seen.insert($0).inserted }
            .prefix(4).map { $0 }
    }

    private func recentItems(kinds: Set<InsertItem.Kind>) async throws -> [InsertItem] {
        var items: [(InsertItem, Date)] = []
        if kinds.contains(.note) {
            items += try await store.libraryRows(.note).prefix(Self.recentLimit + 1).filter { $0.id != noteID }
                .map { (item(.note, id: $0.id, title: $0.title, at: $0.createdAt), $0.createdAt) }
        }
        if kinds.contains(.meeting) {
            items += try await store.libraryRows(.meeting).prefix(Self.recentLimit)
                .map { (item(.meeting, id: $0.id, title: $0.title, at: $0.createdAt), $0.createdAt) }
        }
        if kinds.contains(.dictation) {
            items += try await store.dictationSummaries(before: nil, limit: Self.recentLimit)
                .filter { $0.hasCopyText }
                .map { (item(.dictation, id: $0.id, title: $0.preview, at: $0.createdAt), $0.createdAt) }
        }
        return items.sorted { $0.1 > $1.1 }.map(\.0)
    }

    private func item(_ hit: SearchHit) -> InsertItem {
        item(Self.kind(hit.kind), id: hit.id, title: hit.title, at: hit.createdAt)
    }

    private func item(_ kind: InsertItem.Kind, id: String, title: String, at date: Date) -> InsertItem {
        InsertItem(
            kind: kind, itemID: id, title: title,
            detail: LibraryFormat.rowDate(date, calendar: calendar, now: now) + " \u{00B7} "
                + LibraryFormat.time(date, calendar: calendar))
    }

    /// The library scope a kind searches; Blocks rows are the catalog's, never searched.
    private static func scope(_ kind: InsertItem.Kind) -> SearchScope? {
        switch kind {
        case .note: .note
        case .meeting: .meeting
        case .dictation: .dictation
        case .block: nil
        }
    }

    private static func kind(_ scope: SearchScope) -> InsertItem.Kind {
        switch scope {
        case .meeting: .meeting
        case .dictation: .dictation
        case .note, .chat: .note
        }
    }
}

extension NoteEditorHost {
    /// Insert › Template… and "/"'s Insert Template… (add-notes-live-editing D2): the template's expansion goes where
    /// any block from the caret goes, with blank lines around it, at the place followed since the sheet opened, as
    /// one Undo "Insert Template" in the editor, saved with the note's other edits. It waits while an input method
    /// composes. A template refused there, or deleted meanwhile, says so in the caption under the editor, as a file
    /// chosen from a menu does.
    func insertTemplate(_ templateID: String, at placement: EmbedPlacement) async {
        let view = editor.sourceView
        do {
            guard let template = try await store.noteRecord(id: templateID) else {
                placement.stop()
                context.paste.attachments.show(.templateMissing, in: view)
                return HaloLog.notes.notice("notes template refused reason=missing")
            }
            let templateRuns = try await store.noteTaintRuns(id: templateID)
            let days = coordinator.days
            let expansion = TemplateExpander.expand(
                template.body, title: title, date: coordinator.now(), calendar: days.calendar, locale: days.locale)
            let runs = templateRuns.compactMap { run in
                expansion.run(start: run.start, end: run.end).map {
                    EditorTaintRun(
                        start: $0.start, end: $0.end, label: EditorTaint(rawValue: run.label.rawValue) ?? .thirdParty)
                }
            }
            await view.waitUntilWritable()
            guard
                view.writeBlock(
                    expansion.text, runs: runs, at: placement, actionName: NoteInspectorCopy.insertTemplate,
                    announcement: Self.templateInserted)
            else {
                context.paste.attachments.show(.templatePlacement, in: view)
                return HaloLog.notes.notice("notes template refused reason=notWritten")
            }
        } catch {
            placement.stop()
            HaloLog.notes.notice("notes template failed reason=\(DictationHistory.reason(error), privacy: .public)")
        }
    }

    static let templateInserted = "Template inserted"

    /// Toolbar plus and Insert › Note, Meeting or Dictation…: the popover, over the source view's caret.
    var canInsert: Bool { isLoaded && canEdit && diff == nil && asOf == nil }

    func showInsert() {
        guard canInsert else { return }
        showSource()
        insertPicker = InsertPickerModel { [weak self] query, kinds in
            guard let self else { return [] }
            return await NoteInsertSource(
                store: store, noteID: noteID, title: storedTitle, calendar: clock.calendar, now: clock.now
            ).sections(query: query, kinds: kinds)
        }
        // Blocks, the library rows and Choose Image or PDF… follow where the caret is (add-notes-live-editing D2
        // "Where a block can go").
        let view = editor.sourceView
        insertPicker?.blockRegion = BlockEdits.region(in: view.string, selection: view.selectedRange())
    }

    /// Inserts the chosen row at the caret as one Undo. A meeting's title can come from an invitation, so it keeps the
    /// mark for text from outside Halo. A note's title keeps the note's own label, read now; one that cannot be read
    /// counts as from outside. Dictated words are the owner's, cleaned up or not, as in a paste of them (D8).
    func insert(_ item: InsertItem) async {
        insertPicker = nil
        let view = editor.sourceView
        switch item.kind {
        case .note:
            let url = LocalStore.noteLink(item.itemID)
            let target = try? await store.noteLinkTarget(id: item.itemID)
            let title = target?.title ?? item.title
            placeLink(
                target?.holdsTitle == true
                    ? InsertItem.noteLink(title: title, url: url) : InsertItem.link(title: title, url: url),
                in: view, label: target?.label == .firstParty ? .firstParty : .thirdParty)
        case .meeting:
            placeLink(
                InsertItem.link(title: item.title, url: LocalStore.meetingLink(item.itemID)), in: view,
                label: .thirdParty)
        case .dictation:
            do {
                guard let words = try await store.dictationTexts(ids: [item.itemID])[item.itemID] else { return }
                place(words, in: view, label: .firstParty)
            } catch {
                HaloLog.notes.notice("notes insert failed reason=\(DictationHistory.reason(error), privacy: .public)")
            }
        case .block:
            // A Blocks row inserts through the catalog at the caret (add-notes-live-editing D2).
            guard let component = item.component else { return }
            view.window?.makeFirstResponder(view)
            view.insertComponent(component, placement: .atCaret)
        }
    }

    /// Inserts a link so that it reads as one where it lands. A `!` or `\` before the caret, or a `(` after it, would
    /// make it an embed, plain text or part of another link, so a space goes between them. Where nothing is a link, as
    /// in code, it goes in as it is. In a table's lines each `|` is stored as `\|`, so the row keeps its cells
    /// (add-notes-live-editing D2).
    private func placeLink(_ link: String, in view: HaloTextView, label: EditorTaint) {
        let selection = view.selectedRange()
        if BlockEdits.region(in: view.string, selection: selection) == .table {
            return place(BlockEdits.escapingPipes(link), in: view, label: label)
        }
        let length = link.utf16.count
        for (before, after) in [("", ""), (" ", ""), ("", " "), (" ", " ")] {
            let text = before + link + after
            let landed = (view.string as NSString).replacingCharacters(in: selection, with: text)
            let range = NSRange(location: selection.location + before.utf16.count, length: length)
            if HaloMarkdown.parse(landed).links.contains(where: { $0.kind == .link && $0.range == range }) {
                return place(text, linkAt: before.utf16.count, length: length, in: view, label: label)
            }
        }
        place(link, in: view, label: label)
    }

    private func place(
        _ text: String, linkAt start: Int = 0, length: Int? = nil, in view: HaloTextView, label: EditorTaint
    ) {
        view.window?.makeFirstResponder(view)
        // Dictated words in a table's lines stay in the row and keep its cells: a line break becomes a space and each
        // `|` is stored as `\|` (`BlockEdits.tableCellText`).
        if BlockEdits.region(in: view.string, selection: view.selectedRange()) == .table {
            let cell = BlockEdits.tableCellText(text)
            if cell != text { return place(cell, in: view, label: label) }
        }
        view.insert(
            text, runs: [EditorTaintRun(start: start, end: start + (length ?? text.utf16.count), label: label)],
            actionName: InsertPicker.title)
    }

    /// Image or PDF… from any surface, and the picker's Choose Image or PDF… (`.atCaret`): the same encrypted
    /// attachment a paste makes, written as a block where `placement` puts it once the file is stored
    /// (add-notes-live-editing D2). The place is followed from the moment the panel opens; a cancel changes nothing.
    func chooseAttachment(placement: ComponentPlacement = .atCaret) {
        insertPicker = nil
        let view = editor.sourceView
        guard let window = editor.window, view.canInsert(.imageOrPDF, placement: placement) else { return }
        let anchor = view.embedPlacement(for: placement)
        context.chooseFile(window) { [weak self] url in
            guard let self, let url else {
                anchor.stop()
                return
            }
            window.makeFirstResponder(view)
            context.paste.attachments.add(url, into: view, placement: anchor)
        }
    }
}
