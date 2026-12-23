import HaloCore
import Testing

@testable import HaloUI

@Suite struct ShortcutSheetTests {
    private let pause = KeyChord(KeyChord.space, [.control, .shift])
    private let paste = KeyChord("v", [.control, .command])
    private let copy = KeyChord("c", [.control, .command])
    private let table = LibraryShortcuts.table(registry: .shipping)

    private func sheet(
        key: DictationSettingsViewState.Key = .fn, behavior: DictationSettingsViewState.KeyBehavior = .hold,
        keySpace: Bool = true, toggle: KeyChord? = nil, copy: KeyChord?? = .none,
        others: [ShortcutSheet.Recorded] = []
    ) -> ShortcutSheet {
        ShortcutSheet.make(
            key: key, behavior: behavior, keySpace: keySpace, toggle: toggle, pause: pause, paste: paste,
            copy: copy ?? self.copy, others: others, windowRows: table)
    }

    private func labels(_ row: ShortcutSheet.Row?) -> [[String]] {
        row?.caps.map { $0.map(\.label) } ?? []
    }

    @Test func defaults() {
        let rows = sheet().dictation
        #expect(
            rows.map(\.id) == [
                "hold", "lock", "pauseDictation", "cancel", "pasteLastTranscript", "copyLastTranscript",
            ])
        #expect(labels(rows[0]) == [["fn"]])
        #expect(labels(rows[1]) == [["fn", "×2"], ["fn", "space"]])
        #expect(labels(rows[2]) == [["control", "shift", "space"]])
        #expect(rows[2].condition == "While hands-free")
        #expect(labels(rows[3]) == [["esc"]])
        #expect(rows[3].condition == "While dictating")
        #expect(labels(rows[4]) == [["control", "command", "V"]])
        #expect(labels(rows[5]) == [["control", "command", "C"]])
        #expect(!rows.contains { $0.id == "toggleDictation" })
        #expect(!rows.contains { $0.notSet })
    }

    @Test func keySpaceOnlyWithFn() {
        #expect(labels(sheet(key: .rightOption).dictation[1]) == [["right option", "×2"]])
        #expect(labels(sheet(keySpace: false).dictation[1]) == [["fn", "×2"]])
        #expect(labels(sheet(key: .controlOption).dictation[0]) == [["control", "option"]])
    }

    @Test func recordedToggleFollowsTheLockRow() {
        let rows = sheet(toggle: KeyChord("d", [.option, .control])).dictation
        #expect(rows[2].id == "toggleDictation")
        #expect(labels(rows[2]) == [["control", "option", "D"]])
        #expect(rows[1].id == "lock")
    }

    /// Absent unless voice commands are on and VoiceOver leaves their keys (add-voice-commands D13).
    @Test func theCommandRowNamesTheKeyAndControl() {
        func command(
            _ key: DictationSettingsViewState.Key, reserved: Bool = false, commands: Bool = true
        ) -> ShortcutSheet.Row? {
            let rows = ShortcutSheet.make(
                key: key, behavior: .hold, keySpace: true, toggle: nil, pause: pause, paste: paste, copy: copy,
                windowRows: table, reservedByVoiceOver: reserved, commands: commands
            ).dictation
            #expect(rows[1].id == "lock")
            #expect(rows.firstIndex { $0.id == "command" } ?? 2 == 2)
            return rows.first { $0.id == "command" }
        }
        #expect(labels(command(.fn)) == [["fn", "control"]])
        #expect(labels(command(.rightOption)) == [["right option", "control"]])
        #expect(labels(command(.rightCommand)) == [["right command", "control"]])
        #expect(labels(command(.controlOption)) == [["control", "option", "command"]])
        #expect(command(.fn)?.label == "Give a command")
        #expect(
            command(.fn)?.condition
                == (HaloEdition.isAppStore
                    ? "While you hold, in a note" : "While you hold, in a note or on selected text"))
        #expect(command(.controlOption, reserved: true) == nil && command(.fn, commands: false) == nil)
    }

    @Test func clearedShortcutReadsNotSet() {
        let row = sheet(copy: .some(nil)).dictation.first { $0.id == "copyLastTranscript" }
        #expect(row?.notSet == true)
        #expect(row?.caps.isEmpty == true)
    }

    /// The caps come from the menu key, already translated for the layout (Dvorak types K on the ANSI V key).
    @Test func anotherLayoutShowsTheMenuKeyCharacter() {
        let rows = ShortcutSheet.make(
            key: .fn, behavior: .hold, keySpace: true, toggle: nil, pause: pause,
            paste: KeyChord("k", [.control, .command]), copy: KeyChord("é", [.control, .command]),
            windowRows: table
        ).dictation
        #expect(labels(rows.first { $0.id == "pasteLastTranscript" }) == [["control", "command", "K"]])
        #expect(labels(rows.first { $0.id == "copyLastTranscript" }) == [["control", "command", "É"]])
    }

    @Test func tapBehaviorHasNoLockRow() {
        let rows = sheet(key: .rightCommand, behavior: .tap).dictation
        #expect(rows.count == 5)
        #expect(rows[0].label == "Tap to start and stop")
        #expect(labels(rows[0]) == [["right command"]])
        #expect(!rows.contains { $0.id == "lock" })
    }

    @Test func otherRecordedActionsFollowCopyLast() {
        let other = ShortcutSheet.Recorded(
            id: "recordMeeting", title: "Start or stop recording", chord: KeyChord("r", [.option, .command]))
        let rows = sheet(others: [other]).dictation
        #expect(rows.last?.id == "recordMeeting")
        #expect(rows.last?.label == "Start or stop recording")
        #expect(labels(rows.last) == [["option", "command", "R"]])
    }

    @Test func windowRowsAreTheBoundMenuRows() {
        let window = sheet().window
        let bound = table.filter { $0.status == .bound && $0.scope == .menu }
        var meanings: [String] = []
        for row in bound where !meanings.contains(row.meaning) { meanings.append(row.meaning) }
        #expect(window.map(\.label) == meanings)
        #expect(Set(window.map(\.id)).count == window.count, "a SwiftUI ForEach needs unique row ids")
        let zoomIn = window.first { $0.label == "Zoom In" }
        #expect(zoomIn?.caps.count == bound.filter { $0.meaning == "Zoom In" }.count)
        let search = window.first { $0.label == "Search Library" }
        #expect(labels(search) == [["shift", "command", "F"]])
        let excluded: Set = ["Paste Last Transcript", "Quit Halo"]
        #expect(!window.contains { excluded.contains($0.label) })
        // Ask ships (add-ask) after Calendar (add-calendar-views D2), so its sidebar digit is a bound window row.
        #expect(labels(window.first { $0.label == "Calendar" }) == [["command", "2"]])
        #expect(labels(window.first { $0.label == "Ask" }) == [["command", "3"]])
        // Action items is the ninth section, so Inbox has no digit and no row (add-meeting-notes D25).
        #expect(labels(window.first { $0.label == "Action items" }) == [["command", "9"]])
        #expect(!window.contains { $0.label == "Inbox" })
    }

    @Test func menuSubtitles() {
        #expect(sheet().menuSubtitle == "Hold Fn\ndouble-tap to lock")
        #expect(sheet(key: .rightCommand, behavior: .tap).menuSubtitle == "Tap Right Command\nto start and stop")
        #expect(sheet(key: .controlOption).menuSubtitle == "Hold Control and Option\ndouble-tap to lock")
    }

    /// While VoiceOver runs, a window row whose chord holds both Control and Option says to use the menu
    /// (add-notes-live-editing D15); the other rows and a sheet without VoiceOver carry no such line.
    @Test func voiceOverMarksControlOptionRows() {
        func make(_ voiceOver: Bool, rows: [ShortcutEntry]) -> ShortcutSheet {
            ShortcutSheet.make(
                key: .fn, behavior: .hold, keySpace: true, toggle: nil, pause: pause, paste: paste, copy: copy,
                windowRows: rows, voiceOverRunning: voiceOver)
        }
        let line = "VoiceOver uses this chord. Use the menu instead."
        #expect(ShortcutSheet.voiceOverChord == line)
        let running = make(true, rows: table)
        let marked = running.window.filter { $0.condition == line }.map(\.label)
        #expect(marked == ["Body Text", "Heading 1", "Heading 2", "Heading 3"])
        #expect(running.window.first { $0.label == "Bulleted List" }?.condition == nil)
        #expect(!make(false, rows: table).window.contains { $0.condition != nil })
        // A ⌃⌥ chord without Command is marked too, and an alternate keeps its row's line.
        let extra = [
            ShortcutEntry(
                chord: KeyChord("1", [.control, .option]), meaning: "Tab 1", owner: "x", status: .bound, scope: .menu),
            ShortcutEntry(
                chord: KeyChord("2", [.control, .option]), meaning: "Tab 1", owner: "x", status: .bound, scope: .menu),
        ]
        let alternates = make(true, rows: extra).window
        #expect(alternates.count == 1)
        #expect(alternates.first?.condition == line)
        #expect(alternates.first?.caps.count == 2)
    }
}
