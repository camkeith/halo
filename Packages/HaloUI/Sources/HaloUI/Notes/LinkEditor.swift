import AppKit
import HaloCore
import HaloNotes
import Observation
import SwiftUI

/// The link editor's state (add-notes-live-editing D5): Text and Target, where Target is a note title (searched
/// like the `[[` popover) or a URL. It writes Obsidian-compatible Markdown that a typed value can never break, and
/// it never fetches a URL or a page title.
@MainActor @Observable public final class LinkEditorModel {
    public enum Field: Sendable {
        case text, target
    }

    public var text: String
    public var target: String {
        didSet { if target != oldValue { refreshMatches() } }
    }
    /// The link being edited, nil for a new one.
    public let existing: NoteLink?
    /// True when the link is in a table row, where `|` is written `\|` (design D2, D9).
    public let inTableRow: Bool
    /// Note Link… searches notes; Link… takes a note or a URL.
    public let notesOnly: Bool
    public private(set) var matches: [NoteCandidate] = []
    /// While true the date picker shows in place of the note search (a daily note link).
    public var showsDatePicker = false
    @ObservationIgnored let source: CompletionSource

    public init(
        text: String = "", target: String = "", existing: NoteLink? = nil, inTableRow: Bool = false,
        notesOnly: Bool = false, source: CompletionSource
    ) {
        self.text = text
        self.target = target
        self.existing = existing
        self.inTableRow = inTableRow
        self.notesOnly = notesOnly
        self.source = source
        refreshMatches()
        showsDatePicker = dailyDate != nil
    }

    /// The model for the link at `link`: Target "Roadmap" and Text "the plan" for `[[Roadmap|the plan]]`.
    public convenience init(editing link: NoteLink, inTableRow: Bool, source: CompletionSource) {
        var target = link.target
        switch link.anchor {
        case .heading(let heading)?: target += "#" + heading
        case .block(let id)?: target += "#^" + id
        case nil: break
        }
        let text = link.syntax == .autolink || link.syntax == .url ? "" : (link.display ?? "")
        self.init(text: text, target: target, existing: link, inTableRow: inTableRow, source: source)
    }

    /// Text takes key first when it is empty, else Target (design D5).
    public var firstField: Field { text.isEmpty ? .text : .target }

    /// The target's URL scheme, or nil for a note.
    public var scheme: String? { NoteLink.scheme(of: target.trimmingCharacters(in: .whitespaces)) }
    /// Whether Open goes to the browser, so it carries the arrow and the help "Opens in your browser".
    public var opensInBrowser: Bool { scheme == "http" || scheme == "https" }
    /// The day the target's daily note stands for, when it is one.
    public var dailyDate: Date? { scheme == nil ? source.dailyNoteDate(noteTitle) : nil }

    /// The note title of a note target, without its `#anchor`.
    var noteTitle: String {
        let trimmed = target.trimmingCharacters(in: .whitespaces)
        guard let hash = trimmed.firstIndex(of: "#") else { return trimmed }
        return String(trimmed[..<hash])
    }

    /// A new date rewrites only the target, keeping its anchor.
    public func pick(_ date: Date) {
        let trimmed = target.trimmingCharacters(in: .whitespaces)
        let anchor = trimmed.firstIndex(of: "#").map { String(trimmed[$0...]) } ?? ""
        target = source.dailyNoteTitle(date) + anchor
    }

    public func choose(_ note: NoteCandidate) {
        target = note.title
    }

    private func refreshMatches() {
        let query = noteTitle
        guard scheme == nil, !query.isEmpty else {
            matches = []
            return
        }
        let notes = source.notes()
        let key = TitleKey.make(query)
        let ranked = source.rank?(query, notes) ?? notes.filter { TitleKey.make($0.title).contains(key) }
        matches = Array(ranked.prefix(6))
    }

    // MARK: Markdown

    /// The Markdown Done writes, or nil when there is no target to link (or a title only a note URL can hold and
    /// the note has none).
    public var markdown: String? {
        let target = target.trimmingCharacters(in: .whitespaces)
        guard !target.isEmpty else { return nil }
        let text = Self.oneLine(text)
        let written: String?
        if NoteLink.scheme(of: target) != nil {
            written = Self.urlLink(text: text, url: target)
        } else {
            written = noteLink(text: text, target: target)
        }
        guard let written else { return nil }
        return inTableRow ? BlockEdits.escapingPipes(written) : written
    }

    /// `[[Title]]` or `[[Title|text]]`; a title or text holding `|`, `]]` or a line break falls back to a Markdown
    /// link to the note's own URL, as the plus picker does.
    private func noteLink(text: String, target: String) -> String? {
        let display = text.isEmpty || text == target ? nil : text
        let breaks = { (value: String) in value.contains("|") || value.contains("]]") || value.contains("[[") }
        if !breaks(target), !breaks(display ?? "") {
            return display.map { "[[\(target)|\($0)]]" } ?? "[[\(target)]]"
        }
        let key = TitleKey.make(noteTitle)
        guard let url = source.notes().first(where: { TitleKey.make($0.title) == key })?.url else { return nil }
        return InsertItem.link(title: display ?? target, url: url)
    }

    /// `<url>` when the text is the URL itself and an autolink can hold it, else `[text](url)` with `[`, `]` and
    /// `\` escaped in the text and the destination in `<...>` when it holds a space, `<`, `>` or an unbalanced
    /// parenthesis.
    static func urlLink(text: String, url: String) -> String {
        let autolinkable = !url.contains(where: { $0.isWhitespace || $0 == "<" || $0 == ">" })
        if text.isEmpty || text == url, autolinkable { return "<\(url)>" }
        var label = ""
        for character in text.isEmpty ? url : text {
            if "[]\\".contains(character) { label.append("\\") }
            label.append(character)
        }
        var depth = 0
        var balanced = true
        for character in url {
            if character == "(" { depth += 1 }
            if character == ")" {
                depth -= 1
                if depth < 0 { balanced = false }
            }
        }
        balanced = balanced && depth == 0
        let plain = balanced && !url.contains(where: { $0.isWhitespace || $0 == "<" || $0 == ">" })
        if plain { return "[\(label)](\(url))" }
        var destination = ""
        for character in url {
            if "<>\\".contains(character) { destination.append("\\") }
            destination.append(character)
        }
        return "[\(label)](<\(destination)>)"
    }

    /// A line break in Text becomes a space.
    static func oneLine(_ text: String) -> String {
        text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).joined(separator: " ")
    }
}

/// What the link editor ended with.
public enum LinkEditorResult: Sendable, Equatable {
    case write(String)
    /// Remove Link: the link becomes its text.
    case remove
}

// MARK: View

struct LinkEditorView: View {
    @Bindable var model: LinkEditorModel
    let finish: @MainActor (LinkEditorResult?) -> Void
    let open: @MainActor () -> Void
    @FocusState private var focus: LinkEditorModel.Field?

    static let textLabel = "Link text"
    static let targetLabel = "Link target"

    var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
            TextField(Self.textLabel, text: $model.text)
                .focused($focus, equals: .text)
                .accessibilityLabel(Self.textLabel)
                .onSubmit(done)
            TextField(model.notesOnly ? "Note" : "Note or URL", text: $model.target)
                .focused($focus, equals: .target)
                .accessibilityLabel(Self.targetLabel)
                .onSubmit(done)
            if model.showsDatePicker, let day = model.dailyDate {
                Color.clear.frame(height: 1)
                    .datePickerPopover(
                        isPresented: $model.showsDatePicker,
                        state: .constant(
                            DatePickerState(
                                mode: .date, value: day, now: model.source.clock().now,
                                calendar: model.source.clock().calendar))
                    ) { date in
                        if let date { model.pick(date) }
                    }
            } else if !model.matches.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(model.matches, id: \.title) { note in
                        Text(note.title)
                            .font(HaloFonts.font(HaloTokens.Typography.body))
                            .foregroundStyle(HaloTokens.Color.ink.color)
                            .padding(.horizontal, HaloTokens.Spacing.sm)
                            .frame(maxWidth: .infinity, minHeight: HaloTokens.Layout.compactRow, alignment: .leading)
                            .contentShape(Rectangle())
                            .onTapGesture { model.choose(note) }
                            .accessibilityAddTraits(.isButton)
                    }
                }
            }
            HStack {
                if model.existing != nil {
                    Button("Remove Link") { finish(.remove) }
                }
                Spacer()
                Button(action: open) {
                    if model.opensInBrowser {
                        Label("Open", systemImage: "arrow.up.right")
                    } else {
                        Text("Open")
                    }
                }
                .help(model.opensInBrowser ? LinkPolicy.browserHint : "")
                .disabled(model.markdown == nil)
                Button("Done", action: done)
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.markdown == nil)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(HaloTokens.Spacing.md)
        .frame(width: 320)
        .background(HaloTokens.Color.surface.color)
        .onExitCommand { finish(nil) }
        .onAppear { focus = model.firstField }
    }

    private func done() {
        guard let markdown = model.markdown else { return }
        finish(.write(markdown))
    }
}

// MARK: Presenting and editing

/// The link editor's popover content: Escape and ⌘W close it without a change, as every chooser does.
@MainActor final class LinkEditorController: NSViewController {
    let model: LinkEditorModel
    var follow: (@MainActor (NoteLink) -> Void)?
    private var answer: (@MainActor (LinkEditorResult?) -> Void)?

    init(model: LinkEditorModel, answer: @escaping @MainActor (LinkEditorResult?) -> Void) {
        self.model = model
        self.answer = answer
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    var keyView: ChooserKeyView { view as! ChooserKeyView }

    override func loadView() {
        let keyView = ChooserKeyView()
        keyView.onKey = { [weak self] key in if key == .cancel { self?.finish(nil) } }
        let host = NSHostingView(
            rootView: LinkEditorView(
                model: model, finish: { [weak self] in self?.finish($0) }, open: { [weak self] in self?.open() }))
        host.translatesAutoresizingMaskIntoConstraints = false
        keyView.addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: keyView.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: keyView.trailingAnchor),
            host.topAnchor.constraint(equalTo: keyView.topAnchor),
            host.bottomAnchor.constraint(equalTo: keyView.bottomAnchor),
        ])
        view = keyView
        preferredContentSize = host.fittingSize
    }

    /// Done: the Markdown, when there is a target to link.
    func done() {
        guard let markdown = model.markdown else { return }
        finish(.write(markdown))
    }

    /// Open: follows the link as written now, through the note's link policy; it never fetches anything here.
    func open() {
        guard let markdown = model.markdown, let link = HaloMarkdown.parse(markdown).links.first else { return }
        follow?(link)
    }

    /// Answers once; later calls do nothing.
    func finish(_ result: LinkEditorResult?) {
        guard let answer else { return }
        self.answer = nil
        answer(result)
    }
}

extension HaloTextView {
    /// Format › Edit Link… and ⌘K with the caret in a link (design D5): the link editor on that link. Done rewrites
    /// only what changed, Remove Link keeps the text, each one Undo.
    @objc public func editLink(_ sender: Any?) {
        guard isEditable, readingRenderer == nil, let link = editableLink() else { return }
        let block = scannedBlock(containing: link.range.location)
        let model = LinkEditorModel(
            editing: link, inTableRow: block?.kind == .tableRow, source: completionSource ?? CompletionSource())
        let before = string
        let selection = selectedRange()
        componentChoosers.presentLinkEditor(model, in: self, anchor: link.range) { [weak self] result in
            guard let self, self.string == before else { return }
            self.setSelectedRange(selection)
            switch result {
            case .write(let markdown)?:
                self.rewrite(link.range, as: markdown, actionName: "Edit Link")
            case .remove?:
                let plain = link.display ?? link.target
                self.rewrite(
                    link.range, as: model.inTableRow ? BlockEdits.escapingPipes(plain) : plain,
                    actionName: "Remove Link")
            case nil:
                break
            }
        }
    }

    /// The link at the caret (or touching it), when it is a link rather than an embed.
    func editableLink() -> NoteLink? {
        guard selectedRange().length == 0, let link = link(at: selectedRange().location, includingEnd: true),
            link.kind == .link
        else { return nil }
        return link
    }

    /// Replaces `range` with `text` by the smallest edits, so the characters both share keep their bytes and
    /// their provenance, with the caret after the new text.
    @discardableResult
    func rewrite(_ range: NSRange, as text: String, actionName: String) -> Bool {
        let old = (string as NSString).substring(with: range)
        let edits = Self.minimalEdits(from: old, to: text, at: range.location)
        let caret = NSRange(location: range.location + (text as NSString).length, length: 0)
        guard !edits.isEmpty else {
            setSelectedRange(caret)
            return true
        }
        return replace(edits, selecting: caret, actionName: actionName)
    }

    /// The edits that turn `old` (at `location`) into `new`: two insertions when `new` holds `old` whole, two
    /// deletions when `old` holds `new` whole, else one replacement of the differing middle.
    static func minimalEdits(from old: String, to new: String, at location: Int) -> [(range: NSRange, text: String)] {
        let oldUnits = old as NSString
        let newUnits = new as NSString
        guard old != new else { return [] }
        if oldUnits.length > 0 {
            let found = newUnits.range(of: old)
            if found.location != NSNotFound {
                return [
                    (NSRange(location: location, length: 0), newUnits.substring(to: found.location)),
                    (
                        NSRange(location: location + oldUnits.length, length: 0),
                        newUnits.substring(from: NSMaxRange(found))
                    ),
                ].filter { !$0.1.isEmpty }
            }
        }
        if newUnits.length > 0 {
            let found = oldUnits.range(of: new)
            if found.location != NSNotFound {
                return [
                    (NSRange(location: location, length: found.location), ""),
                    (NSRange(location: location + NSMaxRange(found), length: oldUnits.length - NSMaxRange(found)), ""),
                ].filter { $0.0.length > 0 }
            }
        }
        var prefix = 0
        while prefix < oldUnits.length, prefix < newUnits.length,
            oldUnits.character(at: prefix) == newUnits.character(at: prefix)
        {
            prefix += 1
        }
        var suffix = 0
        while suffix < oldUnits.length - prefix, suffix < newUnits.length - prefix,
            oldUnits.character(at: oldUnits.length - 1 - suffix) == newUnits.character(at: newUnits.length - 1 - suffix)
        {
            suffix += 1
        }
        // Never split a surrogate pair.
        if prefix > 0, prefix < oldUnits.length, UTF16.isTrailSurrogate(oldUnits.character(at: prefix)) { prefix -= 1 }
        if suffix > 0, UTF16.isLeadSurrogate(oldUnits.character(at: oldUnits.length - suffix - 1)) { suffix -= 1 }
        let range = NSRange(location: location + prefix, length: oldUnits.length - prefix - suffix)
        return [(range, newUnits.substring(with: NSRange(location: prefix, length: newUnits.length - prefix - suffix)))]
    }
}
