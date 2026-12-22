import Foundation
import Testing

@testable import HaloNotes

/// Format's block items on a line with no words (slice 1 audit 6): the kind's empty block goes there, as Insert
/// writes it, and an empty quote line or callout becomes the kind. No kind is on and does nothing.
@Suite struct BlockEditsEmptyLineTests {
    static let kinds: [BlockEdits.Component] = [
        .bodyText(""), .heading(1), .heading(2), .heading(3), .bulletedList, .numberedList, .checklist, .quote,
        .callout(type: "tip"), .codeBlock(language: ""),
    ]

    /// Note with its caret, kind, and the note after it.
    static let cases: [(note: String, kind: BlockEdits.Component, after: String)] = [
        // Every place 0.0.2 wrote the marker.
        ("‸", .heading(1), "# ‸"),
        ("‸", .checklist, "- [ ] ‸"),
        ("Intro\n\n‸", .heading(1), "Intro\n\n# ‸"),
        ("Intro\n\n‸", .checklist, "Intro\n\n- [ ] ‸"),
        ("Intro\n‸\nNext", .heading(2), "Intro\n\n## ‸\n\nNext"),
        ("Intro\n‸\nNext", .checklist, "Intro\n\n- [ ] ‸\n\nNext"),
        ("- a\n‸", .heading(3), "- a\n\n### ‸"),
        ("- a\n‸", .checklist, "- a\n- [ ] ‸"),
        ("  ‸", .heading(1), "# ‸"),
        ("Intro\r\n\r\n‸", .heading(1), "Intro\r\n\r\n# ‸"),
        // The kinds 0.0.2 did not have.
        ("Intro\n\n‸", .bulletedList, "Intro\n\n- ‸"),
        ("1. a\n‸", .numberedList, "1. a\n2. ‸"),
        ("Intro\n\n‸", .quote, "Intro\n\n> ‸\n\n"),
        ("Intro\n\n‸", .callout(type: "tip"), "Intro\n\n> [!tip]\n> ‸\n\n"),
        ("‸\n\nNext", .codeBlock(language: "swift"), "```swift\n‸\n```\n\nNext"),
        ("Intro\n\n‸\n\nNext", .bodyText(""), "Intro\n\n‸\n\nNext"),
        // A line Insert would not take: the block goes after the item that holds the line.
        ("- a\n‸\n  more", .heading(1), "- a\n\n  more\n\n# ‸"),
        // An empty quote line is a quote with no words yet.
        ("> ‸", .heading(1), "# ‸"),
        ("> ‸", .quote, "‸"),
        ("> ‸", .codeBlock(language: ""), "```\n‸\n```\n\n"),
        ("> a\n> ‸", .bodyText(""), "> a\n\n‸"),
        ("> a\n> ‸\n> b", .bodyText(""), "> a\n\n‸\n\n> b"),
        ("> a\n>‸\n> b", .heading(1), "> a\n\n# ‸\n\n> b"),
        ("> a\n> ‸", .callout(type: "tip"), "> a\n\n> [!tip]\n> ‸"),
        // An empty callout, as Insert › Callout leaves it.
        ("> [!note]‸\n> ", .heading(1), "# ‸"),
        ("> [!note]‸\n> ", .checklist, "- [ ] ‸"),
        ("> [!note]‸\n> ", .bodyText(""), "‸"),
        ("> [!note]‸\n> ", .quote, "> ‸"),
        ("> [!note]\n> ‸", .bodyText(""), "> [!note]\n\n‸"),
        ("Intro\n\n> [!note]‸\n> \n\nNext", .heading(1), "Intro\n\n# ‸\n\nNext"),
        // `- ` right under words is a heading's underline until it holds a word; with the caret there it is an empty item.
        ("Intro\n- ‸", .checklist, "Intro\n- [ ] ‸"),
        ("Intro\n- ‸", .heading(1), "Intro\n# ‸"),
        ("Intro\n- ‸", .numberedList, "Intro\n1. ‸"),
        ("Intro\n- ‸", .bodyText(""), "Intro\n\n‸"),
        ("Intro\r\nmore\r\n- ‸\r\n\r\nNext", .checklist, "Intro\r\nmore\r\n- [ ] ‸\r\n\r\nNext"),
        ("Intro‸\n- ", .heading(1), "# Intro‸"),
        ("Intro\n--‸", .heading(1), "# Intro‸"),
        // The empty lines after a fence that never closes are its lines, so the whole fence changes.
        ("```\nx\n\n‸", .bodyText(""), "x\n\n‸"),
    ]

    @Test(arguments: 0..<cases.count) func anEmptyLineTakesTheKind(_ index: Int) {
        let (marked, kind, after) = Self.cases[index]
        let (note, selection) = Marked.parse(marked)
        let check = BlockEdits.TurnIntoCheck(in: note, selection: selection)
        #expect(check.refusal(for: kind) == nil, "case \(index)")
        let edit = BlockEdits.turnInto(kind, in: note, selection: selection)
        #expect(edit.map { Marked.show($0.change.text, $0.selection) } == after, "case \(index)")
        if let edit { expectOnlyChanged(note, edit.change) }
    }

    /// A caret at the end of a line stays with its words when a blank line or a fence is added after them.
    @Test func theCaretStaysWithItsWords() {
        for (marked, kind, after) in [
            ("- a\n- b‸\n- c", BlockEdits.Component.bodyText(""), "- a\n\nb‸\n\n- c"),
            ("Plans‸\n\nNext", .codeBlock(language: ""), "```\nPlans‸\n```\n\nNext"),
            ("«Plans»", .codeBlock(language: ""), "```\n«Plans»\n```"),
            ("> [!note] T‸\n> a", .bodyText(""), "T‸\n\na"),
        ] {
            let (note, selection) = Marked.parse(marked)
            let edit = BlockEdits.turnInto(kind, in: note, selection: selection)
            #expect(edit.map { Marked.show($0.change.text, $0.selection) } == after, "\(marked)")
            if let edit { expectOnlyChanged(note, edit.change) }
        }
    }

    /// Words right under the line stay a paragraph beside a new item, and code there stays code or the kind is off.
    @Test func linesBelowAnEmptyLineKeepTheirReading() {
        for (marked, kind, after) in [
            ("- a\n‸\nNext", BlockEdits.Component.bulletedList, "- a\n- ‸\n\nNext"),
            ("- a\n‸\nNext", .checklist, "- a\n- [ ] ‸\n\nNext"),
            ("1. a\n‸\nNext", .numberedList, "1. a\n2. ‸\n\nNext"),
            ("- a\n‸\n- b", .bulletedList, "- a\n- ‸\n- b"),
            ("Plans\n\n‸\n\n    code", .heading(1), "Plans\n\n# ‸\n\n    code"),
            ("```\nx\n```\n\n‸", .codeBlock(language: ""), "```\nx\n```\n\n```\n‸\n```\n\n"),
        ] {
            let (note, selection) = Marked.parse(marked)
            let edit = BlockEdits.turnInto(kind, in: note, selection: selection)
            #expect(edit.map { Marked.show($0.change.text, $0.selection) } == after, "\(kind) in \(marked)")
        }
        let note = "Plans\n\n\n\n    code"
        let check = BlockEdits.TurnIntoCheck(in: note, selection: NSRange(location: 7, length: 0))
        for kind in Self.kinds {
            #expect(check.refusal(for: kind) == (kind.isListKind ? .linesBelow : nil), "\(kind)")
        }
        // The line scan misses the list right after an HTML block, so only the reading sees that the blank line is
        // inside an item, whose raw HTML would be code at the line's start.
        let html = "<pre>\na\n</pre>\n- - item\n\n  \t<!DOCTYPE html>"
        let inItem = BlockEdits.TurnIntoCheck(in: html, selection: NSRange(location: 24, length: 0))
        #expect(inItem.refusal(for: .heading(1)) == .linesBelow)
    }

    /// A line of spaces or nothing in any note: each kind writes what Insert writes there, or says why it does not.
    @Test func everyKindActsOrSaysWhy() {
        let notes = [
            "", "\n", "Intro\n\nNext\n", "- a\n\n- b\n", "- a\n\n  more\n\n- b", "1. a\n\n   1. b\n\n2. c",
            "> a\n>\n> b\n",
            "> - a\n>\n>   b", "> [!note]\n> ", "> [!note] T\n>\n> a", "```\nx\n\ny\n```\n\n", "```\nx\n\n",
            "- a\n\n      code\n\n",
            "<div>\nx\n</div>\n\n", "<pre>\nx\n\ny\n</pre>", "| a |\n| - |\n| b |\n\n",
            "---\ntitle: x\n\ntags: y\n---\n\n",
            "    one\n\n    two", "# A\n\n\n\n# B", "- a\n\t- b\n\n\t- c\n", "[^1]: note\n\n    more\n",
        ]
        for note in notes {
            var start = 0
            for line in note.components(separatedBy: "\n") {
                let caret = NSRange(location: start + line.utf16.count, length: 0)
                start += line.utf16.count + 1
                guard line.allSatisfy({ " \t>".contains($0) }) else { continue }
                let check = BlockEdits.TurnIntoCheck(in: note, selection: caret)
                for kind in Self.kinds {
                    let edit = BlockEdits.turnInto(kind, in: note, selection: caret)
                    let why = "\(kind) at \(caret.location) in \(note.debugDescription)"
                    #expect((edit == nil) == (check.refusal(for: kind) != nil), "\(why)")
                    guard let edit else { continue }
                    expectOnlyChanged(note, edit.change)
                    // Body Text may find the line set apart already; every other kind writes something.
                    if kind != .bodyText("") { #expect(edit.change.text != note, "\(why)") }
                    let isInFence = BlockEdits.touchesFencedCode(in: note, selection: caret)
                    if !line.contains(">"), !isInFence {
                        #expect(edit == BlockEdits.insert(kind, in: note, selection: caret), "\(why)")
                    }
                }
            }
        }
    }
}
