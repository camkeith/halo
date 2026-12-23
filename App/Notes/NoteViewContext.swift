import AppKit
import HaloCore
import HaloData
import HaloNotes
import HaloUI
import PDFKit
import UniformTypeIdentifiers

/// Dictation into the open note from its toolbar (add-notes-editor D18): the App's controller, or a test's fake.
/// `toggle` starts a locked dictation, or ends the one that is listening.
struct NoteDictation {
    /// The hotkey and the microphone are ready (`HealthReport`); the Dictate item is disabled otherwise.
    var isReady: @MainActor () -> Bool = { false }
    /// A dictation is listening.
    var isListening: @MainActor () -> Bool = { false }
    /// The capture's smoothed level in dBFS, as the floating bar reads it.
    var level: @MainActor () -> Double = { -160 }
    var toggle: @MainActor () -> Void = {}
}

/// What every note view in the main window shares (D5, D8, D11, D12, D18): the coordinator, the text size, paste
/// support, the link opener, dictation, the library's notes and tags for completion, and the window's navigation.
/// One per App; tests build their own over a temporary store.
@MainActor final class NoteViewContext {
    let coordinator: NotesCoordinator
    let readingStyle: ReadingStyle
    let paste: NotePasteSupport
    var links: LinkOpener
    var dictation: NoteDictation
    var clock: @MainActor () -> NoteClock = { NoteClock() }
    /// Pushes a note onto the main window's stack.
    var openNote: @MainActor (_ noteID: String) -> Void = { _ in }
    /// Whether the window's stack still holds the note; a note view whose note left it closes its session.
    var isOpenInWindow: @MainActor (_ noteID: String) -> Bool = { _ in false }
    /// Remember… in the context menu (add-agent-memory D4).
    var offersMemory = MemoryOffer.isEnabled
    /// The library's live notes, for link completion.
    var notes: @MainActor () -> [NoteCandidate] = { [] }
    /// The library's tag paths, for tag completion.
    var tags: @MainActor () -> [String] = { [] }
    /// The file panel for Image or PDF… over `window`: the chosen file, or nil when cancelled. Tests pass a
    /// temporary file or a cancel.
    var chooseFile: @MainActor (_ window: NSWindow, _ done: @escaping @MainActor (URL?) -> Void) -> Void =
        NoteViewContext.openPanel

    /// The anchor a followed link asked for, consumed when the target note's view loads (D5).
    private var anchors: [String: Link.Anchor] = [:]
    private var titleFocus: Set<String> = []
    /// Parsed notes by title key, for heading and block completion; filled on demand.
    private var documents: [String: (id: String, body: String, document: NoteDocument)] = [:]
    private var loading: Set<String> = []
    private var hosts: [WeakHost] = []
    private lazy var attachmentPreview = AttachmentPreviewController(store: store)

    var store: LocalStore { coordinator.store }

    init(
        coordinator: NotesCoordinator, readingStyle: ReadingStyle, paste: NotePasteSupport, links: LinkOpener,
        dictation: NoteDictation = NoteDictation()
    ) {
        self.coordinator = coordinator
        self.readingStyle = readingStyle
        self.paste = paste
        self.links = links
        self.dictation = dictation
    }

    /// The live context over `store`'s coordinator: paste and attachments through the coordinator's sessions, links
    /// and remote images through the live opener.
    static func live(
        coordinator: NotesCoordinator, settings: NotesSettings, isOffline: @escaping @MainActor () -> Bool = { false }
    ) -> NoteViewContext {
        let attachments = NoteAttachments(store: coordinator.store) { [weak coordinator] view in
            coordinator?.session(for: view)?.noteID
        }
        let paste = NotePasteSupport(settings: settings, attachments: attachments)
        let loader = RemoteImageLoader(configuration: RemoteImageLoader.productionConfiguration())
        return NoteViewContext(
            coordinator: coordinator, readingStyle: ReadingStyle(), paste: paste,
            links: .live(loader: loader, isOffline: isOffline))
    }

    // MARK: Hosts

    /// The view state for a note pushed onto the window's stack. Inert until its view appears.
    func makeHost(noteID: String) -> NoteEditorHost {
        let host = NoteEditorHost(noteID: noteID, context: self)
        hosts.removeAll { $0.host == nil }
        hosts.append(WeakHost(host: host))
        return host
    }

    /// The loaded note views of `noteID`, oldest first.
    func hosts(noteID: String) -> [NoteEditorHost] {
        hosts.compactMap(\.host).filter { $0.noteID == noteID && $0.isLoaded }
    }

    /// The view of the note on top of a window's stack, which the window's note commands act on: the newest loaded
    /// view of that note still in a window (a note pushed twice has two, and a view popped off the stack may outlive
    /// its window for a moment).
    func shownHost(path: [LibraryRoute]) -> NoteEditorHost? {
        guard case .item(.note, let id)? = path.last else { return nil }
        let loaded = hosts(noteID: id)
        return loaded.last { $0.editor.window != nil } ?? loaded.last
    }

    // MARK: Following links (D5)

    /// Opens the note a link names, created when it does not exist yet (D9, D16), scrolled to the link's anchor.
    func follow(target: String, anchor: Link.Anchor?) async {
        do {
            let id = try await coordinator.noteForLink(target)
            follow(noteID: id, anchor: anchor)
        } catch {
            HaloLog.notes.notice("notes follow failed reason=\(DictationHistory.reason(error), privacy: .public)")
        }
    }

    func follow(noteID: String, anchor: Link.Anchor?) {
        anchors[noteID] = anchor
        openNote(noteID)
    }

    /// Nothing in an imported note leaves Halo: its web, mail and other links and its remote images do nothing
    /// (add-notes-vault O7).
    var importedLinks: LinkOpener {
        var opener = LinkOpener.inert
        opener.isOffline = { true }
        return opener
    }

    func previewImportedAttachment(id: String, name: String, contentType: String, from view: NSView) async {
        guard let bytes = try? await store.vaultNativeAttachmentBytes(id: id), let window = view.window else { return }
        if contentType == "application/pdf", let document = PDFDocument(data: bytes) {
            PDFSheet(document: document, name: name, policy: LinkPolicy(opener: importedLinks)).present(on: window)
        } else if contentType.hasPrefix("image/") {
            attachmentPreview.show([.init(source: .memory(bytes), name: name, kind: "image")], at: 0, from: view)
        }
    }

    func takeAnchor(for noteID: String) -> Link.Anchor? {
        anchors.removeValue(forKey: noteID)
    }

    // MARK: New Note (D7)

    /// New Note: "Untitled" (then "Untitled 2" and so on) in `folderID`, pushed with its title field focused and
    /// its text selected.
    func newNote(folderID: String?) async {
        do {
            let id = try await coordinator.newNote(folderID: folderID)
            titleFocus.insert(id)
            openNote(id)
        } catch {
            HaloLog.notes.notice("notes new failed reason=\(DictationHistory.reason(error), privacy: .public)")
        }
    }

    /// Whether the note's view should focus its title once it loads (a note New Note just made).
    func takeTitleFocus(for noteID: String) -> Bool {
        titleFocus.remove(noteID) != nil
    }

    // MARK: Completion (D11)

    /// The images and PDFs Halo keeps, in a sheet over `window` (add-small-requests D3).
    static func openPanel(_ window: NSWindow, _ done: @escaping @MainActor (URL?) -> Void) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = LocalStore.attachmentContentTypes.compactMap { UTType(mimeType: $0) }
        panel.message = "Halo keeps an encrypted copy in this note. The file you choose stays where it is."
        panel.prompt = InsertPicker.title
        panel.beginSheetModal(for: window) { response in
            done(response == .OK ? panel.url : nil)
        }
    }

    func completionSource() -> CompletionSource {
        var source = CompletionSource(
            notes: { [weak self] in self?.notes() ?? [] },
            headings: { [weak self] title in
                self?.document(title)?.document.headings.compactMap(\.headingText) ?? []
            },
            blocks: { [weak self] title in self?.blocks(title) ?? [] },
            tags: { [weak self] in self?.tags() ?? [] },
            dailyTitle: { [weak self] day in self?.dailyTitle(day) ?? day.rawValue },
            ensureBlockID: { [weak self] title, block in self?.ensureBlockID(title: title, block: block) },
            rank: { query, notes in
                let candidates = notes.enumerated().map {
                    TitleCandidate(id: String($0.offset), title: $0.element.title, createdAt: .distantPast)
                }
                return TitleMatcher(candidates).rank(query).compactMap { Int($0.id).map { notes[$0] } }
            })
        // Date… and the link editor open on the note clock and name daily notes in the owner's format
        // (add-notes-live-editing D2, D5).
        source.clock = { [weak self] in self?.clock() ?? NoteClock() }
        let fallback = source
        source.dailyNoteTitle = { [weak coordinator = self.coordinator] date in
            guard let coordinator else { return fallback.dailyNoteTitle(date) }
            return coordinator.days.title(date, format: coordinator.settings.effectiveDailyTitleFormat)
        }
        source.dailyNoteDate = { [weak coordinator = self.coordinator] title in
            guard let coordinator else { return fallback.dailyNoteDate(title) }
            return coordinator.days.date(fromTitle: title, format: coordinator.settings.effectiveDailyTitleFormat)
        }
        return source
    }

    /// A note's parse by title, or nil while it loads (the next keystroke shows it).
    private func document(_ title: String) -> (id: String, body: String, document: NoteDocument)? {
        let key = TitleKey.make(title)
        if let cached = documents[key] { return cached }
        guard !loading.contains(key) else { return nil }
        loading.insert(key)
        let store = self.store
        Task {
            defer { self.loading.remove(key) }
            guard let id = try? await store.noteID(forTitleKey: key), let body = try? await store.noteBody(id: id)
            else { return }
            self.documents[key] = (id, body, HaloMarkdown.parse(body))
        }
        return nil
    }

    private func blocks(_ title: String) -> [BlockCandidate] {
        guard let entry = document(title) else { return [] }
        let text = entry.body as NSString
        return entry.document.blocks.compactMap { block in
            switch block.kind {
            case .paragraph, .listItem, .blockQuote, .callout: break
            default: return nil
            }
            var excerpt = text.substring(with: block.range).trimmingCharacters(in: .whitespacesAndNewlines)
            if let idRange = block.blockIDRange, NSMaxRange(idRange) <= NSMaxRange(block.range) {
                excerpt = text.substring(
                    with: NSRange(location: block.range.location, length: idRange.location - block.range.location)
                )
                .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return BlockCandidate(excerpt: String(excerpt.prefix(80)), blockID: block.blockID, range: block.range)
        }
    }

    /// The block's id, or a new one written into its note in its own change set (D9).
    private func ensureBlockID(title: String, block: BlockCandidate) -> String? {
        if let id = block.blockID { return id }
        let key = TitleKey.make(title)
        let seed = UInt64.random(in: .min ... .max)
        guard let entry = documents[key],
            let result = BlockIDs.ensure(in: entry.body, blockRange: block.range, seed: seed)
        else { return nil }
        documents[key] = nil
        let coordinator = self.coordinator
        Task {
            do {
                _ = try await coordinator.ensureBlockID(noteID: entry.id, blockRange: block.range, seed: seed)
            } catch {
                HaloLog.notes.notice("notes block id failed reason=\(DictationHistory.reason(error), privacy: .public)")
            }
        }
        return result.id
    }

    private func dailyTitle(_ day: RelativeDay) -> String {
        let offset =
            switch day {
            case .today: 0
            case .tomorrow: 1
            case .yesterday: -1
            }
        let days = coordinator.days
        let date = days.calendar.date(byAdding: .day, value: offset, to: coordinator.now()) ?? coordinator.now()
        return days.title(date, format: coordinator.settings.effectiveDailyTitleFormat)
    }

    // MARK: Embeds (D12)

    /// Attachments and embedded notes for the Reading view, read from the store off the main thread.
    func embeds(noteID: String, reviewed: VaultReviewedLinks?, useNativeFallback: Bool) -> EmbedSource {
        let store = self.store
        return EmbedSource(
            attachmentData: { name in try? await store.attachmentData(name: name)?.data },
            note: { key in
                guard let id = try? await store.noteID(forTitleKey: key),
                    let record = try? await store.noteRecord(id: id), !record.isTrashed
                else { return nil }
                let snapshot = try? await store.vaultReviewedLinks(noteID: id, matching: record.body)
                return EmbeddedNote(
                    title: record.title ?? "", text: record.body, document: HaloMarkdown.parse(record.body),
                    allowsLinkActions: snapshot?.isImported == false)
            },
            reviewed: { link in
                guard useNativeFallback else { return .unavailable }
                switch reviewed?.occurrences[link.range] {
                case .unresolved: return .unavailable
                case .note(let id):
                    guard id != noteID, let record = try? await store.noteRecord(id: id), !record.isTrashed else {
                        return .unavailable
                    }
                    return .note(
                        EmbeddedNote(
                            title: record.title ?? "", text: record.body, document: HaloMarkdown.parse(record.body),
                            allowsLinkActions: false))
                case .attachment(let id, let name, let contentType):
                    guard let bytes = try? await store.vaultNativeAttachmentBytes(id: id) else { return .unavailable }
                    return .attachment(name: name, contentType: contentType, bytes: bytes)
                case nil: return nil
                }
            })
    }
}

private struct WeakHost {
    weak var host: NoteEditorHost?
}
