import AppKit
import HaloCore
import HaloData
import HaloNotes
import HaloUI
import Observation

/// One note view's state (add-notes-editor D5, D7, D10, D14, D18): the editor and its session, the title field, the
/// mode, the inspector, the diff and As of views, and the Save Version and As of sheets. The editor's AppKit views
/// live here, so a mode switch, a push over the note or a SwiftUI update never recreates them; Back finds the note
/// at the scroll position and selection it had.
@MainActor @Observable final class NoteEditorHost {
    /// A title another live note holds: the line under the field, with Open (D7).
    struct TakenTitle: Equatable {
        var title: String
        var noteID: String

        var message: String { "A note named '\(title)' already exists." }
    }

    static let openAsOfTitle = "Open As Of"
    static let open = "Open"

    let noteID: String
    @ObservationIgnored let context: NoteViewContext
    /// Made on first use: a host is cheap until its view appears (the owner seam is asked for views often).
    @ObservationIgnored private(set) lazy var editor: NoteEditorScrollView = makeEditor()
    @ObservationIgnored private(set) var session: NoteSession?

    /// The title field's text; `commitTitle` renames on Return or blur.
    var title = ""
    private(set) var storedTitle = ""
    var takenTitle: TakenTitle?
    private(set) var mode: NoteEditorMode = .source
    var inspectorShown = true
    var inspectorTab: NoteInspectorTab = .properties
    /// Whether the Links tab opens with Unlinked mentions expanded; read when the tab appears.
    var mentionsExpanded = false
    private(set) var inspector = NoteInspectorState(
        properties: PropertiesPanelState(rows: []), links: LinksPanelState(), outline: OutlineState(items: []),
        history: HistoryPanelState(rows: [], noteTitle: ""))
    /// The latest version's time, for "Edited 14:02".
    private(set) var editedAt: Date?
    private(set) var isLoaded = false
    private(set) var loadFailed = false
    /// A version compared with the one before it (D14).
    private(set) var diff: DiffState?
    /// The note at an instant, read-only (D14).
    private(set) var asOf: AsOfState?
    @ObservationIgnored private(set) var asOfEditor: NoteEditorScrollView?
    var savingVersion = false
    var choosingAsOf = false
    var confirmingRemoveHistory = false
    /// The plus button's popover while it shows (add-small-requests D3).
    var insertPicker: InsertPickerModel?
    /// Bumped to focus the title field with its text selected (a new note, D7).
    private(set) var focusTitleRequest = 0
    /// This view started the dictation that is listening (D18).
    private var dictatingHere = false

    @ObservationIgnored private var document = HaloMarkdown.parse("")
    @ObservationIgnored private var reviewedLinks: VaultReviewedLinks?
    @ObservationIgnored private var isImported: Bool?
    /// The library's property types by name key.
    @ObservationIgnored private var propertyTypes: [String: PropertyType] = [:]
    /// Each listed unlinked mention's range in its note, by hit id.
    @ObservationIgnored private var mentionRanges: [String: (MentionCandidate, NSRange)] = [:]
    @ObservationIgnored private var versions: [NoteVersionRow] = []
    @ObservationIgnored private var textObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var reparse: Task<Void, Never>?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    /// The rename a Return or blur started; leaving the note waits for it (D7).
    @ObservationIgnored private var renaming: Task<Void, Never>?
    /// Where the editor was when the view went away (Back returns there).
    @ObservationIgnored private var isLoading = false
    @ObservationIgnored private var parked: (origin: NSPoint, top: Int?, selection: [NSValue])?

    init(noteID: String, context: NoteViewContext) {
        self.noteID = noteID
        self.context = context
    }

    private func makeEditor() -> NoteEditorScrollView {
        var placeholder = ReadingActions.inert
        placeholder.links = context.links
        let editor = NoteEditorScrollView(readingStyle: context.readingStyle, actions: placeholder)
        editor.sourceView.sourceStyler = SourceStyler(readingStyle: context.readingStyle)
        return editor
    }

    var store: LocalStore { context.store }
    var coordinator: NotesCoordinator { context.coordinator }
    var clock: NoteClock { context.clock() }
    var canEdit: Bool { coordinator.canWriteNotes() }

    func refreshEditingAccess() {
        let view = editor.sourceView
        if !view.isBusy { view.isEditable = canEdit }
    }

    /// "Edited 14:02" under the window title (D18).
    var subtitle: String {
        guard let editedAt else { return "" }
        return "Edited \(clock.versionTime(editedAt))"
    }

    /// The text view showing now.
    var textView: HaloTextView { editor.activeTextView }

    // MARK: Loading and leaving

    /// Loads the note into the editor once; later appearances (Back) restore the scroll position and selection.
    func load() async {
        if isLoaded {
            await Task.yield()
            unpark()
            await reclaim()
            return
        }
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        configureEditor()
        do {
            let session = try await coordinator.open(noteID: noteID, in: editor.sourceView)
            session.didSave = { [weak self] in self?.scheduleRefresh() }
            self.session = session
            title = session.title ?? ""
            storedTitle = title
        } catch {
            loadFailed = true
            HaloLog.notes.notice("notes open failed reason=\(DictationHistory.reason(error), privacy: .public)")
            return
        }
        document = HaloMarkdown.parse(editor.sourceView.string)
        observeText()
        await refresh()
        isLoaded = true
        if let anchor = context.takeAnchor(for: noteID) { scroll(to: anchor) }
        if context.takeTitleFocus(for: noteID) { focusTitle() }
    }

    /// Back to this view while another view of the same note took its session (the note was opened again above
    /// it): the session moves back with the newer text by the smallest edit, so this view never saves stale text
    /// (D15).
    private func reclaim() async {
        guard needsSession else { return }
        do {
            adopt(try await coordinator.open(noteID: noteID, in: editor.sourceView, keepingPosition: true))
        } catch {
            HaloLog.notes.notice("notes open failed reason=\(DictationHistory.reason(error), privacy: .public)")
            return
        }
        await refresh()
    }

    /// The owner acts in this view (focus, a click, a key, a paste): it takes the note's session back first.
    private func claim() {
        guard needsSession else { return }
        if let session = coordinator.claim(noteID: noteID, in: editor.sourceView) {
            adopt(session)
            scheduleRefresh()
        } else {
            Task { await reclaim() }
        }
    }

    /// This loaded view does not hold the note's session: a later view of the note took it.
    private var needsSession: Bool {
        guard isLoaded, let held = session else { return false }
        return coordinator.session(noteID: noteID) !== held || held.view !== editor.sourceView
    }

    private func adopt(_ session: NoteSession) {
        let wasEditingTitle = isEditingTitle
        session.didSave = { [weak self] in self?.scheduleRefresh() }
        self.session = session
        storedTitle = session.title ?? ""
        if !wasEditingTitle { title = storedTitle }
        document = HaloMarkdown.parse(editor.sourceView.string)
    }

    /// A new note's view: the title field takes focus with its text selected (D7).
    func focusTitle() {
        focusTitleRequest += 1
    }

    /// The view went away: pushed over (the note stays open) or popped (it closes, D7).
    func disappeared() {
        guard isLoaded, let session else { return }
        park()
        Task {
            await Task.yield()
            if context.isOpenInWindow(noteID) {
                await session.didBlur()
            } else {
                await close()
            }
        }
    }

    /// Saves pending text and lets the coordinator discard a note left as an empty "Untitled" (D7).
    func close() async {
        guard let session else { return }
        let typed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let titleEdited = isLoaded && !typed.isEmpty && typed != storedTitle
        self.session = nil
        isLoaded = false
        if let textObserver { NotificationCenter.default.removeObserver(textObserver) }
        textObserver = nil
        reparse?.cancel()
        refreshTask?.cancel()
        // A title typed but not confirmed is kept, and lands before the coordinator decides whether the note is an
        // empty "Untitled" (D7).
        await renaming?.value
        if titleEdited, typed != storedTitle { await rename(to: typed) }
        // The note's session may have moved to a later view of it; it closes when no view of the note is left.
        if session.view === editor.sourceView || !context.isOpenInWindow(noteID) { await coordinator.close(session) }
    }

    private func park() {
        parked = (
            editor.contentView.bounds.origin, editor.topVisibleOffset(in: editor.activeTextView),
            editor.sourceView.selectedRanges
        )
    }

    /// Back: the text is laid out down to where it was, then scrolled to exactly the same point.
    private func unpark() {
        guard let parked else { return }
        self.parked = nil
        editor.layoutSubtreeIfNeeded()
        if editor.contentView.bounds.origin != parked.origin {
            if let top = parked.top { editor.scroll(editor.activeTextView, toOffset: top) }
            editor.contentView.scroll(to: parked.origin)
            editor.reflectScrolledClipView(editor.contentView)
        }
        editor.sourceView.selectedRanges = parked.selection
    }

    private func configureEditor() {
        let view = editor.sourceView
        refreshEditingAccess()
        view.pasteboardProvider = context.paste
        view.completionSource = context.completionSource()
        view.sourceStyler?.resolver = { [weak self] link in self?.resolves(link) ?? true }
        view.followLink = { [weak self] link in _ = self?.follow(link) }
        view.onCreateNote = { [weak self] title in _ = self?.coordinator.createFromLink(title) }
        // Image or PDF… from "/", the Insert and context menus, the "+" and the picker's Blocks row
        // (add-notes-live-editing D2); "/"'s Insert Template… opens the template sheet as Insert › Template… does.
        view.onChooseAttachment = { [weak self] placement in self?.chooseAttachment(placement: placement) }
        view.onSlashCommand = { [weak view] command in
            guard case .insertTemplate = command else { return }
            NSApp.sendAction(#selector(MainWindowController.insertNoteTemplate(_:)), to: nil, from: view)
        }
        view.willInteract = { [weak self] in self?.claim() }
        editor.renderer.actions = readingActions()
        for textView in [editor.sourceView, editor.readingView] {
            textView.noteMenuItems = { [weak self] in self?.contextMenuItems() ?? [] }
        }
    }

    /// The note's items in the editor's context menu, sent along the responder chain to the window (D8, D14, D18).
    /// Mark as My Own Writing is listed only over text from outside Halo.
    func contextMenuItems() -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        if context.offersMemory, MainWindowController.memorySelection(in: self) != nil {
            items.append(
                NSMenuItem(
                    title: "Remember…", action: #selector(MainWindowController.rememberSelection(_:)), keyEquivalent: ""
                ))
        }
        if MainWindowController.foreignSelection(in: self) != nil {
            items.append(
                NSMenuItem(
                    title: MainWindowController.markAsOwnTitle,
                    action: #selector(MainWindowController.markAsOwnWriting(_:)), keyEquivalent: ""))
        }
        items.append(
            NSMenuItem(
                title: NoteExport.title, action: #selector(MainWindowController.exportNote(_:)), keyEquivalent: ""))
        items.append(
            NSMenuItem(
                title: NoteInspectorCopy.openAsOf, action: #selector(MainWindowController.openNoteAsOf(_:)),
                keyEquivalent: ""))
        items.append(.separator())
        items.append(
            NSMenuItem(
                title: NoteInspectorCopy.moveToTrash, action: #selector(MainWindowController.moveNoteToTrash(_:)),
                keyEquivalent: ""))
        return items
    }

    private func readingActions(renderedText: String? = nil, historical: Bool = false) -> ReadingActions {
        ReadingActions(
            openNote: { [weak self] link in
                guard let self, !historical || self.isImported == false else { return }
                self.follow(link, renderedText: historical ? nil : renderedText)
            },
            toggleTask: { [weak self] offset in _ = self?.editor.sourceView.toggleTask(markerAt: offset) },
            links: isImported == false ? context.links : context.importedLinks,
            resolver: { [weak self] link in self?.resolves(link) ?? true })
    }

    private func observeText() {
        textObserver = NotificationCenter.default.addObserver(
            forName: NSText.didChangeNotification, object: editor.sourceView, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.textChanged() }
        }
    }

    /// The outline and properties follow the text a moment after typing pauses, parsed off the main thread.
    private func textChanged() {
        reviewedLinks = nil
        reparse?.cancel()
        reparse = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self else { return }
            let text = self.editor.sourceView.string
            let parsed = await Task.detached(priority: .utility) { HaloMarkdown.parse(text) }.value
            guard !Task.isCancelled else { return }
            self.document = parsed
            self.inspector.outline = OutlineState.make(parsed, caret: self.editor.sourceView.selectedRange().location)
            self.inspector.properties = PropertiesPanelState.make(parsed.properties, types: self.propertyTypes)
        }
    }

    // MARK: Inspector (D10, D14)

    private func scheduleRefresh() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in await self?.refresh() }
    }

    /// Reads the inspector's panels from the store: now, or at the As of instant.
    func refresh() async {
        let instant = asOf?.instant
        do {
            if let record = try await store.noteRecord(id: noteID), session != nil {
                storedTitle = record.title ?? ""
                if takenTitle == nil, !isEditingTitle { title = storedTitle }
                let text = editor.sourceView.string
                let snapshot = try await store.vaultReviewedLinks(noteID: noteID, matching: text)
                if let snapshot, text.utf8.elementsEqual(editor.sourceView.string.utf8) {
                    let restyle = snapshot.isImported && reviewedLinks != snapshot
                    reviewedLinks = snapshot
                    isImported = snapshot.isImported
                    if restyle { editor.sourceView.sourceStyler?.styleAll() }
                }
            }
            propertyTypes = Dictionary(
                try await store.propertyTypes().map { ($0.nameKey, PropertyType(rawValue: $0.type.rawValue) ?? .text) },
                uniquingKeysWith: { first, _ in first })
            versions = try await store.noteVersions(id: noteID)
            editedAt = versions.first?.createdAt
            inspector.properties = PropertiesPanelState.make(document.properties, types: propertyTypes)
            inspector.outline = OutlineState.make(document, caret: editor.sourceView.selectedRange().location)
            inspector.history = HistoryPanelState(
                rows: versions.map(Self.historyRow), selectedID: inspector.history.selectedID, noteTitle: storedTitle)
            inspector.links = try await links(asOf: instant)
        } catch {
            HaloLog.notes.notice("notes inspector failed reason=\(DictationHistory.reason(error), privacy: .public)")
        }
    }

    /// The title field holds text the owner has not committed.
    private var isEditingTitle: Bool { title != storedTitle }

    private func links(asOf instant: Date?) async throws -> LinksPanelState {
        var bodies: [String: String] = [:]
        func body(_ id: String) async throws -> String {
            if let cached = bodies[id] { return cached }
            let text = try await store.noteBody(id: id) ?? ""
            bodies[id] = text
            return text
        }
        var groups: [BacklinkGroup] = []
        for row in try await store.backlinks(noteID: noteID, asOf: instant) where row.sourceNoteID != noteID {
            let text = try await body(row.sourceNoteID)
            guard let line = Self.line(in: text, start: row.spanStart, end: row.spanEnd) else { continue }
            let occurrence = BacklinkOccurrence(
                id: (groups.last { $0.id == row.sourceNoteID }?.occurrences.count ?? 0), kind: Self.kind(row.type),
                line: LinkLine.backlink(line: line.text, linkRange: line.range))
            if let index = groups.firstIndex(where: { $0.id == row.sourceNoteID }) {
                groups[index].occurrences.append(occurrence)
            } else {
                groups.append(
                    BacklinkGroup(id: row.sourceNoteID, title: row.title ?? "", occurrences: [occurrence]))
            }
        }
        var outgoing: [String] = []
        var unresolved: [String] = []
        // An image or PDF embed is not a note: it is never "Not created yet".
        for row in try await store.outgoingLinks(noteID: noteID, asOf: instant)
        where row.targetNoteID != noteID && !row.targetIsAttachment {
            if row.targetNoteID != nil {
                let title = row.title ?? row.targetText
                if !outgoing.contains(title) { outgoing.append(title) }
            } else if !unresolved.contains(row.targetText) {
                unresolved.append(row.targetText)
            }
        }
        var mentions: [MentionHit] = []
        if instant == nil {
            mentionRanges = [:]
            for found in try await coordinator.unlinkedMentions(of: noteID) {
                let candidate = found.candidate
                let source = try await store.noteRecord(id: candidate.noteID)
                for range in found.ranges {
                    guard let line = Self.line(in: candidate.body, start: range.location, end: NSMaxRange(range)) else {
                        continue
                    }
                    let id = "\(candidate.noteID):\(candidate.versionID ?? ""):\(range.location)"
                    mentionRanges[id] = (candidate, range)
                    mentions.append(
                        MentionHit(
                            id: id, noteID: candidate.noteID, noteTitle: source?.title ?? "",
                            line: LinkLine.mention(line: line.text, match: line.range)))
                }
            }
        }
        var related: [RelatedNote] = []
        if instant == nil {
            let linked = Set(groups.map(\.id))
            var near: [SemanticHit] = []
            do {
                near = try await store.semanticNeighbors(
                    of: .note, id: noteID, notes: true, meetings: false, dictations: false,
                    floor: SemanticSearch.relatedFloor, limit: 12)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                let reason = DictationHistory.reason(error)
                HaloLog.store.notice("related notes failed reason=\(reason, privacy: .public)")
            }
            related =
                near.filter { !linked.contains($0.id) && !outgoing.contains($0.title ?? "") }
                .prefix(5)
                .map { RelatedNote(id: $0.id, title: $0.title ?? "", line: SemanticSearch.firstLine($0.text)) }
        }
        return LinksPanelState(
            backlinks: groups, outgoing: outgoing, unresolved: unresolved, mentions: mentions, related: related)
    }

    /// The line of `text` holding the UTF-16 span, and the span within that line.
    static func line(in text: String, start: Int?, end: Int?) -> (text: String, range: NSRange)? {
        let source = text as NSString
        guard let start, let end, start >= 0, end >= start, end <= source.length else { return nil }
        let lineRange = source.lineRange(for: NSRange(location: start, length: end - start))
        var line = source.substring(with: lineRange)
        while line.hasSuffix("\n") || line.hasSuffix("\r") { line.removeLast() }
        return (line, NSRange(location: start - lineRange.location, length: end - start))
    }

    private static func kind(_ type: String) -> BacklinkOccurrence.Kind {
        if type == "EMBEDS" { return .embed }
        if type.hasPrefix("PROPERTY:") { return .property(name: String(type.dropFirst("PROPERTY:".count))) }
        return .link
    }

    private static func historyRow(_ version: NoteVersionRow) -> HistoryRow {
        HistoryRow(
            id: version.versionID, createdAt: version.createdAt, author: version.author == .agent ? .agent : .owner,
            message: version.message ?? "", name: version.name)
    }

    var inspectorActions: NoteInspectorActions {
        NoteInspectorActions(
            setType: { [weak self] nameKey, type in self?.setType(nameKey: nameKey, type: type) },
            editInSource: { [weak self] name in self?.editInSource(name) },
            openNote: { [weak self] id in self?.context.openNote(id) },
            openTitle: { [weak self] title in self?.openOutgoing(title: title) },
            create: { [weak self] title in self?.createUnresolved(title: title) },
            link: { [weak self] hit in self?.link(hit) },
            linkAll: { [weak self] _ in self?.linkAll() },
            scrollTo: { [weak self] offset in self?.scrollSource(to: offset) },
            selectVersion: { [weak self] id in self?.selectVersion(id) },
            restore: { [weak self] id in self?.restore(versionID: id) },
            openAsOf: { [weak self] in self?.choosingAsOf = true },
            removeFromHistory: { [weak self] in self?.confirmingRemoveHistory = true })
    }

    private func setType(nameKey: String, type: PropertyType) {
        guard let name = document.properties.first(where: { $0.nameKey == nameKey })?.name,
            let stored = StoredPropertyType(rawValue: type.rawValue)
        else { return }
        run { try await $0.coordinator.setPropertyType(name: name, type: stored) }
    }

    /// Shows the property's line in source mode, with the caret on its value.
    private func editInSource(_ name: String) {
        guard let property = document.properties.first(where: { $0.name == name }) else { return }
        showSource()
        let start = property.valueRanges.first?.location ?? property.range.location
        scrollSource(to: property.range.location)
        editor.sourceView.setSelectedRange(NSRange(location: start, length: 0))
        editor.window?.makeFirstResponder(editor.sourceView)
    }

    private func openOutgoing(title: String) {
        Task {
            if isImported == false {
                await context.follow(target: title, anchor: nil)
                return
            }
            guard isImported == true, let rows = try? await store.outgoingLinks(noteID: noteID, asOf: asOf?.instant)
            else { return }
            let targets = Set(rows.filter { ($0.title ?? $0.targetText) == title }.compactMap(\.targetNoteID))
            guard targets.count == 1, let id = targets.first,
                let record = try? await store.noteRecord(id: id), !record.isTrashed
            else { return }
            context.follow(noteID: id, anchor: nil)
        }
    }

    private func createUnresolved(title: String) {
        if isImported == false {
            Task { await context.follow(target: title, anchor: nil) }
            return
        }
        guard isImported == true, asOf == nil,
            let link = document.links.first(where: { $0.target == title && reviewedLinks?.occurrences[$0.range] == nil }
            )
        else { return }
        follow(link)
    }

    private func link(_ hit: MentionHit) {
        guard let (candidate, occurrence) = mentionRanges[hit.id] else { return }
        run { try await $0.coordinator.linkMention(in: candidate, occurrence: occurrence, to: $0.noteID) }
    }

    private func linkAll() {
        run { try await $0.coordinator.linkAllMentions(to: $0.noteID) }
    }

    /// A coordinator write, then a fresh inspector. A failure is logged by code; the editor keeps its text.
    private func run(_ write: @escaping @MainActor (NoteEditorHost) async throws -> Void) {
        Task {
            do {
                try await write(self)
            } catch {
                HaloLog.notes.notice("notes write failed reason=\(DictationHistory.reason(error), privacy: .public)")
            }
            await refresh()
        }
    }

    // MARK: Title (D7)

    /// Renames the note to the field's text on Return or blur. A title another live note holds keeps the old title
    /// and shows the line with Open; a blank field returns to the old title.
    func commitTitle() {
        let new = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isLoaded, !new.isEmpty else {
            title = storedTitle
            return
        }
        guard new != storedTitle else { return }
        renaming = Task { await rename(to: new) }
    }

    func rename(to new: String) async {
        do {
            if let other = try await store.noteID(forTitleKey: TitleKey.make(new)), other != noteID {
                takenTitle = TakenTitle(title: new, noteID: other)
                title = storedTitle
                return
            }
            try await coordinator.rename(noteID: noteID, to: new)
            takenTitle = nil
            storedTitle = new
            title = new
        } catch StoreError.titleTaken {
            let other = (try? await store.noteID(forTitleKey: TitleKey.make(new))) ?? nil
            takenTitle = other.map { TakenTitle(title: new, noteID: $0) }
            title = storedTitle
        } catch {
            title = storedTitle
            HaloLog.notes.notice("notes rename failed reason=\(DictationHistory.reason(error), privacy: .public)")
        }
        await refresh()
    }

    /// The taken-title line's Open.
    func openTaken() {
        guard let takenTitle else { return }
        self.takenTitle = nil
        context.openNote(takenTitle.noteID)
    }

    // MARK: Modes (D5)

    /// ⇧⌘E and the toolbar's Source/Reading control.
    func toggleMode() {
        mode == .source ? showReading() : showSource()
    }

    func setMode(_ new: NoteEditorMode) {
        guard new != mode else { return }
        toggleMode()
    }

    func showReading() {
        guard isLoaded, mode == .source else { return }
        mode = .reading
        let view = editor.sourceView
        let text = view.string
        let titleKey = TitleKey.make(storedTitle)
        let taint = view.taintRuns
        Task {
            await session?.willSwitchMode()
            let reviewed = try? await store.vaultReviewedLinks(noteID: noteID, matching: text)
            if let reviewed { isImported = reviewed.isImported }
            let embeds = context.embeds(noteID: noteID, reviewed: reviewed, useNativeFallback: reviewed != nil)
            let plan = await Task.detached(priority: .userInitiated) {
                var input = ReadingSource(text: text, titleKey: titleKey, taint: taint)
                input.allowsNestedLinkActions = reviewed?.isImported == false
                return ReadingRenderer.plan(await input.resolvingEmbeds(using: embeds))
            }.value
            guard mode == .reading, text.utf8.elementsEqual(view.string.utf8) else { return }
            editor.renderer.actions = readingActions(renderedText: text)
            editor.showReading(plan)
        }
    }

    func showSource() {
        guard mode == .reading else { return }
        mode = .source
        editor.showSource()
    }

    // MARK: Links (D5, D9)

    /// A reviewed occurrence follows its stored decision, even if another note now has the same title.
    @discardableResult
    func follow(_ link: Link, renderedText: String? = nil) -> Task<Void, Never>? {
        if isImported == false, link.targetKey == nil {
            guard let url = URL(string: link.target), url.scheme != nil else { return nil }
            return LinkPolicy(opener: context.links).open(url)
        }
        let text = renderedText ?? editor.sourceView.string
        return Task {
            guard let session, await session.flush(), text.utf8.elementsEqual(editor.sourceView.string.utf8)
            else { return }
            let verifiesOccurrence = isImported != false
            if verifiesOccurrence {
                let matches = await Task.detached(priority: .userInitiated) {
                    HaloMarkdown.parse(text).links.contains {
                        $0.range == link.range && $0.target == link.target && $0.anchor == link.anchor
                    }
                }.value
                guard matches else { return }
            }
            guard let reviewed = try? await store.vaultReviewedLinks(noteID: noteID, matching: text),
                verifiesOccurrence || !reviewed.isImported, text.utf8.elementsEqual(editor.sourceView.string.utf8)
            else { return }
            switch reviewed.occurrences[link.range] {
            case .unresolved: return
            case .note(let id):
                if id == noteID {
                    if let anchor = link.anchor { scroll(to: anchor) }
                } else {
                    context.follow(noteID: id, anchor: link.anchor)
                }
                return
            case .attachment(let id, let name, let contentType):
                await context.previewImportedAttachment(id: id, name: name, contentType: contentType, from: textView)
                return
            case nil: break
            }
            if link.targetKey == nil {
                guard !reviewed.isImported, let url = URL(string: link.target), url.scheme != nil else { return }
                LinkPolicy(opener: context.links).open(url)
            } else if link.target.isEmpty || TitleKey.make(link.target) == TitleKey.make(storedTitle) {
                if let anchor = link.anchor { scroll(to: anchor) }
            } else {
                await context.follow(target: link.target, anchor: link.anchor)
            }
        }
    }

    /// Scrolls the source view to a heading or block; an anchor that no longer exists leaves the note at the top.
    func scroll(to anchor: Link.Anchor) {
        let block: Block?
        switch anchor {
        case .heading(let heading):
            let key = TitleKey.make(heading)
            block = document.headings.first { TitleKey.make($0.headingText ?? "") == key }
        case .block(let id):
            block = document.blocks.last { $0.blockID == id }
        }
        guard let block else { return }
        scrollSource(to: block.range.location)
        editor.sourceView.setSelectedRange(NSRange(location: block.range.location, length: 0))
    }

    private func scrollSource(to offset: Int) {
        showSource()
        editor.layoutSubtreeIfNeeded()
        editor.scroll(editor.sourceView, toOffset: offset)
    }

    /// Whether a link's note (and its heading or block) exists, from the completion caches: unknown counts as
    /// resolved, so a link is never dotted by mistake.
    private func resolves(_ link: Link) -> Bool {
        guard let key = link.targetKey, !key.isEmpty else { return true }
        if let reviewed = reviewedLinks?.occurrences[link.range] { return reviewed != .unresolved }
        if isImported == true, reviewedLinks == nil { return false }
        let notes = context.notes()
        guard !notes.isEmpty else { return true }
        return notes.contains { TitleKey.make($0.title) == key || $0.aliases.contains { TitleKey.make($0) == key } }
    }

    // MARK: History (D14)

    /// Compares a version with the one before it, in place of the editor.
    func selectVersion(_ versionID: String) {
        guard let index = versions.firstIndex(where: { $0.versionID == versionID }) else { return }
        let version = versions[index]
        let previous = index + 1 < versions.count ? versions[index + 1].versionID : nil
        inspector.history.selectedID = versionID
        Task {
            await session?.didBlur()
            do {
                let after = try await store.noteVersionText(versionID: versionID) ?? ""
                var before = ""
                if let previous { before = try await store.noteVersionText(versionID: previous) ?? "" }
                let lines = LineDiff.lines(before: before, after: after).map(Self.diffLine)
                asOf = nil
                diff = DiffState(comparedAt: version.createdAt, lines: lines)
            } catch {
                HaloLog.notes.notice("notes diff failed reason=\(DictationHistory.reason(error), privacy: .public)")
            }
        }
    }

    private static func diffLine(_ line: LineDiff.Line) -> DiffLine {
        switch line {
        case .unchanged(let text): DiffLine(.unchanged, text)
        case .added(let text): DiffLine(.added, text)
        case .removed(let text): DiffLine(.removed, text)
        }
    }

    /// A diff or As of view covers the editor: focus leaves it, so typing never edits the note underneath.
    func releaseEditorFocus() {
        guard let window = editor.window, let responder = window.firstResponder as? NSView,
            responder.isDescendant(of: editor)
        else { return }
        window.makeFirstResponder(nil)
    }

    /// Done or Esc: back to the editor at its selection, with focus.
    func closeHistoryView() {
        let wasAsOf = asOf != nil
        diff = nil
        asOf = nil
        asOfEditor = nil
        inspector.history.selectedID = nil
        Task {
            await Task.yield()
            editor.window?.makeFirstResponder(textView)
            if wasAsOf { await refresh() }
        }
    }

    /// Restore This Version, from the diff, the As of view or the History tab.
    func restore(versionID: String) {
        let id = noteID
        diff = nil
        asOf = nil
        asOfEditor = nil
        inspector.history.selectedID = nil
        run { try await $0.coordinator.restore(noteID: id, versionID: versionID) }
    }

    /// The version that was current at the As of instant.
    var asOfVersionID: String? {
        guard let instant = asOf?.instant else { return nil }
        return versions.first { $0.createdAt <= instant }?.versionID
    }

    /// The note's text at `instant`, read-only, with the links of that instant (D9, D14).
    func openAsOf(_ instant: Date) async {
        choosingAsOf = false
        await session?.didBlur()
        do {
            guard let text = try await store.noteText(id: noteID, asOf: instant) else {
                diff = nil
                asOf = AsOfState(instant: instant, existed: false)
                return
            }
            let view = NoteEditorScrollView(
                readingStyle: context.readingStyle, actions: readingActions(historical: true))
            var source = ReadingSource(text: text, titleKey: TitleKey.make(storedTitle))
            source.allowsNestedLinkActions = isImported == false
            let renderInput = source
            let embeds = context.embeds(noteID: noteID, reviewed: nil, useNativeFallback: isImported == false)
            let plan = await Task.detached(priority: .userInitiated) {
                ReadingRenderer.plan(await renderInput.resolvingEmbeds(using: embeds))
            }.value
            view.showReading(plan)
            asOfEditor = view
            diff = nil
            asOf = AsOfState(instant: instant, existed: true)
            inspector.links = try await links(asOf: instant)
        } catch {
            HaloLog.notes.notice("notes as of failed reason=\(DictationHistory.reason(error), privacy: .public)")
        }
    }

    /// The Save Version sheet's default name: "Version 7 Dec 2026".
    var defaultVersionName: String {
        NoteInspectorCopy.defaultVersionName(clock.day(clock.now))
    }

    /// File › Save Version…: saves pending text, then names the current version (D14).
    func saveVersion(named name: String) {
        savingVersion = false
        let id = noteID
        run { try await $0.coordinator.nameVersion(noteID: id, name: name) }
    }

    /// Remove from History, after its confirmation: drops every earlier version (D14). It cannot be undone.
    func removeHistory() {
        confirmingRemoveHistory = false
        let id = noteID
        run { host in
            await host.session?.flush()
            try await host.store.removeNoteHistory(id: id)
        }
    }

    var removeHistoryMessage: String {
        NoteInspectorCopy.removeConfirmation(count: inspector.history.earlierCount, title: storedTitle)
    }

    // MARK: Dictate (D18)

    var dictateState: DictateItemView.State {
        let dictation = context.dictation
        if dictatingHere && dictation.isListening() { return .listening }
        return canEdit && dictation.isReady() ? .idle : .unavailable
    }

    /// Focuses the editor (caret where it was) and starts a locked dictation, or ends this note's dictation.
    func dictate() {
        let dictation = context.dictation
        if dictation.isListening() {
            dictatingHere = false
            dictation.toggle()
            return
        }
        guard canEdit, dictation.isReady() else { return }
        showSource()
        editor.window?.makeFirstResponder(editor.sourceView)
        dictatingHere = true
        dictation.toggle()
    }
}
