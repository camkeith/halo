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

    /// While Let Ask change your library is off, a waiting card can be closed but not run, and says why (D6).
    @Test func aWaitingCardCannotRunWhileChangesAreOff() {
        var waiting = card(.waiting)
        waiting.canDo = false
        #expect(waiting.actions == [.notNow] && waiting.status == "Changes are off in Settings › Ask.")
        // The switch says nothing about a change that is already there.
        var done = card(.done)
        done.canDo = false
        #expect(done.actions == [.open, .undo] && done.status == nil)
    }

    /// A change to several items is one card with the count and the names.
    @Test func severalItemsAreNamedAndCounted() {
        func names(_ names: [String], count: Int, _ state: AskChangeCard.State = .done) -> String? {
            AskChangeCard(
                id: "step", kind: .moved, sentence: "Moved notes", names: names, count: count, state: state,
                canOpen: false, canUndo: true
            ).nameList
        }
        #expect(names([], count: 1) == nil)
        #expect(names(["Harbor plan", "Groceries"], count: 2) == "Harbor plan, Groceries")
        #expect(names(["A", "B", "C", "D", "E", "F"], count: 6) == "A, B, C, D, E and 1 more")
        // Do It would change every one of them, so a card that waits hides none.
        #expect(names(["A", "B", "C", "D", "E", "F"], count: 6, .waiting) == "A, B, C, D, E, F")
        #expect(names(["A", "B", "C", "D", "E", "F"], count: 8, .waiting) == "A, B, C, D, E, F and 2 more")
        // Two of the four are gone for good and have no name.
        #expect(names(["Harbor plan", "Groceries"], count: 4) == "Harbor plan, Groceries and 2 more")
        let moved = AskChangeCard(
            id: "step", kind: .moved, sentence: "Moved 2 notes to Projects", names: ["Harbor plan", "Groceries"],
            count: 2, state: .undone, canOpen: false, canUndo: false)
        #expect(moved.accessibilityLabel == "Moved 2 notes to Projects. Harbor plan, Groceries. Undone.")
    }

    /// Every kind has a symbol that this macOS can draw.
    @Test(arguments: [
        AskChangeCard.Kind.createdNote, .addedToNote, .editedNote, .renamed, .moved, .tagged, .trashed, .actionItem,
        .person, .company, .word, .snippet,
    ])
    func everyKindHasASymbol(_ kind: AskChangeCard.Kind) {
        #expect(NSImage(systemSymbolName: kind.symbol, accessibilityDescription: nil) != nil, "\(kind.symbol)")
    }

    /// Return in the window presses no button of a waiting card: a change needs a deliberate press (task 2.5).
    @Test func returnDoesNotPressDoIt() throws {
        var performed: [AskChangeAction] = []
        let hosting = NSHostingView(
            rootView: AskChangeList(cards: [card(.waiting)], appearance: .init(reduceMotion: true)) {
                performed.append($0)
            })
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 300), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        let key = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        #expect(window.defaultButtonCell == nil)
        #expect(!window.performKeyEquivalent(with: key))
        #expect(performed.isEmpty)
        #expect(Self.labels(in: hosting).contains("Do It"))
    }

    /// After Forget the card says its words were forgotten and offers no Changes.
    @Test func aForgottenChangeShowsNoChanges() throws {
        var forgotten = card(.done, difference: [DiffLine(.added, "Secret")])
        forgotten.forgotten = true
        #expect(forgotten.accessibilityLabel == "Created Harbor plan in Projects. " + AskChangeCard.forgottenText)
        let hosting = NSHostingView(
            rootView: AskChangeList(cards: [forgotten], appearance: .init(reduceMotion: true)) { _ in })
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 300), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = hosting
        let labels = Self.labels(in: hosting)
        #expect(labels.contains(forgotten.accessibilityLabel) && !labels.contains("Changes"))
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

    /// On a `surface` panel (Quick Ask) the card is raised to `sunken`, with no edge at rest (add-ask D41); in the main
    /// window it stays `surface` on `ground`. Checked in both appearances.
    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func theCardIsRaisedByItsFillOnAPanel(_ name: NSAppearance.Name) throws {
        /// The card's fill 4 pt inside its leading edge, and its edge pixel, at mid height.
        func samples(panel: Bool) throws -> (fill: NSColor, edge: NSColor) {
            let view = AskChangeCardView(card: card(.done), appearance: .init(), perform: { _ in })
                .environment(\.askCardOnPanel, panel)
                .frame(width: 320)
                .padding(20)
                .background(HaloTokens.Color.surface.color)
            let host = NSHostingView(rootView: view)
            host.appearance = NSAppearance(named: name)
            host.setFrameSize(host.fittingSize)
            host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let scale = CGFloat(bitmap.pixelsWide) / host.bounds.width
            let y = bitmap.pixelsHigh / 2
            func color(_ x: CGFloat) throws -> NSColor {
                try #require(bitmap.colorAt(x: Int(x * scale), y: y)?.usingColorSpace(.sRGB))
            }
            return (try color(24), try color(20.25))
        }
        let dark = name == .darkAqua
        func rgb(_ color: NSColor) -> [Int] {
            [color.redComponent, color.greenComponent, color.blueComponent].map { Int(($0 * 255).rounded()) }
        }
        func value(_ token: ColorToken) -> [Int] {
            let hex = Int(dark ? token.dark : token.light)
            return [(hex >> 16) & 0xff, (hex >> 8) & 0xff, hex & 0xff]
        }
        func near(_ color: NSColor, _ token: ColorToken) -> Bool {
            zip(rgb(color), value(token)).allSatisfy { abs($0 - $1) <= 2 }
        }
        let panel = try samples(panel: true)
        #expect(near(panel.fill, HaloTokens.Color.sunken), "\(name.rawValue)")
        #expect(near(panel.edge, HaloTokens.Color.sunken), "\(name.rawValue)")
        let main = try samples(panel: false)
        #expect(near(main.fill, HaloTokens.Color.surface), "\(name.rawValue)")
        #expect(near(main.edge, HaloTokens.Color.surface), "\(name.rawValue)")
        #expect(EnvironmentValues().askCardOnPanel == false)
    }

    /// Only Increase Contrast draws an edge, `border-hc`, in every host.
    @Test func onlyIncreaseContrastDrawsAnEdge() {
        #expect(AskCardBackground.edge(appearance: AskAppearance(increaseContrast: true)) == AskAppearance.borderHC)
        #expect(AskCardBackground.edge(appearance: .init()) == nil)
    }
}
