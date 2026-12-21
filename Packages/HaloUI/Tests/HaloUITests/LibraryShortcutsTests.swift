import Testing

@testable import HaloUI

@Suite struct LibraryShortcutsTests {
    private let shipping = LibraryShortcuts.table(registry: .shipping)
    private let fixture = LibraryShortcuts.table(registry: LibraryTestSupport.fixtureRegistry)
    /// The table of a build without Notes, where the note chords are reserved for add-notes-editor.
    private let dictationsOnly = LibraryShortcuts.table(registry: LibraryTestSupport.dictationsOnly)

    @Test func noChordAppearsTwice() {
        for table in [shipping, fixture, dictationsOnly] {
            var seen: Set<KeyChord> = []
            for row in table {
                #expect(!seen.contains(row.chord), "\(row.chord) is listed twice")
                seen.insert(row.chord)
            }
        }
    }

    @Test func reservedChordsHaveTheirOwners() {
        let expected: [(KeyChord, String)] = [
            (KeyChord("t", [.control, .command]), "add-time-views"),
            (KeyChord("4", [.option, .command]), "add-meeting-notes"),
            (KeyChord("5", [.option, .command]), "add-graph-view"),
            (KeyChord("i", [.option, .command]), "add-notes-editor"),
            (KeyChord("n", .command), "add-notes-editor"),
            (KeyChord("t", .command), "add-notes-editor"),
            (KeyChord("f", .command), "add-notes-editor"),
            (KeyChord("s", [.option, .command]), "add-notes-editor"),
            (KeyChord("n", [.shift, .command]), "add-meeting-capture"),
            (KeyChord("p", [.option, .command]), "add-meeting-capture"),
            (KeyChord("b", [.option, .command]), "add-meeting-capture"),
            (KeyChord("1", .control), "add-meeting-notes"),
            (KeyChord("2", .control), "add-meeting-notes"),
            (KeyChord("3", .control), "add-meeting-notes"),
        ]
        for (chord, owner) in expected {
            let row = dictationsOnly.first { $0.chord == chord }
            #expect(row?.status == .reserved, "\(chord)")
            #expect(row?.owner == owner, "\(chord)")
            // With Notes shipped the editor's chords are bound; the other owners' stay reserved.
            let shipped = shipping.first { $0.chord == chord }
            #expect(shipped?.status == (owner == "add-notes-editor" ? .bound : .reserved), "\(chord)")
        }
        // Without Calendar, the period chords stay add-time-views' and the editor reserves text size.
        // Shipping binds both: Calendar owns the period and zoom chords.
        for (chord, owner) in [
            (KeyChord(KeyChord.leftArrow, .command), "add-time-views"),
            (KeyChord(KeyChord.rightArrow, .command), "add-time-views"),
            (KeyChord("+", .command), "add-notes-editor"),
            (KeyChord("-", .command), "add-notes-editor"),
        ] {
            let row = dictationsOnly.first { $0.chord == chord }
            #expect(row?.status == .reserved, "\(chord)")
            #expect(row?.owner == owner, "\(chord)")
        }
        #expect(shipping.first { $0.chord == KeyChord("+", .command) }?.owner == "add-calendar-views")
        #expect(shipping.first { $0.chord == KeyChord("-", .command) }?.owner == "add-calendar-views")
        #expect(shipping.first { $0.chord == KeyChord(KeyChord.leftArrow, .command) }?.owner == "add-calendar-views")
        #expect(shipping.first { $0.chord == KeyChord("t", [.control, .command]) }?.chord.display == "⌃⌘T")
        // add-calendar-views D20: Go to Date is ⇧⌘T, so the ⌃⌘G reservation is gone.
        #expect(!shipping.contains { $0.chord == KeyChord("g", [.control, .command]) })
        #expect(!dictationsOnly.contains { $0.chord == KeyChord("g", [.control, .command]) })
    }

    /// add-calendar-views D20: Calendar binds the view, period, day and zoom chords; without Calendar the period
    /// and zoom chords stay add-time-views' reservations.
    @Test func calendarBindsItsViewChords() {
        let bound: [(KeyChord, String, String)] = [
            (KeyChord("1", [.control, .command]), "Day", "⌃⌘1"),
            (KeyChord("2", [.control, .command]), "Week", "⌃⌘2"),
            (KeyChord("3", [.control, .command]), "Month", "⌃⌘3"),
            (KeyChord("4", [.control, .command]), "Year", "⌃⌘4"),
            (KeyChord(KeyChord.leftArrow, .command), "Previous Period", "⌘←"),
            (KeyChord(KeyChord.rightArrow, .command), "Next Period", "⌘→"),
            (KeyChord(KeyChord.leftArrow, [.control, .command]), "Previous Day", "⌃⌘←"),
            (KeyChord(KeyChord.rightArrow, [.control, .command]), "Next Day", "⌃⌘→"),
            (KeyChord("+", .command), "Zoom In", "⌘+"),
            (KeyChord("=", .command), "Zoom In", "⌘="),
            (KeyChord("-", .command), "Zoom Out", "⌘-"),
            (KeyChord("t", [.shift, .command]), "Go to Date", "⇧⌘T"),
        ]
        for (chord, meaning, display) in bound {
            let row = shipping.first { $0.chord == chord }
            #expect(row?.status == .bound, "\(chord)")
            #expect(row?.owner == "add-calendar-views", "\(chord)")
            #expect(row?.meaning == meaning, "\(chord)")
            #expect(row?.scope == .menu, "\(chord)")
            #expect(chord.display == display)
        }
        // The write chords wait for add-calendar-editing (D20), and no row claims Control-Command-G.
        let editing = shipping.filter { $0.owner == "add-calendar-editing" }
        #expect(editing.map(\.chord.display) == ["⌥⇧⌘N", "⌘D", "⌃⌥↑", "⌃⌥↓", "⌃⌥←", "⌃⌥→", "⌫"])
        #expect(editing.allSatisfy { $0.status == .reserved })
        #expect(!shipping.contains { $0.chord == KeyChord("g", [.control, .command]) })
        let withoutCalendar = LibraryShortcuts.table(registry: LibrarySectionRegistry(shipped: [.home, .dictations]))
        let period = withoutCalendar.first { $0.chord == KeyChord(KeyChord.leftArrow, .command) }
        #expect(period?.status == .reserved && period?.owner == "add-time-views")
        // The editor reserves text size until it ships; Calendar binds those chords when it is visible.
        for chord in [KeyChord("+", .command), KeyChord("-", .command)] {
            let row = withoutCalendar.first { $0.chord == chord }
            #expect(row?.status == .reserved && row?.owner == "add-notes-editor", "\(chord)")
        }
        #expect(!withoutCalendar.contains { $0.chord == KeyChord("1", [.control, .command]) })
    }

    @Test func globalRows() {
        let global = shipping.filter { $0.status == .global }
        #expect(
            global.map(\.chord) == [
                KeyChord(KeyChord.space, [.control, .shift]), KeyChord("v", [.control, .command]),
                KeyChord("c", [.control, .command]), KeyChord("r", [.option, .command]),
                KeyChord("k", [.control, .command]), KeyChord("n", [.control, .shift, .command]),
                KeyChord("h", [.control, .shift, .command]),
            ])
        #expect(
            global.map(\.owner) == [
                "add-dictation", "add-dictation", "add-dictation", "add-meeting-capture", "add-ask",
                "improve-notch-island", "improve-notch-island",
            ])
        #expect(global.map(\.chord.display) == ["⌃⇧Space", "⌃⌘V", "⌃⌘C", "⌥⌘R", "⌃⌘K", "⌃⇧⌘N", "⌃⇧⌘H"])
        #expect(global.map(\.meaning)[1] == "Paste Last Transcript")
    }

    @Test func boundSetWithoutNotes() {
        let bound = Set(dictationsOnly.filter { $0.status == .bound && $0.scope == .menu }.map(\.chord))
        let expected: [KeyChord] = [
            KeyChord("1", .command), KeyChord("2", .command),
            KeyChord("1", [.option, .command]), KeyChord("2", [.option, .command]), KeyChord("[", .command),
            KeyChord("f", [.shift, .command]), KeyChord("k", .command),
        ]
        for chord in expected { #expect(bound.contains(chord), "\(chord)") }
        #expect(!bound.contains(KeyChord("o", .command)))
        // Move to Trash and Delete Immediately act on dictations (add-trash-everywhere D9).
        #expect(bound.contains(KeyChord(KeyChord.deleteKey, .command)))
        #expect(bound.contains(KeyChord(KeyChord.deleteKey, [.option, .command])))
        #expect(LibraryShortcuts.deleteImmediately.display == "⌥⌘⌫")
        #expect(!bound.contains(KeyChord("3", .command)))
        #expect(dictationsOnly.first { $0.chord == KeyChord("3", .command) }?.status == .reserved)
        #expect(dictationsOnly.first { $0.chord == KeyChord("1", .command) }?.meaning == "Home")
    }

    @Test func noteChordsBindUnderShipping() {
        let bound = Set(shipping.filter { $0.status == .bound }.map(\.chord))
        #expect(bound.contains(KeyChord("o", .command)))
        #expect(bound.contains(KeyChord(KeyChord.deleteKey, .command)))
        #expect(bound.contains(KeyChord("6", .command)))
        #expect(bound.contains(KeyChord("n", .command)))
        #expect(shipping.first { $0.chord == KeyChord("1", .command) }?.meaning == "Home")
        #expect(shipping.first { $0.chord == KeyChord("2", .command) }?.meaning == "Calendar")
        #expect(shipping.first { $0.chord == KeyChord("3", .command) }?.meaning == "Ask")
        #expect(shipping.first { $0.chord == KeyChord("4", .command) }?.meaning == "Notes")
        #expect(shipping.first { $0.chord == KeyChord("5", .command) }?.meaning == "Meetings")
        #expect(shipping.first { $0.chord == KeyChord("6", .command) }?.meaning == "Dictations")
        #expect(shipping.first { $0.chord == KeyChord("7", .command) }?.meaning == "People")
        #expect(shipping.first { $0.chord == KeyChord("8", .command) }?.meaning == "Graph")
        #expect(shipping.first { $0.chord == KeyChord("9", .command) }?.meaning == "Action items")
        // Home's and Meetings' Calendar mode retired; its digit stays reserved so it is not reused
        // (add-calendar-views D2).
        let retired = shipping.first { $0.chord == KeyChord("3", [.option, .command]) }
        #expect(retired?.status == .reserved)
        #expect(retired?.owner == "add-calendar-views")
        #expect(LibraryShortcuts.moveToTrash.display == "⌘⌫")
    }

    @Test func askRegistersItsChords() {
        let expected: [(KeyChord, String)] = [
            (KeyChord("j", .command), "Ask About This"),
            (KeyChord("n", [.option, .command]), "New Chat"),
            (KeyChord("m", [.shift, .command]), "Choose Model"),
            (KeyChord("a", [.shift, .command]), "Attach Files"),
            (KeyChord(".", .command), "Stop Reply"),
            (KeyChord("c", [.shift, .command]), "Copy Answer"),
            (KeyChord(KeyChord.returnKey, .command), "Send Now, or follow a link in a note"),
            (KeyChord(KeyChord.downArrow, .command), "Jump to Latest"),
        ]
        for (chord, label) in expected {
            let row = shipping.first { $0.chord == chord }
            let isWired =
                chord == LibraryShortcuts.askAboutThis || chord == LibraryShortcuts.newAskChat
                || chord == LibraryShortcuts.copyAnswer || chord == LibraryShortcuts.attachAskFiles
                || chord == LibraryShortcuts.stopAskReply || chord.key == KeyChord.downArrow
            #expect(row?.status == (isWired ? .bound : .reserved), "\(chord)")
            #expect(row?.owner == "add-ask", "\(chord)")
            #expect(row?.meaning == label, "\(chord)")
        }
    }

    /// Help › Keyboard Shortcuts (add-onboarding-shortcuts D12): one bound menu row in every build.
    @Test func keyboardShortcutsRowExistsOnce() {
        for table in [shipping, fixture] {
            let rows = table.filter { $0.chord == KeyChord("/", .command) }
            #expect(rows.count == 1)
            #expect(rows.first?.meaning == "Keyboard Shortcuts")
            #expect(rows.first?.owner == "add-onboarding-shortcuts")
            #expect(rows.first?.status == .bound)
            #expect(rows.first?.scope == .menu)
        }
        #expect(LibraryShortcuts.keyboardShortcuts == KeyChord("/", .command))
        let inApp = LibraryShortcuts.inAppChords(registry: .shipping)
        #expect(inApp[LibraryShortcuts.keyboardShortcuts] == "Keyboard Shortcuts")
    }

    @Test func noteChordsBindWithNotes() {
        let bound = Set(fixture.filter { $0.status == .bound }.map(\.chord))
        #expect(bound.contains(KeyChord("o", .command)))
        #expect(bound.contains(KeyChord(KeyChord.deleteKey, .command)))
        #expect(bound.contains(KeyChord("3", .command)))
        #expect(fixture.first { $0.chord == KeyChord("3", .command) }?.meaning == "Dictations")
        #expect(LibraryShortcuts.moveToTrash.display == "⌘⌫")
    }

    @Test func inAppChordsAreBoundAndReservedMenuChords() {
        let chords = LibraryShortcuts.inAppChords(registry: .shipping)
        #expect(chords[KeyChord("k", .command)] == "Command Palette")
        #expect(chords[KeyChord("1", .command)] == "Home")
        #expect(chords[KeyChord("t", [.shift, .command])] == "Go to Date")
        #expect(chords[KeyChord("o", .command)] == "Open Quickly")
        // Global and system chords are not in-app chords, and neither are keys handled inside views.
        #expect(chords[KeyChord("v", [.control, .command])] == nil)
        #expect(chords[KeyChord("q", .command)] == nil)
        #expect(chords[KeyChord(KeyChord.upArrow, [])] == nil)
        let menuRows = shipping.filter { $0.scope == .menu && ($0.status == .bound || $0.status == .reserved) }
        #expect(chords.count == menuRows.count)
    }

    @Test func viewRowsAreNotMenuRows() {
        let view = shipping.filter { $0.scope == .view }.map(\.chord.display)
        #expect(
            view == [
                "T", "D", "W", "M", "Y", "⌫", "⌘↓", "⌃⌥1", "⌃⌥2", "⌃⌥3", "⌃⌥4", "⇥", "⇧⇥", "⇧⌘↩", "↑", "↓", "←", "→",
                "↩", "⎋",
                "Space",
            ])
        #expect(LibraryShortcuts.inAppChords(registry: .shipping)[KeyChord("t", [])] == nil)
    }

    // MARK: add-notes-live-editing D15

    private static let liveChords: [(KeyChord, String, String)] = [
        (NoteShortcuts.bodyText, "Body Text", "⌃⌥⌘0"), (NoteShortcuts.heading1, "Heading 1", "⌃⌥⌘1"),
        (NoteShortcuts.heading2, "Heading 2", "⌃⌥⌘2"), (NoteShortcuts.heading3, "Heading 3", "⌃⌥⌘3"),
        (NoteShortcuts.bulletedList, "Bulleted List", "⇧⌘7"), (NoteShortcuts.numberedList, "Numbered List", "⇧⌘9"),
        (NoteShortcuts.checklist, "Checklist", "⇧⌘L"), (NoteShortcuts.quote, "Quote", "⌘'"),
        (NoteShortcuts.codeBlock, "Code Block", "⌥⌘C"), (NoteShortcuts.table, "Table", "⌥⌘T"),
    ]

    /// The block chords are bound menu rows of add-notes-live-editing while Notes ship, and reserved without them.
    @Test func liveEditingChordsAreBoundWithNotes() {
        for (chord, meaning, display) in Self.liveChords {
            #expect(chord.display == display)
            for table in [shipping, fixture] {
                let row = table.first { $0.chord == chord }
                #expect(row?.meaning == meaning, "\(display)")
                #expect(row?.owner == "add-notes-live-editing", "\(display)")
                #expect(row?.status == .bound, "\(display)")
                #expect(row?.scope == .menu, "\(display)")
            }
            #expect(dictationsOnly.first { $0.chord == chord }?.status == .reserved, "\(display)")
        }
    }

    /// Keys inside the editor extend the meanings of existing rows; Tab and Shift-Tab are new rows, and ⌫ extends
    /// Calendar's row when Calendar ships and is its own row otherwise.
    @Test func editorKeysExtendTheirRows() {
        func meaning(_ chord: KeyChord, in table: [ShortcutEntry]) -> String? {
            table.first { $0.chord == chord }?.meaning
        }
        let returnKey = KeyChord(KeyChord.returnKey, [])
        let space = KeyChord(KeyChord.space, [])
        let escape = KeyChord(KeyChord.escape, [])
        let tab = KeyChord(KeyChord.tab, [])
        let shiftTab = KeyChord(KeyChord.tab, .shift)
        let delete = KeyChord(KeyChord.deleteKey, [])
        let send = KeyChord(KeyChord.returnKey, .command)
        for table in [shipping, fixture] {
            #expect(meaning(returnKey, in: table) == "Open, or a new list item or table row in a note")
            #expect(meaning(space, in: table) == "Quick Look, or check a selected checkbox in a note")
            #expect(meaning(escape, in: table) == "Close the Palette, or leave a table cell")
            #expect(meaning(tab, in: table) == "Indent a list item or next table cell")
            #expect(meaning(shiftTab, in: table) == "Outdent a list item or previous table cell")
            #expect(meaning(send, in: table) == "Send Now, or follow a link in a note")
            for chord in [tab, shiftTab] {
                let row = table.first { $0.chord == chord }
                #expect(row?.owner == "add-notes-live-editing" && row?.status == .bound && row?.scope == .view)
            }
        }
        // Shipping has Calendar: ⌫ is its reserved row with the note meaning added.
        let calendarDelete = shipping.first { $0.chord == delete }
        #expect(calendarDelete?.meaning == "Delete Event, or end a list item or heading at its start in a note")
        #expect(calendarDelete?.owner == "add-calendar-editing" && calendarDelete?.status == .reserved)
        // The fixture has no Calendar: ⌫ is the editor's own bound row.
        let noteDelete = fixture.first { $0.chord == delete }
        #expect(noteDelete?.meaning == "End a list item or heading at its start in a note")
        #expect(noteDelete?.owner == "add-notes-live-editing" && noteDelete?.status == .bound)
        #expect(noteDelete?.scope == .view)
        // Without Notes nothing changes.
        #expect(meaning(returnKey, in: dictationsOnly) == "Open")
        #expect(meaning(space, in: dictationsOnly) == "Quick Look")
        #expect(meaning(escape, in: dictationsOnly) == "Close the Palette")
        #expect(meaning(send, in: dictationsOnly) == "Send Now")
        #expect(!dictationsOnly.contains { [tab, shiftTab, delete].contains($0.chord) })
        #expect(tab.display == "⇥" && shiftTab.display == "⇧⇥")
    }

    @Test func voiceOverChordsHoldControlAndOption() {
        #expect(LibraryShortcuts.isVoiceOverChord(NoteShortcuts.heading1))
        #expect(LibraryShortcuts.isVoiceOverChord(KeyChord("1", [.control, .option])))
        #expect(!LibraryShortcuts.isVoiceOverChord(KeyChord("1", [.control, .command])))
        #expect(!LibraryShortcuts.isVoiceOverChord(KeyChord("1", [.option, .command])))
    }
}
