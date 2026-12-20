import AppKit
import SwiftUI
import Testing

@testable import HaloUI

/// The card under an answer for one change that Ask made (add-agent-tools D14).
/// The tree walk sets AppKit's process-wide accessibility flags and restores them before it returns.
@Suite(.serialized) @MainActor struct AskChangeCardTests {
    private func card(
        _ state: AskChangeCard.State, canOpen: Bool = true, canUndo: Bool = true, difference: [DiffLine] = []
    ) -> AskChangeCard {
        AskChangeCard(
            id: "step", kind: .createdNote, sentence: "Created Harbor plan in Projects", difference: difference,
            state: state, canOpen: canOpen, canUndo: canUndo)
    }

    @Test func eachStateSaysWhatTheLibraryHolds() {
        let expected: [(AskChangeCard.State, String?, [AskChangeCard.Action])] = [
            (.working, "Writing…", []),
            (.done, nil, [.open, .undo]),
            (.undone, "Undone.", [.open]),
            (.undoneKeptEdits, "Undone. Your later edits are kept.", [.open]),
            (.waiting, nil, [.doIt, .notNow]),
            (.declined, "Not done.", [.open]),
            (.changedSince, "This changed since. Ask again.", [.open]),
            (.failed, nil, [.open]),
        ]
        for (state, status, actions) in expected {
            #expect(card(state).status == status, "\(state)")
            #expect(card(state).actions == actions, "\(state)")
        }
    }

    @Test func aDeletedItemOffersNeitherOpenNorUndo() {
        #expect(card(.done, canOpen: false, canUndo: false).actions == [])
        #expect(card(.done, canOpen: false).actions == [.undo])
        #expect(card(.undone, canOpen: false).actions == [])
        // Waiting cards decide by their own rule: the frozen call runs or not.
        #expect(card(.waiting, canOpen: false, canUndo: false).actions == [.doIt, .notNow])
    }

    @Test func voiceOverHearsTheSentenceStatusAndProblem() {
        #expect(card(.done).accessibilityLabel == "Created Harbor plan in Projects")
        #expect(card(.working).accessibilityLabel == "Created Harbor plan in Projects. Writing…")
        var undone = card(.undoneKeptEdits)
        undone.problem = "Couldn't undo. Try again."
        #expect(
            undone.accessibilityLabel
                == "Created Harbor plan in Projects. Undone. Your later edits are kept. Couldn't undo. Try again.")
    }

    @Test func theDifferenceFoldsAndIsCutAtTwelveRows() {
        let lines =
            (1...20).map { DiffLine(.unchanged, "Line \($0)") } + (1...14).map { DiffLine(.added, "New \($0)") }
        let folded = card(.done, difference: lines).rows(showingAll: false)
        #expect(folded.isCut && folded.rows.count == AskChangeCard.foldedRows)
        // The 17 unchanged lines before the last three fold to one row.
        if case .folded(_, let count) = folded.rows.first { #expect(count == 17) } else { Issue.record("not folded") }
        let all = card(.done, difference: lines).rows(showingAll: true)
        #expect(!all.isCut && all.rows.count == 1 + 3 + 14)
        let short = card(.done, difference: [DiffLine(.added, "Buy boxes")]).rows(showingAll: false)
        #expect(!short.isCut && short.rows.count == 1)
    }

    @Test func undoAllNeedsTwoChangesThatCanBeUndone() {
        let done = card(.done)
        #expect(!AskChangeList.offersUndoAll([done]))
        #expect(!AskChangeList.offersUndoAll([done, card(.undone)]))
        #expect(!AskChangeList.offersUndoAll([done, card(.done, canUndo: false)]))
        #expect(AskChangeList.offersUndoAll([done, card(.done)]))
    }

    /// The card is one group whose label is its sentence, and its buttons follow in the order they are drawn, which
    /// is also their Tab order.
    @Test func mountedCardIsOneGroupWithItsButtonsInOrder() {
        var performed: [AskChangeAction] = []
        let cards = [
            AskChangeCard(
                id: "a", kind: .createdNote, sentence: "Created Test plan", state: .done, canOpen: true,
                canUndo: true),
            AskChangeCard(
                id: "b", kind: .addedToNote, sentence: "Added to Harbor plan",
                difference: [DiffLine(.added, "- [ ] Buy boxes")], state: .done, canOpen: true, canUndo: true),
        ]
        let hosting = NSHostingView(
            rootView: AskChangeList(cards: cards, appearance: .init(reduceMotion: true)) { performed.append($0) })
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 400), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = hosting
        let labels = Self.labels(in: hosting)
        let expected = [
            "Created Test plan", "Open", "Undo", "Added to Harbor plan", "Changes", "Open", "Undo", "Undo All",
        ]
        #expect(labels.filter { expected.contains($0) } == expected)
        #expect(labels.contains("Halo") == false)
        #expect(performed.isEmpty)
    }

    private static func labels(in hosting: NSView) -> [String] {
        let app = NSApplication.shared
        app.setValue(true, forKey: "accessibilityEnabled")
        app.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: true))
        defer {
            app.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: false))
            app.setValue(false, forKey: "accessibilityEnabled")
        }
        hosting.frame = NSRect(x: 0, y: 0, width: 360, height: 400)
        hosting.layoutSubtreeIfNeeded()
        var found: [String] = []
        walk(hosting, depth: 0) { element in
            if let label = attribute(element, "accessibilityLabel") as? String, !label.isEmpty { found.append(label) }
        }
        return found
    }

    private static func walk(_ element: NSObject, depth: Int, visit: (NSObject) -> Void) {
        visit(element)
        guard depth < 40 else { return }
        for case let child as NSObject in attribute(element, "accessibilityChildren") as? [Any] ?? [] {
            walk(child, depth: depth + 1, visit: visit)
        }
    }

    private static func attribute(_ element: NSObject, _ name: String) -> Any? {
        let selector = NSSelectorFromString(name)
        guard element.responds(to: selector) else { return nil }
        return element.perform(selector)?.takeUnretainedValue()
    }
}
