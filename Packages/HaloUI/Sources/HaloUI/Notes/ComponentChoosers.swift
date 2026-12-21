import AppKit
import HaloNotes
import Observation
import SwiftUI

// MARK: Models

/// The table size grid (add-notes-live-editing D2): up to 8 columns by 10 body rows, 3 by 2 at first.
@MainActor @Observable public final class TableSizeModel {
    public static let maxColumns = 8
    public static let maxRows = 10
    public private(set) var columns = 3
    public private(set) var rows = 2

    public init() {}

    public func move(columns deltaColumns: Int, rows deltaRows: Int) {
        columns = min(max(columns + deltaColumns, 1), Self.maxColumns)
        rows = min(max(rows + deltaRows, 1), Self.maxRows)
    }

    public func select(columns: Int, rows: Int) {
        self.columns = min(max(columns, 1), Self.maxColumns)
        self.rows = min(max(rows, 1), Self.maxRows)
    }

    /// VoiceOver's value for the grid: "4 columns by 3 rows".
    public var accessibilityValue: String {
        "\(columns) \(columns == 1 ? "column" : "columns") by \(rows) \(rows == 1 ? "row" : "rows")"
    }
}

/// A list chooser: the callout types, or the code languages with Other… last.
@MainActor @Observable public final class ListChooserModel {
    public struct Option: Equatable, Sendable {
        public var title: String
        /// What the component writes: a callout type or a fence's info string ("" for Plain Text).
        public var value: String
    }

    public static let calloutTypes = [
        Option(title: "Note", value: "note"), Option(title: "Tip", value: "tip"),
        Option(title: "Warning", value: "warning"), Option(title: "Danger", value: "danger"),
        Option(title: "Quote", value: "quote"),
    ]

    public static let codeLanguages = [
        Option(title: "Plain Text", value: ""), Option(title: "Swift", value: "swift"),
        Option(title: "Python", value: "python"), Option(title: "JavaScript", value: "javascript"),
        Option(title: "TypeScript", value: "typescript"), Option(title: "JSON", value: "json"),
        Option(title: "Shell", value: "shell"), Option(title: "HTML", value: "html"),
        Option(title: "CSS", value: "css"),
        Option(title: "SQL", value: "sql"), Option(title: "Markdown", value: "markdown"),
        Option(title: "YAML", value: "yaml"),
    ]

    public static let otherTitle = "Other\u{2026}"
    /// The line under Other… while its text cannot be a fence's language.
    public static let otherRefusal = "Use letters, digits, +, #, - or . only."

    public let options: [Option]
    /// Whether the list ends with Other…, a typed language.
    public let allowsOther: Bool
    public private(set) var selected = 0
    /// True while Other…'s field is shown.
    public var editingOther = false
    public var otherText = ""

    public init(options: [Option], allowsOther: Bool) {
        self.options = options
        self.allowsOther = allowsOther
    }

    public var rowCount: Int { options.count + (allowsOther ? 1 : 0) }

    public func move(by delta: Int) {
        selected = (selected + delta + rowCount) % rowCount
    }

    public func select(_ index: Int) {
        if index >= 0, index < rowCount { selected = index }
    }

    /// Nil while Other…'s text is empty or valid; the refusal line otherwise.
    public var otherMessage: String? {
        let text = otherText.trimmingCharacters(in: .whitespaces)
        return text.isEmpty || BlockEdits.isValidCodeLanguage(text) ? nil : Self.otherRefusal
    }

    /// Return: the chosen value, or nil when the choice is not finished (Other… shows its field, which starts
    /// empty, and a language it refuses is not written).
    public func commit() -> String? {
        if selected < options.count { return options[selected].value }
        editingOther = true
        let text = otherText.trimmingCharacters(in: .whitespaces)
        return BlockEdits.isValidCodeLanguage(text) ? text : nil
    }
}

// MARK: Views

/// The grid: chosen cells use the neutral selection fill, never graphite or gold (design D16).
struct TableSizeView: View {
    @Bindable var model: TableSizeModel
    let choose: @MainActor () -> Void
    static let cell: CGFloat = 18

    var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
            Grid(horizontalSpacing: 2, verticalSpacing: 2) {
                ForEach(0..<(TableSizeModel.maxRows + 1), id: \.self) { row in
                    GridRow {
                        ForEach(0..<TableSizeModel.maxColumns, id: \.self) { column in
                            let chosen = column < model.columns && row <= model.rows
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .fill(
                                    chosen ? HaloTokens.Color.sidebarSelection.color : HaloTokens.Color.sunken.color
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                                        .strokeBorder(HaloTokens.Color.rule.color, lineWidth: 1)
                                )
                                .frame(width: Self.cell, height: Self.cell)
                                .onHover { inside in if inside { model.select(columns: column + 1, rows: row) } }
                                .onTapGesture {
                                    model.select(columns: column + 1, rows: row)
                                    choose()
                                }
                        }
                    }
                }
            }
            Text(model.accessibilityValue)
                .font(HaloFonts.font(HaloTokens.Typography.callout))
                .foregroundStyle(HaloTokens.Color.ink2.color)
        }
        .padding(HaloTokens.Spacing.sm)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ComponentChooserLabels.tableSize)
        .accessibilityValue(model.accessibilityValue)
    }
}

/// A list of options as in the completion popover, with Other…'s field and its refusal line.
struct ListChooserView: View {
    @Bindable var model: ListChooserModel
    let label: String
    let choose: @MainActor () -> Void
    let cancel: @MainActor () -> Void
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(0..<model.rowCount, id: \.self) { index in
                let title = index < model.options.count ? model.options[index].title : ListChooserModel.otherTitle
                Text(title)
                    .font(HaloFonts.font(HaloTokens.Typography.body))
                    .foregroundStyle(HaloTokens.Color.ink.color)
                    .padding(.horizontal, HaloTokens.Spacing.sm)
                    .frame(maxWidth: .infinity, minHeight: HaloTokens.Layout.compactRow, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: HaloTokens.Radius.md, style: .continuous)
                            .fill(index == model.selected ? HaloTokens.Color.sidebarSelection.color : Color.clear)
                    )
                    .contentShape(Rectangle())
                    .onTapGesture {
                        model.select(index)
                        choose()
                    }
                    .accessibilityAddTraits(index == model.selected ? [.isButton, .isSelected] : .isButton)
            }
            if model.editingOther {
                TextField(label, text: $model.otherText)
                    .textFieldStyle(.roundedBorder)
                    .focused($fieldFocused)
                    .accessibilityLabel(label)
                    .onSubmit(choose)
                    .onExitCommand(perform: cancel)
                    .padding(.top, HaloTokens.Spacing.xs)
                    .onAppear { fieldFocused = true }
                if let message = model.otherMessage {
                    Text(message)
                        .font(HaloFonts.font(HaloTokens.Typography.callout))
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                }
            }
        }
        .padding(HaloTokens.Spacing.xs)
        .frame(width: 220)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}

/// The choosers' accessibility labels.
public enum ComponentChooserLabels {
    public static let tableSize = "Table size"
    public static let calloutType = "Callout type"
    public static let codeLanguage = "Code language"
}

// MARK: Keys

/// The chooser's key view: arrows move, Return commits, Escape and ⌘W close (design D2 "Choosers take key").
final class ChooserKeyView: NSView {
    var onKey: (@MainActor (ChooserKey) -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        let key: ChooserKey? =
            switch event.keyCode {
            case 123: .left
            case 124: .right
            case 125: .down
            case 126: .up
            case 36, 76: .commit
            case 53: .cancel
            default: nil
            }
        if let key { onKey?(key) } else { super.keyDown(with: event) }
    }

    override func cancelOperation(_ sender: Any?) { onKey?(.cancel) }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if event.type == .keyDown, flags == .command, event.charactersIgnoringModifiers?.lowercased() == "w" {
            onKey?(.cancel)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

enum ChooserKey {
    case left, right, up, down, commit, cancel
}

/// One open chooser: its content, its key handling and its single answer.
@MainActor final class ComponentChooserController: NSViewController {
    let chooser: NoteComponent.Chooser
    let table = TableSizeModel()
    let list: ListChooserModel?
    private var answer: (@MainActor (ComponentChoice?) -> Void)?

    init(chooser: NoteComponent.Chooser, answer: @escaping @MainActor (ComponentChoice?) -> Void) {
        self.chooser = chooser
        self.answer = answer
        switch chooser {
        case .calloutType: list = ListChooserModel(options: ListChooserModel.calloutTypes, allowsOther: false)
        case .codeLanguage: list = ListChooserModel(options: ListChooserModel.codeLanguages, allowsOther: true)
        default: list = nil
        }
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    var keyView: ChooserKeyView { view as! ChooserKeyView }

    /// The chooser's accessibility label, which Other…'s field carries too.
    var label: String {
        switch chooser {
        case .calloutType: ComponentChooserLabels.calloutType
        case .codeLanguage: ComponentChooserLabels.codeLanguage
        default: ComponentChooserLabels.tableSize
        }
    }
    var isFinished: Bool { answer == nil }

    override func loadView() {
        let keyView = ChooserKeyView()
        keyView.onKey = { [weak self] key in self?.handle(key) }
        let content: AnyView =
            if let list {
                AnyView(
                    ListChooserView(
                        model: list, label: label,
                        choose: { [weak self] in self?.handle(.commit) },
                        cancel: { [weak self] in self?.handle(.cancel) }))
            } else {
                AnyView(TableSizeView(model: table, choose: { [weak self] in self?.handle(.commit) }))
            }
        let host = NSHostingView(
            rootView: content.background(HaloTokens.Color.surface.color))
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

    func handle(_ key: ChooserKey) {
        switch (key, list) {
        case (.cancel, _): finish(nil)
        case (.left, nil): table.move(columns: -1, rows: 0)
        case (.right, nil): table.move(columns: 1, rows: 0)
        case (.up, nil): table.move(columns: 0, rows: -1)
        case (.down, nil): table.move(columns: 0, rows: 1)
        case (.commit, nil): finish(.table(columns: table.columns, rows: table.rows))
        case (.up, let list?): list.move(by: -1)
        case (.down, let list?): list.move(by: 1)
        case (.commit, let list?):
            guard let value = list.commit() else {
                preferredContentSize = view.fittingSize
                return
            }
            finish(chooser == .calloutType ? .callout(type: value) : .codeBlock(language: value))
        case (.left, _), (.right, _): break
        }
    }

    /// Answers once; later calls do nothing.
    func finish(_ choice: ComponentChoice?) {
        guard let answer else { return }
        self.answer = nil
        answer(choice)
    }
}

// MARK: Presenting

/// Presents the choosers of one text view as popovers that take key (design D2, D16): Return commits, Escape and
/// ⌘W close without a change, and either way focus returns to the note at its caret. A Halo write cancels the open
/// one (`HaloTextView.reload` calls `cancel()`).
@MainActor final class ComponentChoosers: NSObject, NSPopoverDelegate {
    private(set) var controller: ComponentChooserController?
    private(set) var linkController: LinkEditorController?
    private var popover: NSPopover?
    private var dateAnchor: NSView?
    /// The open Date… picker's state.
    private(set) var dateBox: DateChooserBox?
    private var dateAnswer: (@MainActor (Date?) -> Void)?
    private weak var textView: HaloTextView?

    var isOpen: Bool { controller != nil || linkController != nil || dateAnswer != nil }

    /// Opens `chooser` at `anchor`; `text` is the selected text Link… and Note Link… start from.
    func present(
        _ chooser: NoteComponent.Chooser, in textView: HaloTextView, anchor: NSRange, text: String = "",
        done: @escaping @MainActor (ComponentChoice?) -> Void
    ) {
        cancel()
        self.textView = textView
        let rect = Self.rect(for: anchor, in: textView)
        switch chooser {
        case .tableSize, .calloutType, .codeLanguage:
            let controller = ComponentChooserController(chooser: chooser) { [weak self, weak textView] choice in
                self?.close()
                if let textView { textView.window?.makeFirstResponder(textView) }
                done(choice)
            }
            self.controller = controller
            show(controller, keyView: controller.keyView, at: rect, in: textView)
        case .date:
            presentDate(in: textView, at: rect) { [weak textView] date in
                guard let textView, let date else {
                    done(nil)
                    return
                }
                let title = textView.completionSource?.dailyNoteTitle(date) ?? CompletionSource().dailyNoteTitle(date)
                done(.text("[[\(title)]]"))
            }
        case .link, .noteLink:
            let model = LinkEditorModel(
                text: text, notesOnly: chooser == .noteLink, source: textView.completionSource ?? CompletionSource())
            presentLinkEditor(model, in: textView, anchor: anchor) { result in
                if case .write(let markdown)? = result { done(.text(markdown)) } else { done(nil) }
            }
        case .file:
            done(nil)
        }
    }

    /// Opens the link editor at `anchor`; `done` answers once, nil when it closed without a change.
    func presentLinkEditor(
        _ model: LinkEditorModel, in textView: HaloTextView, anchor: NSRange,
        done: @escaping @MainActor (LinkEditorResult?) -> Void
    ) {
        cancel()
        self.textView = textView
        let controller = LinkEditorController(model: model) { [weak self, weak textView] result in
            self?.close()
            if let textView { textView.window?.makeFirstResponder(textView) }
            done(result)
        }
        controller.follow = { [weak textView] link in textView?.followLink?(link) }
        linkController = controller
        show(controller, keyView: controller.keyView, at: Self.rect(for: anchor, in: textView), in: textView)
    }

    private func show(_ controller: NSViewController, keyView: NSView, at rect: NSRect, in textView: HaloTextView) {
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = false
        popover.contentViewController = controller
        popover.delegate = self
        self.popover = popover
        popover.show(relativeTo: rect, of: textView, preferredEdge: .maxY)
        if controller is ComponentChooserController { controller.view.window?.makeFirstResponder(keyView) }
    }

    /// Closes the open chooser without a choice.
    func cancel() {
        controller?.finish(nil)
        linkController?.finish(nil)
        answerDate(nil)
    }

    private func close() {
        let popover = self.popover
        self.popover = nil
        controller = nil
        linkController = nil
        popover?.delegate = nil
        popover?.close()
    }

    func popoverDidClose(_ notification: Notification) {
        controller?.finish(nil)
        linkController?.finish(nil)
    }

    // MARK: Date…

    /// The shared date picker popover (add-date-picker), opened from an invisible anchor at the caret; Apply links
    /// the day's daily note as `@` does, Cancel and a click outside insert nothing.
    private func presentDate(in textView: HaloTextView, at rect: NSRect, answer: @escaping @MainActor (Date?) -> Void) {
        dateAnswer = answer
        let clock = (textView.completionSource ?? CompletionSource()).clock()
        let box = DateChooserBox(
            state: DatePickerState(mode: .date, value: nil, now: clock.now, calendar: clock.calendar))
        dateBox = box
        // The picker can close just before it hands over an applied date, so a close answers on the next turn.
        box.closed = { [weak self] in DispatchQueue.main.async { self?.answerDate(nil) } }
        box.applied = { [weak self] date in self?.answerDate(date) }
        let host = NSHostingView(rootView: DateChooserAnchor(box: box))
        host.frame = NSRect(x: rect.minX, y: rect.minY, width: max(rect.width, 1), height: max(rect.height, 1))
        textView.addSubview(host)
        dateAnchor = host
        box.isPresented = true
    }

    /// Answers the open Date… once, removes its anchor and returns focus to the note.
    func answerDate(_ date: Date?) {
        guard let answer = dateAnswer else { return }
        dateAnswer = nil
        dateAnchor?.removeFromSuperview()
        dateAnchor = nil
        dateBox = nil
        if let textView { textView.window?.makeFirstResponder(textView) }
        answer(date)
    }

    /// The anchor's rect in the text view: the range's first line, or the caret.
    static func rect(for range: NSRange, in textView: HaloTextView) -> NSRect {
        let screen = textView.firstRect(
            forCharacterRange: NSRange(location: range.location, length: 0), actualRange: nil)
        guard let window = textView.window, screen != .zero else {
            return NSRect(x: 0, y: 0, width: 1, height: 1)
        }
        let rect = textView.convert(window.convertFromScreen(screen), from: nil)
        return NSRect(x: rect.minX, y: rect.minY, width: max(rect.width, 1), height: max(rect.height, 1))
    }
}

/// Date…'s picker state and its two endings.
@MainActor @Observable final class DateChooserBox {
    var state: DatePickerState
    var isPresented = false {
        didSet {
            if oldValue, !isPresented { closed?() }
        }
    }
    @ObservationIgnored var closed: (@MainActor () -> Void)?
    @ObservationIgnored var applied: (@MainActor (Date) -> Void)?

    init(state: DatePickerState) { self.state = state }
}

struct DateChooserAnchor: View {
    @Bindable var box: DateChooserBox

    var body: some View {
        Color.clear
            .datePickerPopover(isPresented: $box.isPresented, state: $box.state) { date in
                if let date { box.applied?(date) }
            }
    }
}

extension HaloTextView {
    /// The chooser the view opens when no test replaced `presentChooser`.
    func presentDefaultChooser(
        _ chooser: NoteComponent.Chooser, anchor: NSRange, done: @escaping @MainActor (ComponentChoice?) -> Void
    ) {
        let selection = selectedRange()
        let text = anchor == selection && selection.length > 0 ? (string as NSString).substring(with: selection) : ""
        componentChoosers.present(chooser, in: self, anchor: anchor, text: text, done: done)
    }
}
