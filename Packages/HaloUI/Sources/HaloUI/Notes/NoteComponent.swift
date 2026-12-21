import AppKit
import HaloCore
import HaloNotes

/// The one list of components every insert surface shows (add-notes-live-editing D2): the "/" menu, the Insert
/// menu, the block "+", the context menu's Insert submenu and the plus picker's Blocks rows read it, in this order,
/// so they cannot drift. Each surface may add only the rows `surfaceExtras` names, after the catalog.
public enum NoteComponent: String, CaseIterable, Sendable, Identifiable {
    case bodyText, heading1, heading2, heading3
    case bulletedList, numberedList, checklist
    case quote, callout, codeBlock, table, divider
    case link, noteLink, imageOrPDF
    case date, todaysDate, currentTime

    public var id: String { rawValue }

    /// Whether the component is a block of its own or text at the caret.
    public enum Kind: Sendable {
        case block, inline
    }

    /// The choice a component needs before it is written (design D2).
    public enum Chooser: Sendable, Equatable {
        case tableSize, calloutType, codeLanguage, link, noteLink, file, date
    }

    /// A surface that lists the catalog, for `surfaceExtras` and the menus' item identifiers.
    public enum Surface: Sendable, CaseIterable {
        case slash, insertMenu, blockPlus, contextMenu, plusPicker
    }

    /// A row a surface adds after the catalog.
    public enum Extra: String, Sendable {
        /// Edit › Insert… moved to the Insert menu.
        case noteMeetingOrDictation
        case insertTemplate
    }

    /// The rows each surface adds after the catalog, in order (design D2).
    public static func surfaceExtras(_ surface: Surface) -> [Extra] {
        switch surface {
        case .slash: [.insertTemplate]
        case .insertMenu: [.noteMeetingOrDictation, .insertTemplate]
        case .blockPlus, .contextMenu, .plusPicker: []
        }
    }

    /// The catalog's groups, which menus separate.
    public static let groups: [[NoteComponent]] = [
        [.bodyText, .heading1, .heading2, .heading3],
        [.bulletedList, .numberedList, .checklist],
        [.quote, .callout, .codeBlock, .table, .divider],
        [.link, .noteLink, .imageOrPDF],
        [.date, .todaysDate, .currentTime],
    ]

    /// The row's title in "/" (and the plus picker); links, files and dates carry their ellipsis everywhere.
    public var title: String {
        switch self {
        case .bodyText: "Body Text"
        case .heading1: "Heading 1"
        case .heading2: "Heading 2"
        case .heading3: "Heading 3"
        case .bulletedList: "Bulleted List"
        case .numberedList: "Numbered List"
        case .checklist: "Checklist"
        case .quote: "Quote"
        case .callout: "Callout"
        case .codeBlock: "Code Block"
        case .table: "Table"
        case .divider: "Divider"
        case .link: "Link\u{2026}"
        case .noteLink: "Note Link\u{2026}"
        case .imageOrPDF: "Image or PDF\u{2026}"
        case .date: "Date\u{2026}"
        case .todaysDate: "Today's Date"
        case .currentTime: "Current Time"
        }
    }

    /// The title in a menu, where every item that opens a chooser ends in an ellipsis ("Table…").
    public var menuTitle: String {
        chooser != nil && !title.hasSuffix("\u{2026}") ? title + "\u{2026}" : title
    }

    /// The title without its ellipsis, for Undo and VoiceOver ("Table inserted").
    public var plainTitle: String {
        title.hasSuffix("\u{2026}") ? String(title.dropLast()) : title
    }

    public var symbol: String {
        switch self {
        case .bodyText: "text.alignleft"
        case .heading1: "textformat.size.larger"
        case .heading2: "textformat.size"
        case .heading3: "textformat.size.smaller"
        case .bulletedList: "list.bullet"
        case .numberedList: "list.number"
        case .checklist: "checklist"
        case .quote: "text.quote"
        case .callout: "info.circle"
        case .codeBlock: "chevron.left.forwardslash.chevron.right"
        case .table: "tablecells"
        case .divider: "minus"
        case .link: "link"
        case .noteLink: "note.text"
        case .imageOrPDF: "photo"
        case .date: "calendar"
        case .todaysDate: "calendar.badge.clock"
        case .currentTime: "clock"
        }
    }

    public var kind: Kind {
        switch self {
        case .link, .noteLink, .date, .todaysDate, .currentTime: .inline
        default: .block
        }
    }

    public var chooser: Chooser? {
        switch self {
        case .callout: .calloutType
        case .codeBlock: .codeLanguage
        case .table: .tableSize
        case .link: .link
        case .noteLink: .noteLink
        case .imageOrPDF: .file
        case .date: .date
        default: nil
        }
    }

    /// The chord shown beside the row (design D15); the Format or Insert menu binds it.
    public var chord: KeyChord? {
        switch self {
        case .bodyText: NoteShortcuts.bodyText
        case .heading1: NoteShortcuts.heading1
        case .heading2: NoteShortcuts.heading2
        case .heading3: NoteShortcuts.heading3
        case .bulletedList: NoteShortcuts.bulletedList
        case .numberedList: NoteShortcuts.numberedList
        case .checklist: NoteShortcuts.checklist
        case .quote: NoteShortcuts.quote
        case .codeBlock: NoteShortcuts.codeBlock
        case .table: NoteShortcuts.table
        case .link: NoteShortcuts.link
        default: nil
        }
    }

    /// Help that tells two similar rows apart, wherever a surface shows help (design D2).
    public var help: String? {
        switch self {
        case .date: "Links to that day's daily note"
        case .todaysDate: "Types today's date as text"
        default: nil
        }
    }

    /// Whether the component writes link syntax, which front matter and code cannot hold (design D2).
    public var writesLink: Bool {
        switch self {
        case .link, .noteLink, .date: true
        default: false
        }
    }

    /// Whether the component may go where the caret or selection is: block components only in the body, link
    /// items not in front matter or code, plain text anywhere (design D2 "Where a block can go").
    public func isAvailable(in region: BlockEdits.Region) -> Bool {
        switch region {
        case .body: true
        case .table: kind == .inline
        case .frontMatter, .codeBlock: kind == .inline && !writesLink
        }
    }

    /// The edit a block component writes once its chooser, if any, chose.
    func blockComponent(_ choice: ComponentChoice?) -> BlockEdits.Component? {
        switch (self, choice) {
        case (.bodyText, _): .bodyText("")
        case (.heading1, _): .heading(1)
        case (.heading2, _): .heading(2)
        case (.heading3, _): .heading(3)
        case (.bulletedList, _): .bulletedList
        case (.numberedList, _): .numberedList
        case (.checklist, _): .checklist
        case (.quote, _): .quote
        case (.divider, _): .divider
        case (.callout, .callout(let type)?): .callout(type: type)
        case (.codeBlock, .codeBlock(let language)?): .codeBlock(language: language)
        case (.table, .table(let columns, let rows)?): .table(columns: columns, rows: rows)
        case (.imageOrPDF, .embed(let name, _)?): .embed("![[\(name)]]")
        default: nil
        }
    }

    /// The text an inline component writes once its chooser, if any, chose.
    func inlineText(_ choice: ComponentChoice?, now: Date) -> String? {
        switch (self, choice) {
        case (.todaysDate, _):
            MomentFormat.format(
                "YYYY-MM-DD", date: now, calendar: .current, locale: Locale(identifier: "en_US_POSIX"))
        case (.currentTime, _):
            MomentFormat.clockTime(date: now, calendar: .current, locale: .autoupdatingCurrent)
        case (.link, .text(let text)?), (.noteLink, .text(let text)?), (.date, .text(let text)?): text
        default: nil
        }
    }

    // MARK: Menus

    /// The menu item identifier of a component row on any surface, which `everySurfaceListsTheCatalog` reads.
    public var itemIdentifier: NSUserInterfaceItemIdentifier {
        NSUserInterfaceItemIdentifier("note.component." + rawValue)
    }

    /// The menu item identifier of a surface's extra row.
    public static func itemIdentifier(_ extra: Extra) -> NSUserInterfaceItemIdentifier {
        NSUserInterfaceItemIdentifier("note.extra." + extra.rawValue)
    }

    /// The catalog as menu items in groups, each sending `insertNoteComponent(_:)` with `placement` to `target`
    /// (nil for the responder chain). The Insert menu, the block "+" and the context menu's Insert submenu all
    /// build their items here. `bindsChords` sets the Insert menu's own key equivalents (Table… only; the block
    /// kinds' chords belong to Format, design D15).
    public static func menuItems(
        placement: ComponentPlacement, target: AnyObject?, bindsChords: Bool = false
    ) -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        for group in groups {
            if !items.isEmpty { items.append(.separator()) }
            for component in group {
                let item = NSMenuItem(
                    title: component.menuTitle, action: #selector(HaloTextView.insertNoteComponent(_:)),
                    keyEquivalent: "")
                item.target = target
                item.identifier = component.itemIdentifier
                item.representedObject = NoteComponentRequest(component: component, placement: placement)
                item.image = NSImage(systemSymbolName: component.symbol, accessibilityDescription: nil)
                item.toolTip = component.help
                if bindsChords, component == .table, let chord = component.chord {
                    item.keyEquivalent = chord.key
                    item.keyEquivalentModifierMask = chord.modifiers.eventFlags
                }
                items.append(item)
            }
        }
        return items
    }

    // MARK: VoiceOver

    /// The default of `HaloTextView.announce`: a medium-priority announcement, as `LanguageModelsAnnouncer` posts.
    @MainActor public static func postAnnouncement(_ text: String) {
        NSAccessibility.post(
            element: NSApplication.shared, notification: .announcementRequested,
            userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }
}

/// Where a component goes (design D2): at the caret (the Insert menu, the context menu, the plus picker), after the
/// block the "+" stands beside, or in place of a `/query`.
public enum ComponentPlacement: Sendable, Equatable {
    case atCaret
    case after(block: NSRange)
    case replacing(query: NSRange)
}

/// What a chooser chose.
public enum ComponentChoice: Sendable, Equatable {
    case table(columns: Int, rows: Int)
    case callout(type: String)
    case codeBlock(language: String)
    /// Text an inline chooser wrote: a link, a note link or a daily note link.
    case text(String)
    /// A stored file's embed name, and whether it is a PDF (for VoiceOver).
    case embed(name: String, isPDF: Bool)
}

/// A menu item's request: which component, and where it goes.
public final class NoteComponentRequest: NSObject {
    public let component: NoteComponent
    public let placement: ComponentPlacement

    public init(component: NoteComponent, placement: ComponentPlacement) {
        self.component = component
        self.placement = placement
    }
}

extension KeyChord.Modifiers {
    /// The menu item modifier mask for these modifiers.
    var eventFlags: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if contains(.control) { flags.insert(.control) }
        if contains(.option) { flags.insert(.option) }
        if contains(.shift) { flags.insert(.shift) }
        if contains(.command) { flags.insert(.command) }
        return flags
    }
}

// MARK: Inserting

extension HaloTextView {
    /// A catalog menu item's action: inserts the item's component where its placement says.
    @objc public func insertNoteComponent(_ sender: Any?) {
        guard let request = (sender as? NSMenuItem)?.representedObject as? NoteComponentRequest else { return }
        insertComponent(request.component, placement: request.placement)
    }

    /// Whether a component may be inserted now from a caret surface (design D2): an editable note in source
    /// mode, with the caret's lines in a region that takes it.
    public func canInsert(_ component: NoteComponent, placement: ComponentPlacement = .atCaret) -> Bool {
        guard isEditable, readingRenderer == nil, !hasMarkedText() else { return false }
        guard case .atCaret = placement else { return true }
        return component.isAvailable(in: BlockEdits.region(in: string, selection: selectedRange()))
    }

    /// Inserts `component` (design D2): a component with a chooser opens it first and writes only when it commits,
    /// so a `/query` stays as typed until then and Escape leaves the text, the caret and Undo as they were.
    public func insertComponent(_ component: NoteComponent, placement: ComponentPlacement = .atCaret) {
        if hasMarkedText() {
            // While an input method composes, nothing is inserted: the person commits the text first (D4).
            beep()
            return
        }
        guard canInsert(component, placement: placement) else { return }
        willInteract?()
        guard let chooser = component.chooser else {
            writeComponent(component, choice: nil, placement: placement)
            return
        }
        if chooser == .file {
            // The host opens the file panel and follows the place from now on (`embedPlacement(for:)`); a
            // `/query` stays as typed with the caret after it until the embed is written.
            if case .replacing(let query) = placement {
                setSelectedRange(NSRange(location: NSMaxRange(query), length: 0))
            }
            onChooseAttachment?(placement)
            return
        }
        let before = string
        let selection = selectedRange()
        let anchor: NSRange =
            switch placement {
            case .atCaret: selection
            case .after(let block): NSRange(location: NSMaxRange(block), length: 0)
            case .replacing(let query): query
            }
        let present = presentChooser ?? { [weak self] in self?.presentDefaultChooser($0, anchor: $1, done: $2) }
        present(chooser, anchor) { [weak self] choice in
            guard let self else { return }
            // A change to the note while the chooser was open cancels it.
            guard let choice, self.string == before else {
                if self.string == before {
                    if case .replacing(let query) = placement {
                        self.setSelectedRange(NSRange(location: NSMaxRange(query), length: 0))
                    } else {
                        self.setSelectedRange(selection)
                    }
                }
                return
            }
            self.setSelectedRange(selection)
            self.writeComponent(component, choice: choice, placement: placement)
        }
    }

    /// Writes a component with its choice as one Undo named for it, scrolls a block's caret into view and
    /// announces it (design D2).
    @discardableResult
    public func writeComponent(
        _ component: NoteComponent, choice: ComponentChoice?, placement: ComponentPlacement
    ) -> Bool {
        let text = string
        let actionName = "Insert " + component.plainTitle
        if let block = component.blockComponent(choice) {
            let edit: BlockEdits.Edit =
                switch placement {
                case .atCaret: BlockEdits.insert(block, in: text, selection: selectedRange())
                case .after(let range): BlockEdits.insert(block, in: text, selection: Self.lastLine(of: range))
                case .replacing(let query): BlockEdits.insert(block, in: text, replacingQuery: query)
                }
            guard replace(edit.replacements, selecting: edit.selection, actionName: actionName) else { return false }
            scrollRangeToVisible(edit.selection)
            if case .embed(_, let isPDF) = choice {
                announce(isPDF ? "PDF inserted" : "Image inserted")
            } else {
                announce(component.plainTitle + " inserted")
            }
            return true
        }
        guard var inline = component.inlineText(choice, now: componentNow()) else { return false }
        let range: NSRange
        switch placement {
        case .replacing(let query):
            range = query
        case .atCaret:
            range = selectedRange()
        case .after(let block):
            let caret = selectedRange()
            let besideCaret = NSLocationInRange(caret.location, block) || caret.location == NSMaxRange(block)
            let region = BlockEdits.region(in: text, selection: caret)
            guard besideCaret, region == .body || region == .table else {
                // Away from the caret, or beside front matter or code: a body line of its own after the block.
                let edit = BlockEdits.insert(.bodyText(inline), in: text, selection: Self.lastLine(of: block))
                return replace(edit.replacements, selecting: edit.selection, actionName: actionName)
            }
            range = caret
        }
        if BlockEdits.region(in: text, selection: range) == .table { inline = BlockEdits.escapingPipes(inline) }
        // A link around selected words inserts only its brackets, so the words keep their provenance.
        return rewrite(range, as: inline, actionName: actionName)
    }

    /// A bare caret on the last line of `block`, for the caret rule from the "+" (design D2).
    static func lastLine(of block: NSRange) -> NSRange {
        NSRange(location: max(block.location, NSMaxRange(block) - 1), length: 0)
    }

    func componentNow() -> Date {
        completion?.now() ?? Date()
    }
}

/// HaloNotes' `Link`, named where SwiftUI's `Link` is also in scope.
public typealias NoteLink = Link
