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
            (KeyChord("g", [.control, .command]), "add-time-views"),
            (KeyChord(KeyChord.leftArrow, .command), "add-time-views"),
            (KeyChord(KeyChord.rightArrow, .command), "add-time-views"),
            // The notes editor binds ⌘+ and ⌘−; time views answer them as Zoom through the responder chain.
            (KeyChord("+", .command), "add-notes-editor"),
            (KeyChord("-", .command), "add-notes-editor"),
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
            (KeyChord(KeyChord.returnKey, [.shift, .command]), "add-meeting-notes"),
            (KeyChord("j", .command), "add-agent"),
        ]
        for (chord, owner) in expected {
            let row = dictationsOnly.first { $0.chord == chord }
            #expect(row?.status == .reserved, "\(chord)")
            #expect(row?.owner == owner, "\(chord)")
            // With Notes shipped the editor's chords are bound; the other owners' stay reserved.
            let shipped = shipping.first { $0.chord == chord }
            #expect(shipped?.status == (owner == "add-notes-editor" ? .bound : .reserved), "\(chord)")
        }
        #expect(shipping.first { $0.chord == KeyChord("g", [.control, .command]) }?.chord.display == "⌃⌘G")
    }

    @Test func globalRows() {
        let global = shipping.filter { $0.status == .global }
        #expect(
            global.map(\.chord) == [
                KeyChord(KeyChord.space, [.control, .shift]), KeyChord("v", [.control, .command]),
                KeyChord("c", [.control, .command]), KeyChord("r", [.option, .command]),
            ])
        #expect(global.map(\.owner) == ["add-dictation", "add-dictation", "add-dictation", "add-meeting-capture"])
        #expect(global.map(\.chord.display) == ["⌃⇧Space", "⌃⌘V", "⌃⌘C", "⌥⌘R"])
        #expect(global.map(\.meaning)[1] == "Paste Last Transcript")
    }

    @Test func boundSetWithoutNotes() {
        let bound = Set(dictationsOnly.filter { $0.status == .bound && $0.scope == .menu }.map(\.chord))
        let expected: [KeyChord] = [
            KeyChord("1", .command), KeyChord("2", .command), KeyChord("1", [.option, .command]),
            KeyChord("2", [.option, .command]), KeyChord("3", [.option, .command]), KeyChord("[", .command),
            KeyChord("f", [.shift, .command]), KeyChord("k", .command),
        ]
        for chord in expected { #expect(bound.contains(chord), "\(chord)") }
        #expect(!bound.contains(KeyChord("o", .command)))
        #expect(!bound.contains(KeyChord(KeyChord.deleteKey, .command)))
        #expect(!bound.contains(KeyChord("3", .command)))
        #expect(dictationsOnly.first { $0.chord == KeyChord("3", .command) }?.status == .reserved)
        #expect(dictationsOnly.first { $0.chord == KeyChord("1", .command) }?.meaning == "Home")
    }

    @Test func noteChordsBindUnderShipping() {
        let bound = Set(shipping.filter { $0.status == .bound }.map(\.chord))
        #expect(bound.contains(KeyChord("o", .command)))
        #expect(bound.contains(KeyChord(KeyChord.deleteKey, .command)))
        #expect(bound.contains(KeyChord("3", .command)))
        #expect(bound.contains(KeyChord("n", .command)))
        #expect(shipping.first { $0.chord == KeyChord("2", .command) }?.meaning == "Notes")
        #expect(shipping.first { $0.chord == KeyChord("3", .command) }?.meaning == "Dictations")
        #expect(LibraryShortcuts.moveToTrash.display == "⌘⌫")
    }

    @Test func inAppChordsAreBoundAndReservedMenuChords() {
        let chords = LibraryShortcuts.inAppChords(registry: .shipping)
        #expect(chords[KeyChord("k", .command)] == "Command Palette")
        #expect(chords[KeyChord("1", .command)] == "Home")
        #expect(chords[KeyChord("g", [.control, .command])] == "Go to Date")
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
        #expect(view == ["⌃⌥1", "⌃⌥2", "⌃⌥3", "⌃⌥4", "↑", "↓", "←", "→", "↩", "⎋", "Space"])
    }
}
