import Foundation

/// A key chord as an `NSMenuItem` stores it: the key equivalent (lower case for letters) and the modifiers.
public struct KeyChord: Hashable, Sendable, CustomStringConvertible {
    public struct Modifiers: OptionSet, Hashable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }

        public static let control = Modifiers(rawValue: 1 << 0)
        public static let option = Modifiers(rawValue: 1 << 1)
        public static let shift = Modifiers(rawValue: 1 << 2)
        public static let command = Modifiers(rawValue: 1 << 3)
    }

    /// AppKit's key equivalents for the keys that are not characters.
    public static let deleteKey = "\u{8}"
    public static let upArrow = "\u{F700}"
    public static let downArrow = "\u{F701}"
    public static let leftArrow = "\u{F702}"
    public static let rightArrow = "\u{F703}"
    public static let returnKey = "\r"
    public static let escape = "\u{1B}"
    public static let space = " "
    public static let tab = "\t"

    public let key: String
    public let modifiers: Modifiers

    public init(_ key: String, _ modifiers: Modifiers) {
        self.key = key
        self.modifiers = modifiers
    }

    /// As menus draw it: "⌘1", "⌥⌘1", "⇧⌘F", "⌃⌘G", "⌘⌫".
    public var display: String {
        var text = ""
        if modifiers.contains(.control) { text += "⌃" }
        if modifiers.contains(.option) { text += "⌥" }
        if modifiers.contains(.shift) { text += "⇧" }
        if modifiers.contains(.command) { text += "⌘" }
        let names: [String: String] = [
            Self.deleteKey: "⌫", Self.upArrow: "↑", Self.downArrow: "↓", Self.leftArrow: "←", Self.rightArrow: "→",
            Self.returnKey: "↩", Self.escape: "⎋", Self.space: "Space", Self.tab: "⇥",
        ]
        return text + (names[key] ?? key.uppercased())
    }

    public var description: String { display }
}

/// One row of the shortcut table (design.md D14).
public struct ShortcutEntry: Equatable, Sendable {
    public enum Status: Sendable, Equatable {
        /// This build binds it in a menu or a view.
        case bound
        /// A planned change owns it.
        case reserved
        /// AppKit or macOS owns it (the standard menu items).
        case system
        /// A Halo global hotkey default, which takes the chord before any menu item sees it.
        case global
    }

    public enum Scope: Sendable, Equatable {
        /// A menu key equivalent; the collision test walks the menu for these.
        case menu
        /// Handled inside a view (rows, the calendar grid, the overlay); never a menu item.
        case view
    }

    public let chord: KeyChord
    public let meaning: String
    public let owner: String
    public let status: Status
    public let scope: Scope
}

/// Every in-app chord and every Halo global hotkey default, with status and owner (D14). One table drives the
/// menus, the palette hints, the collision test and the dictation recorder's refusal.
public enum LibraryShortcuts {
    static let owner = "add-library-views"
    static let calendarOwner = "add-calendar-views"
    static let calendarEditing = "add-calendar-editing"

    public static let commandPalette = KeyChord("k", .command)
    public static let searchLibrary = KeyChord("f", [.shift, .command])
    public static let goToDate = KeyChord("t", [.shift, .command])
    public static let refreshCalendars = KeyChord("r", .command)
    public static let back = KeyChord("[", .command)
    public static let askAboutThis = KeyChord("j", .command)
    public static let copyAnswer = KeyChord("c", [.shift, .command])
    public static let newAskChat = KeyChord("n", [.option, .command])
    /// Ask › Attach Files… and Stop Reply, in the main window; Quick Ask handles the same chords in its panel.
    public static let attachAskFiles = KeyChord("a", [.shift, .command])
    public static let stopAskReply = KeyChord(".", .command)
    public static let openQuickly = KeyChord("o", .command)
    public static let moveToTrash = KeyChord(KeyChord.deleteKey, .command)
    public static let deleteChatImmediately = KeyChord(KeyChord.deleteKey, [.option, .command])
    /// Delete Immediately for a dictation or note (add-trash-everywhere D5). The same chord as a chat's.
    public static let deleteImmediately = deleteChatImmediately
    public static let copy = KeyChord("c", .command)
    public static let settings = KeyChord(",", .command)
    /// Help › Keyboard Shortcuts (add-onboarding-shortcuts D12).
    public static let keyboardShortcuts = KeyChord("/", .command)
    /// Edit › Correct Dictation… (add-personalization D11). Halo's Edit menu has no Find submenu, so macOS's Use
    /// Selection for Find does not hold the chord here.
    public static let correctDictation = KeyChord("e", .command)
    public static let calendarGetInfo = KeyChord("i", .command)
    public static let previousPeriod = KeyChord(KeyChord.leftArrow, .command)
    public static let nextPeriod = KeyChord(KeyChord.rightArrow, .command)
    /// ⌃⌘, beside the ⌃⌘ digits that choose a view: ⌥⌘← and ⌥⌘→ are the transcript player's skips (add-transcript-player D13).
    public static let previousDay = KeyChord(KeyChord.leftArrow, [.control, .command])
    public static let nextDay = KeyChord(KeyChord.rightArrow, [.control, .command])
    public static let zoomIn = KeyChord("+", .command)
    /// The unshifted key under "+", so Command-= zooms in on a US layout as it does in Calendar.
    public static let zoomInUnshifted = KeyChord("=", .command)
    public static let zoomOut = KeyChord("-", .command)

    /// Control-Command-1 to Control-Command-4: Day, Week, Month and Year while Calendar shows (D20).
    public static func calendarView(index: Int) -> KeyChord { KeyChord(String(index), [.control, .command]) }

    /// D, W, M and Y in the calendar view (D20).
    public static let calendarViewKeys = ["d", "w", "m", "y"]

    /// The Controls menu (add-transcript-player D13). The skips take Option-Command because Command-arrows are
    /// add-time-views'. Play or Pause has no menu chord: Space stays with the views (the list, the reading text and
    /// the focused contour), because a bare Space key equivalent would take the key from a focused button and the
    /// view-scope Space is reserved for Quick Look.
    public static let skipBack = KeyChord(KeyChord.leftArrow, [.option, .command])
    public static let skipForward = KeyChord(KeyChord.rightArrow, [.option, .command])
    public static let slower = KeyChord("[", [])
    public static let faster = KeyChord("]", [])

    /// Command-1 to Command-9.
    public static func section(digit: Int) -> KeyChord { KeyChord(String(digit), .command) }

    /// Option-Command-1 to Option-Command-5.
    public static func viewMode(_ mode: LibraryViewMode) -> KeyChord {
        KeyChord(String(mode.menuDigit), [.option, .command])
    }

    /// The table for a build with `registry`. Digits and note commands are bound only when their section shows.
    public static func table(registry: LibrarySectionRegistry) -> [ShortcutEntry] {
        var rows: [ShortcutEntry] = []
        func add(
            _ chord: KeyChord, _ meaning: String, _ owner: String, _ status: ShortcutEntry.Status,
            _ scope: ShortcutEntry.Scope = .menu
        ) {
            rows.append(ShortcutEntry(chord: chord, meaning: meaning, owner: owner, status: status, scope: scope))
        }

        for digit in 1...9 {
            if let section = registry.section(forDigit: digit) {
                add(Self.section(digit: digit), section.title, owner, .bound)
            } else {
                add(Self.section(digit: digit), "Sidebar sections", owner, .reserved)
            }
        }
        for mode in LibraryViewMode.allCases {
            switch mode {
            case .timeline, .list: add(Self.viewMode(mode), "View as \(mode.title)", owner, .bound)
            case .calendar:
                // Home's Calendar mode retired; the digit stays taken so it is not reused by accident.
                add(Self.viewMode(mode), "View as Calendar, retired by add-calendar-views", calendarOwner, .reserved)
            case .board: add(Self.viewMode(mode), "View as Board", "add-meeting-notes", .reserved)
            case .graph: add(Self.viewMode(mode), "View as Graph", "add-graph-view", .reserved)
            }
        }
        add(searchLibrary, "Search Library", owner, .bound)
        if registry.visibleSections.contains(.calendar) {
            add(goToDate, "Go to Date", calendarOwner, .bound)
            add(refreshCalendars, "Refresh Calendars", calendarOwner, .bound)
            add(calendarGetInfo, "Get Info", calendarOwner, .bound)
            for (index, name) in ["Day", "Week", "Month", "Year"].enumerated() {
                add(calendarView(index: index + 1), name, calendarOwner, .bound)
            }
            add(previousPeriod, "Previous Period", calendarOwner, .bound)
            add(nextPeriod, "Next Period", calendarOwner, .bound)
            add(previousDay, "Previous Day", calendarOwner, .bound)
            add(nextDay, "Next Day", calendarOwner, .bound)
            add(zoomIn, "Zoom In", calendarOwner, .bound)
            add(zoomInUnshifted, "Zoom In", calendarOwner, .bound)
            add(zoomOut, "Zoom Out", calendarOwner, .bound)
            add(KeyChord("t", []), "Go to Today", calendarOwner, .bound, .view)
            for (key, name) in zip(calendarViewKeys, ["Day", "Week", "Month", "Year"]) {
                add(KeyChord(key, []), "\(name) View", calendarOwner, .bound, .view)
            }
            // Calendar's write chords, kept free for the change that edits events (D20). New Event takes
            // Shift-Option-Command-N because Ask's New Chat binds Option-Command-N.
            add(KeyChord("n", [.shift, .option, .command]), "New Event", calendarEditing, .reserved)
            add(KeyChord("d", .command), "Duplicate Event", calendarEditing, .reserved)
            for (arrow, name) in [
                (KeyChord.upArrow, "Earlier"), (KeyChord.downArrow, "Later"), (KeyChord.leftArrow, "a Day Back"),
                (KeyChord.rightArrow, "a Day On"),
            ] {
                add(KeyChord(arrow, [.control, .option]), "Move Event \(name)", calendarEditing, .reserved)
            }
            add(
                KeyChord(KeyChord.deleteKey, []),
                registry.showsNoteActions ? "Delete Event, or " + LiveEditingKeys.backspace : "Delete Event",
                calendarEditing, .reserved, .view)
        }
        add(commandPalette, "Command Palette", owner, .bound)
        add(back, "Back", owner, .bound)
        add(copy, "Copy", owner, .bound)
        add(correctDictation, "Correct Dictation", "add-personalization", .bound)
        add(skipBack, "Skip Back 5 Seconds", "add-transcript-player", .bound)
        add(skipForward, "Skip Forward 5 Seconds", "add-transcript-player", .bound)
        add(slower, "Slower", "add-transcript-player", .bound)
        add(faster, "Faster", "add-transcript-player", .bound)
        let notes: ShortcutEntry.Status = registry.showsNoteActions ? .bound : .reserved
        add(openQuickly, "Open Quickly", owner, notes)
        add(moveToTrash, "Move to Trash", owner, registry.showsMoveToTrash ? .bound : .reserved)
        add(keyboardShortcuts, "Keyboard Shortcuts", "add-onboarding-shortcuts", .bound)

        // add-agent and add-graph-ask-link extend Ask About This to items and selections.
        let askOwner = "add-ask"
        let ask: ShortcutEntry.Status = registry.shipped.contains(.ask) ? .bound : .reserved
        add(askAboutThis, "Ask About This", askOwner, ask)
        add(newAskChat, "New Chat", askOwner, ask)
        add(deleteImmediately, "Delete Immediately", owner, registry.showsMoveToTrash ? .bound : .reserved)
        add(KeyChord("m", [.shift, .command]), "Choose Model", askOwner, .reserved)
        add(attachAskFiles, "Attach Files", askOwner, ask)
        add(stopAskReply, "Stop Reply", askOwner, ask)
        add(copyAnswer, "Copy Answer", askOwner, ask)
        // ⌘↩ follows a link in a note (add-notes-editor D5); the table lists each chord once (add-notes-live-editing
        // D15).
        add(
            KeyChord(KeyChord.returnKey, .command),
            registry.showsNoteActions ? "Send Now, or follow a link in a note" : "Send Now", askOwner, .reserved)
        add(KeyChord(KeyChord.downArrow, .command), "Jump to Latest", askOwner, ask, .view)

        // The note editor's menu items (add-notes-editor D11, D14, D16, D18). Edit › Find's items send the text
        // view's find bar actions: a list's ⌘F, with no text view to answer, still focuses the toolbar search (D14).
        let editor = "add-notes-editor"
        add(NoteShortcuts.newNote, "New Note", editor, notes)
        add(NoteShortcuts.today, "Today", editor, notes)
        add(NoteShortcuts.saveVersion, "Save Version", editor, notes)
        add(NoteShortcuts.matchStyle, "Paste and Match Style", editor, notes)
        add(NoteShortcuts.find, "Find", editor, notes)
        add(NoteShortcuts.findAndReplace, "Find and Replace", editor, notes)
        add(NoteShortcuts.findNext, "Find Next", editor, notes)
        add(NoteShortcuts.findPrevious, "Find Previous", editor, notes)
        add(NoteShortcuts.bold, "Bold", editor, notes)
        add(NoteShortcuts.strikethrough, "Strikethrough", editor, notes)
        add(NoteShortcuts.highlight, "Highlight", editor, notes)
        add(NoteShortcuts.readingView, "Reading View", editor, notes)
        add(NoteShortcuts.inspector, "Show Inspector", editor, notes)
        add(NoteShortcuts.actualSize, "Actual Size", editor, notes)
        // Calendar binds ⌘I as Get Info and ⌘+ ⌘− as Zoom, one row each (noChordAppearsTwice). Without Calendar
        // the editor owns them. The text view answers the keys when Calendar's items are disabled (D5).
        if !registry.visibleSections.contains(.calendar) {
            add(NoteShortcuts.italic, "Italic", editor, notes)
            add(NoteShortcuts.bigger, "Bigger, or Zoom In in time views", editor, notes)
            add(NoteShortcuts.smaller, "Smaller, or Zoom Out in time views", editor, notes)
        }
        for digit in 1...4 {
            add(KeyChord(String(digit), [.control, .option]), "Inspector tab \(digit)", editor, notes, .view)
        }
        // Insert and Format without Markdown (add-notes-live-editing D15). The lists, Quote and Table follow Apple
        // Notes; ⌃⌥⌘ holds VoiceOver's modifiers, so the sheet says to use the menu while VoiceOver runs.
        let live = LiveEditingKeys.owner
        add(NoteShortcuts.bodyText, "Body Text", live, notes)
        add(NoteShortcuts.heading1, "Heading 1", live, notes)
        add(NoteShortcuts.heading2, "Heading 2", live, notes)
        add(NoteShortcuts.heading3, "Heading 3", live, notes)
        add(NoteShortcuts.bulletedList, "Bulleted List", live, notes)
        add(NoteShortcuts.numberedList, "Numbered List", live, notes)
        add(NoteShortcuts.checklist, "Checklist", live, notes)
        add(NoteShortcuts.quote, "Quote", live, notes)
        add(NoteShortcuts.codeBlock, "Code Block", live, notes)
        add(NoteShortcuts.table, "Table", live, notes)
        if registry.showsNoteActions {
            add(KeyChord(KeyChord.tab, []), "Indent a list item or next table cell", live, .bound, .view)
            add(KeyChord(KeyChord.tab, .shift), "Outdent a list item or previous table cell", live, .bound, .view)
            if !registry.visibleSections.contains(.calendar) {
                add(KeyChord(KeyChord.deleteKey, []), LiveEditingKeys.backspace.capitalizedFirst, live, .bound, .view)
            }
        }

        // The standard items the main menu already has.
        add(KeyChord("s", [.control, .command]), "Show Sidebar", "macOS", .system)
        add(KeyChord("f", [.control, .command]), "Enter Full Screen", "macOS", .system)
        add(settings, "Settings", "macOS", .system)
        add(KeyChord("q", .command), "Quit Halo", "macOS", .system)
        add(KeyChord("h", .command), "Hide Halo", "macOS", .system)
        add(KeyChord("h", [.option, .command]), "Hide Others", "macOS", .system)
        add(KeyChord("w", .command), "Close", "macOS", .system)
        add(KeyChord("m", .command), "Minimize", "macOS", .system)
        add(KeyChord("z", .command), "Undo", "macOS", .system)
        add(KeyChord("z", [.shift, .command]), "Redo", "macOS", .system)
        add(KeyChord("x", .command), "Cut", "macOS", .system)
        add(KeyChord("v", .command), "Paste", "macOS", .system)
        add(KeyChord("a", .command), "Select All", "macOS", .system)

        // Halo's global hotkey defaults (HaloPlatform `DictationShortcuts.defaultChords` for add-dictation and
        // improve-notch-island).
        add(KeyChord(KeyChord.space, [.control, .shift]), "Pause or Resume Dictation", "add-dictation", .global)
        add(KeyChord("v", [.control, .command]), "Paste Last Transcript", "add-dictation", .global)
        add(KeyChord("c", [.control, .command]), "Copy Last Transcript", "add-dictation", .global)
        add(KeyChord("r", [.option, .command]), "Start or Stop Recording", "add-meeting-capture", .global)
        add(KeyChord("k", [.control, .command]), "Quick Ask", askOwner, .global)
        add(KeyChord("n", [.control, .shift, .command]), "Show Halo Controls", "improve-notch-island", .global)
        add(KeyChord("h", [.control, .shift, .command]), "Hide While Presenting", "improve-notch-island", .global)

        // Reserved by planned changes (synthesis 5.5).
        // Calendar binds the period chords (D20). Without it they stay add-time-views'. ⌘+ and ⌘− are the note
        // editor's until Calendar binds them as Zoom. Go to Date is Shift-Command-T, so Control-Command-G is not
        // reserved. New Note, Today, Find, Save Version and Show Inspector are added above with the note chords.
        if !registry.visibleSections.contains(.calendar) {
            add(previousPeriod, "Previous Period", "add-time-views", .reserved)
            add(nextPeriod, "Next Period", "add-time-views", .reserved)
        }
        add(KeyChord("t", [.control, .command]), "Show Timeline Strip", "add-time-views", .reserved)
        add(KeyChord("n", [.shift, .command]), "New Meeting Note", "add-meeting-capture", .reserved)
        add(KeyChord("p", [.option, .command]), "Pause or Resume Recording", "add-meeting-capture", .reserved)
        add(KeyChord("b", [.option, .command]), "Bookmark Moment", "add-meeting-capture", .reserved)
        add(KeyChord("1", .control), "Notes Tab", "add-meeting-notes", .reserved)
        add(KeyChord("2", .control), "Summary Tab", "add-meeting-notes", .reserved)
        add(KeyChord("3", .control), "Transcript Tab", "add-meeting-notes", .reserved)
        add(KeyChord(KeyChord.returnKey, [.shift, .command]), "Summarize Again", "add-meeting-notes", .bound, .view)

        // Keys handled inside views, never menu items.
        add(KeyChord(KeyChord.upArrow, []), "Previous Row", owner, .bound, .view)
        add(KeyChord(KeyChord.downArrow, []), "Next Row", owner, .bound, .view)
        add(KeyChord(KeyChord.leftArrow, []), "Previous Day", owner, .bound, .view)
        add(KeyChord(KeyChord.rightArrow, []), "Next Day", owner, .bound, .view)
        let inNotes = registry.showsNoteActions
        add(
            KeyChord(KeyChord.returnKey, []), inNotes ? "Open, or a new list item or table row in a note" : "Open",
            owner, .bound, .view)
        add(
            KeyChord(KeyChord.escape, []), inNotes ? "Close the Palette, or leave a table cell" : "Close the Palette",
            owner, .bound, .view)
        add(
            KeyChord(KeyChord.space, []), inNotes ? "Quick Look, or check a selected checkbox in a note" : "Quick Look",
            owner, .reserved, .view)
        return rows
    }

    /// Whether a chord holds both Control and Option, VoiceOver's modifiers (add-notes-live-editing D15).
    public static func isVoiceOverChord(_ chord: KeyChord) -> Bool {
        chord.modifiers.contains(.control) && chord.modifiers.contains(.option)
    }

    /// The menu chords Halo binds or reserves, with their meanings, for the dictation recorder's refusal (D14).
    public static func inAppChords(registry: LibrarySectionRegistry) -> [KeyChord: String] {
        var chords: [KeyChord: String] = [:]
        for row in table(registry: registry)
        where row.scope == .menu && (row.status == .bound || row.status == .reserved) {
            chords[row.chord] = row.meaning
        }
        return chords
    }
}

/// The editor keys add-notes-live-editing adds to the table (D15).
enum LiveEditingKeys {
    static let owner = "add-notes-live-editing"
    static let backspace = "end a list item or heading at its start in a note"
}

extension String {
    /// The string with its first character upper case.
    fileprivate var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

/// The note editor's chords (add-notes-editor D11, D14, D16, D18), for the menu and the shortcut table.
public enum NoteShortcuts {
    public static let newNote = KeyChord("n", .command)
    public static let today = KeyChord("t", .command)
    public static let saveVersion = KeyChord("s", [.option, .command])
    public static let matchStyle = KeyChord("v", [.option, .shift, .command])
    public static let find = KeyChord("f", .command)
    public static let findAndReplace = KeyChord("f", [.option, .command])
    public static let findNext = KeyChord("g", .command)
    public static let findPrevious = KeyChord("g", [.shift, .command])
    public static let bold = KeyChord("b", .command)
    public static let italic = KeyChord("i", .command)
    public static let strikethrough = KeyChord("x", [.shift, .command])
    public static let highlight = KeyChord("h", [.shift, .command])
    public static let readingView = KeyChord("e", [.shift, .command])
    public static let bigger = KeyChord("+", .command)
    public static let smaller = KeyChord("-", .command)
    public static let actualSize = KeyChord("0", .command)
    public static let inspector = KeyChord("i", [.option, .command])
    // add-notes-live-editing D15.
    public static let bodyText = KeyChord("0", [.control, .option, .command])
    public static let heading1 = KeyChord("1", [.control, .option, .command])
    public static let heading2 = KeyChord("2", [.control, .option, .command])
    public static let heading3 = KeyChord("3", [.control, .option, .command])
    public static let bulletedList = KeyChord("7", [.shift, .command])
    public static let numberedList = KeyChord("9", [.shift, .command])
    public static let checklist = KeyChord("l", [.shift, .command])
    public static let quote = KeyChord("'", .command)
    public static let codeBlock = KeyChord("c", [.option, .command])
    public static let table = KeyChord("t", [.option, .command])
    public static let link = KeyChord("k", .command)
}
