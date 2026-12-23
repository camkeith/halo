import AppKit
import HaloCore
import SwiftUI
import Testing

@testable import HaloUI

@MainActor @Suite struct CommandPanelStateTests {
    private func state(
        _ content: CommandPanelState.Content, kind: CommandJob.Kind = .write,
        warnings: [CommandGuard.Warning] = [], isBusy: Bool = false
    ) -> CommandPanelState {
        CommandPanelState(instruction: "Make a table", kind: kind, content: content, warnings: warnings, isBusy: isBusy)
    }
    private let text = CommandPanelState.Body.blocks([.text("Done")])

    @Test func onlyAFinishedResultCanBeAccepted() {
        #expect(!state(.working(.loading, text)).canAccept)
        #expect(!state(.working(.writing, text)).canAccept)
        #expect(state(.result(text)).canAccept && state(.result(text), kind: .change).canAccept)
        #expect(!state(.result(text), isBusy: true).canAccept)
        #expect(state(.stopped(text)).canAccept)
        #expect(!state(.stopped(text), kind: .change).canAccept)
        #expect(!state(.stopped(nil)).canAccept)
        #expect(!state(.message(.unusable)).canAccept)
    }

    @Test func eachStateHasItsButtons() {
        #expect(state(.working(.writing, text)).buttons == [.stop])
        #expect(state(.result(text)).buttons == [.accept, .copy, .retry, .discard])
        #expect(state(.stopped(text), kind: .change).buttons == [.copy, .retry, .discard])
        #expect(state(.stopped(nil)).buttons == [.retry, .discard])
        #expect(state(.message(.unusable)).buttons == [.retry, .discard])
        // A withheld result can be copied and never inserted or replaced, and Return copies it.
        let withheld = state(.withheld(text))
        #expect(withheld.buttons == [.copy, .retry, .discard] && !withheld.canAccept && withheld.returnCopies)
        #expect(withheld.isPrimary(.copy) && withheld.help(.copy) == "Copy (Return)")
        #expect(state(.withheld(text), kind: .change).buttons == [.copy, .retry, .discard])
        #expect(withheld.announcement(after: nil) == CommandPanelState.withheldText)
        #expect(CommandPanelState.withheldText.contains("instruction in text you pasted"))
        #expect(state(.message(.tooMuchText)).buttons == [.discard])
        #expect(state(.message(.noModel)).buttons == [.openSettings, .discard])
        #expect(state(.message(.writeNeedsLargerModel)).buttons == [.openSettings, .discard])
        #expect(
            CommandPanelState.Message.writeNeedsLargerModel.text
                == "Nothing is selected. To change text, select it first. "
                + "Writing new text needs Qwen3.5-9B or the 4-bit Qwen4 as the main model.")
        #expect(state(.result(text)).title(.accept) == "Insert")
        #expect(state(.result(text), kind: .change).title(.accept) == "Replace")
    }

    @Test func warningsListFiveValuesAndCountTheRest() {
        let lines = CommandPanelState.lines([
            .notInSource(["1", "2", "3", "4", "5", "6", "7"]), .factsChanged(["Friday"]), .repeatsSource,
        ])
        #expect(
            lines == [
                "Check 1, 2, 3, 4, 5 and 2 more: Halo added them, and they aren't in your note.",
                "Check these changed facts: Friday", "This repeats your note. To change text, select it first.",
            ])
        #expect(
            CommandPanelState.lines([.notInSource(["$2,400", "March 3"]), .notInSource(["$1,540"])]) == [
                "Check $2,400 and March 3: Halo added them, and they aren't in your note.",
                "Check $1,540: Halo added it, and it isn't in your note.",
            ])
    }

    @Test func afterTheTextChangedReturnCopies() {
        var refused = state(.result(text))
        #expect(!refused.returnCopies && refused.isPrimary(.accept) && !refused.isPrimary(.copy))
        refused.refusal = .textChanged
        #expect(refused.buttons == [.copy, .retry, .discard] && !refused.canAccept)
        #expect(refused.returnCopies && refused.isPrimary(.copy))
        refused.refusal = .noteUnavailable
        #expect(refused.buttons.first == .accept && !refused.returnCopies)
        var stopped = state(.stopped(text))
        stopped.refusal = .textChanged
        #expect(stopped.buttons == [.copy, .retry, .discard] && stopped.returnCopies)
    }

    @Test func inAnotherAppTheChecksSayYourTextAndAMovedSelectionLeavesCopy() {
        #expect(
            CommandPanelState.lines([.notInSource(["$1,540"]), .notInSource(["Friday", "Jon Smith"])], source: .text)
                == [
                    "Check $1,540: Halo added it, and it isn't in your text.",
                    "Check Friday and Jon Smith: Halo added them, and they aren't in your text.",
                ])
        var app = CommandPanelState(
            instruction: "Make this friendlier", kind: .change, content: .result(text),
            warnings: [.notInSource(["$1,540"])], source: .text)
        #expect(app.announcement(after: nil)?.contains("isn't in your text") == true)
        app.refusal = .selectionChanged
        #expect(app.buttons == [.copy, .retry, .discard] && app.returnCopies && app.isPrimary(.copy))
        #expect(app.refusal?.text == "The selection changed. Copy the result instead.")
        app.refusal = .notPasted
        #expect(app.buttons.first == .accept && app.canAccept && !app.returnCopies)
    }

    @Test func withNothingSelectedTheChecksSayYourCommand() {
        #expect(
            CommandPanelState.lines([.notInSource(["March 4"])], source: .command)
                == ["Check March 4: Halo added it, and it isn't in your command."])
        #expect(
            CommandPanelState.lines([.notInSource(["Friday", "Jon"])], source: .command)
                == ["Check Friday and Jon: Halo added them, and they aren't in your command."])
        let draft = CommandPanelState(
            instruction: "Draft a reply accepting Tuesday", kind: .write, content: .result(text),
            warnings: [.notInSource(["March 4"])], source: .command)
        #expect(draft.title(.accept) == "Insert")
        #expect(draft.announcement(after: nil)?.contains("isn't in your command") == true)
        // The source decides the words, not the kind: a write in a note still names the note.
        #expect(
            CommandPanelState.lines([.notInSource(["March 4"])])
                == ["Check March 4: Halo added it, and it isn't in your note."])
    }

    // MARK: Drafts, questions and typing (slice 3)

    /// Give a Command…: an empty field that runs nothing by itself, and Return only once there are words.
    @Test func aTypedCommandWaitsForItsWords() {
        var typing = state(.typing)
        #expect(typing.showsField && typing.buttons == [.run, .discard] && typing.isPrimary(.run))
        #expect(typing.canRun && !typing.canAccept && !typing.returnCopies)
        for blank in ["", "  \n"] {
            typing.instruction = blank
            #expect(!typing.canRun)
        }
        #expect(typing.announcement(after: nil) == nil)
        // Only the typed command can be run by the button; a heard one is edited in its field.
        #expect(!state(.result(text)).canRun && !state(.result(text)).showsField)
        #expect(typing.title(.run) == "Run" && typing.title(.discard) == "Discard")
    }

    @Test func theTypedFieldSaysWhatTheCommandWorksOn() {
        func hint(_ kind: CommandJob.Kind, _ source: CommandPanelState.Source, writes: Bool = true) -> String {
            CommandPanelState(instruction: "", kind: kind, content: .typing, source: source, writesNewText: writes)
                .typingHint
        }
        #expect(hint(.change, .note) == "Halo changes the text you selected.")
        #expect(hint(.change, .text) == "Halo changes the text you selected.")
        #expect(hint(.write, .command) == "Nothing is selected, so Halo writes new text at the cursor.")
        #expect(
            hint(.write, .note) == "Nothing is selected, so Halo reads the note and writes new text at the cursor.")
        // A model that writes no new text is not promised to, and still changes a selection.
        for source in [CommandPanelState.Source.note, .command] {
            #expect(
                hint(.write, source, writes: false) == CommandPanelState.Message.writeNeedsLargerModel.text)
        }
        #expect(hint(.change, .text, writes: false) == "Halo changes the text you selected.")
    }

    /// A question that Quick Ask could not take stays here with Copy, and Return copies it. Nothing says Insert.
    @Test func aQuestionThatQuickAskCannotTakeCanBeCopied() {
        let kept = state(.message(.quickAskBusy))
        #expect(kept.buttons == [.copy, .retry, .discard])
        #expect(kept.returnCopies && kept.isPrimary(.copy) && !kept.canAccept)
        #expect(kept.announcement(after: nil)?.contains("Quick Ask is busy or still holds a draft") == true)
        #expect(state(.message(.needsSelection)).buttons == [.discard])
        #expect(!state(.message(.needsSelection)).returnCopies)
    }

    /// A draft whose field is not in front keeps Insert: the person can click in the field again.
    @Test func aDraftThatCannotGoInYetKeepsInsert() {
        var draft = CommandPanelState(
            instruction: "Say Friday works", kind: .write, content: .result(text), source: .command)
        draft.refusal = .fieldUnavailable
        #expect(draft.buttons == [.accept, .copy, .retry, .discard] && draft.canAccept && !draft.returnCopies)
        #expect(
            draft.announcement(after: nil)
                == "Halo can't insert the text there now. Copy the result or click in the field again.")
    }

    /// A result that looks like the model declined can still be inserted, but Return copies it (add-voice-commands
    /// build note 52).
    @Test func aDeclinedResultPutsCopyFirst() {
        var declined = state(.result(text))
        declined.warnings = [.declined, .longer]
        #expect(declined.buttons == [.copy, .accept, .retry, .discard] && declined.canAccept)
        #expect(declined.returnCopies && declined.isPrimary(.copy) && !declined.isPrimary(.accept))
        #expect(
            CommandPanelState.lines(declined.warnings).first
                == "This looks like the model declined. Check it before you insert.")
        #expect(declined.help(.copy) == "Copy (Return)" && declined.help(.accept) == "Insert")
        var change = state(.result(text), kind: .change, warnings: [.declined])
        #expect(
            CommandPanelState.lines(change.warnings, kind: change.kind)
                == ["This looks like the model declined. Check it before you replace."])
        #expect(change.help(.accept) == "Replace" && change.help(.copy) == "Copy (Return)")
        change.warnings = []
        #expect(change.help(.accept) == "Replace (Return)" && change.help(.copy) == "Copy (⌘C)")
        var stopped = state(.stopped(text))
        stopped.warnings = [.declined]
        #expect(stopped.buttons.prefix(2) == [.copy, .accept] && stopped.returnCopies)
        declined.refusal = .textChanged
        #expect(declined.buttons == [.copy, .retry, .discard] && declined.returnCopies)
        declined.warnings = [.longer]
        declined.refusal = nil
        #expect(declined.buttons.first == .accept && !declined.returnCopies && declined.isPrimary(.accept))
    }

    /// Text that may follow an instruction in the note is copied on Return, like a decline (build note 55).
    @Test func aResultThatFollowsTheNotePutsCopyFirst() {
        let led = state(.result(text), warnings: [.followsNote])
        #expect(led.buttons == [.copy, .accept, .retry, .discard] && led.returnCopies && led.isPrimary(.copy))
        #expect(led.help(.copy) == "Copy (Return)" && led.help(.accept) == "Insert")
        #expect(
            CommandPanelState.lines(led.warnings)
                == ["This may follow an instruction in text you pasted. Check it before you insert."])
        #expect(
            led.announcement(after: nil)
                == "Command result ready. This may follow an instruction in text you pasted. Check it before you insert."
        )
    }

    /// A reply without an envelope was taken whole, so Copy comes first and the line names the button (round 6, G1).
    @Test func anUnmarkedResultPutsCopyFirst() {
        let unmarked = state(.result(text), warnings: [.unmarked])
        #expect(unmarked.buttons == [.copy, .accept, .retry, .discard] && unmarked.returnCopies)
        #expect(
            CommandPanelState.lines(unmarked.warnings)
                == ["The model did not mark its text. Check where it starts and ends before you insert it."])
        #expect(
            CommandPanelState.lines([.unmarked], kind: .change)
                == ["The model did not mark its text. Check where it starts and ends before you replace it."])
    }

    @Test func voiceOverHearsEachPhaseOnceAndTheResultWithItsWarnings() {
        let empty = CommandPanelState.Body.blocks([])
        let loading = state(.working(.loading, empty))
        #expect(loading.announcement(after: nil) == "Loading the model")
        #expect(loading.announcement(after: loading) == nil)
        let writing = state(.working(.writing, empty))
        #expect(writing.announcement(after: loading) == "Writing")
        #expect(state(.working(.writing, text)).announcement(after: writing) == nil)
        #expect(
            state(.result(text), warnings: [.languageChanged]).announcement(after: writing)
                == "Command result ready. The language changed.")
        // A declined change is heard with the button it points at (U3).
        #expect(
            state(.result(text), kind: .change, warnings: [.declined]).announcement(after: nil)
                == "Command result ready. This looks like the model declined. Check it before you replace.")
        #expect(
            state(.result(text), warnings: [.declined]).announcement(after: nil)
                == "Command result ready. This looks like the model declined. Check it before you insert.")
        var refused = state(.result(text))
        refused.refusal = .textChanged
        #expect(refused.announcement(after: state(.result(text))) == "The text changed. Copy the result or try again.")
    }

    @Test func differencesAreSpoken() {
        let runs: [CommandDiff.Run] = [
            .init(kind: .unchanged, text: "We meet "), .init(kind: .removed, text: "on Friday"),
            .init(kind: .inserted, text: "today"),
        ]
        #expect(CommandPanelView.spoken(runs) == "We meet Removed: on Friday. Inserted: today.")
    }

    @Test func theClockCountsMinutesAndSeconds() {
        let start = Date(timeIntervalSince1970: 0)
        #expect(CommandPanelView.elapsed(from: start, to: start.addingTimeInterval(75.9)) == "1:15")
        #expect(CommandPanelView.elapsed(from: start, to: start.addingTimeInterval(-3)) == "0:00")
    }
}

@Suite struct CommandPanelFrameTests {
    private static let main = CGRect(x: 0, y: 0, width: 1440, height: 900)
    private static let second = CGRect(x: -1920, y: 300, width: 1920, height: 1080)

    @Test func itSitsUnderTheTextAndGrowsDown() {
        let anchor = CGRect(x: 400, y: 600, width: 200, height: 20)
        let small = CommandPanelFrame.frame(anchor: anchor, height: 120, visibleFrame: Self.main)
        let grown = CommandPanelFrame.frame(anchor: anchor, height: 400, visibleFrame: Self.main)
        #expect(small == CGRect(x: 400, y: 472, width: 480, height: 120))
        #expect(grown.maxY == small.maxY && grown.height == 400)
        let long = CommandPanelFrame.frame(anchor: anchor, height: 4_000, visibleFrame: Self.main)
        #expect(long.height == 540 && long.maxY == small.maxY)
    }

    @Test func withoutRoomBelowItSitsAboveAndStaysThere() {
        let anchor = CGRect(x: 400, y: 200, width: 200, height: 20)
        for height: CGFloat in [100, 300, 2_000] {
            let frame = CommandPanelFrame.frame(anchor: anchor, height: height, visibleFrame: Self.main)
            #expect(frame.minY == 228)
        }
    }

    @Test(arguments: [main, second], [60.0, 300, 5_000]) func itIsAlwaysInsideTheScreen(
        screen: CGRect, height: CGFloat
    ) {
        for x in [screen.minX - 50, screen.minX, screen.midX, screen.maxX, screen.maxX + 50] {
            for y in [screen.minY - 50, screen.minY, screen.midY, screen.maxY, screen.maxY + 50] {
                for size in [CGSize(width: 0, height: 20), CGSize(width: 900, height: 3_000)] {
                    let frame = CommandPanelFrame.frame(
                        anchor: CGRect(origin: CGPoint(x: x, y: y), size: size), height: height, visibleFrame: screen)
                    #expect(screen.contains(frame), "\(x) \(y) \(size)")
                    #expect(frame.height <= (screen.height * 0.6).rounded() && frame.height > 0)
                }
            }
        }
    }

    /// Another app's bounds are untrusted: an anchor that is NaN or endless on any edge gives a finite frame on the
    /// screen, never one that `NSWindow.setFrame` would raise on (audit B1).
    @Test func anAnchorThatIsNotFiniteOpensInTheMiddle() {
        let nan = CGFloat.nan
        let infinity = CGFloat.infinity
        for anchor in [
            CGRect(x: nan, y: nan, width: 10, height: 10), CGRect(x: 10, y: nan, width: 10, height: 10),
            CGRect(x: nan, y: 10, width: 10, height: 10), CGRect(x: 10, y: 10, width: nan, height: 10),
            CGRect(x: infinity, y: 10, width: 10, height: 10), CGRect(x: 10, y: -infinity, width: 10, height: 10),
            CGRect(x: 10, y: 10, width: 10, height: infinity), .null, .infinite,
        ] {
            let frame = CommandPanelFrame.frame(anchor: anchor, height: 136, visibleFrame: Self.main)
            let finite = [frame.minX, frame.minY, frame.width, frame.height].allSatisfy { $0.isFinite }
            #expect(finite, "\(anchor)")
            #expect(Self.main.contains(frame), "\(anchor)")
        }
    }

    @Test func aMovedPanelKeepsItsCorner() {
        let moved = CGRect(x: 40, y: 500, width: 480, height: 200)
        let grown = CommandPanelFrame.resized(moved, height: 300, visibleFrame: Self.main)
        #expect(grown.minX == 40 && grown.maxY == 700 && grown.height == 300)
        let low = CommandPanelFrame.resized(
            CGRect(x: 40, y: 20, width: 480, height: 100), height: 400, visibleFrame: Self.main)
        #expect(Self.main.contains(low))
    }
}

@MainActor @Suite struct CommandPanelViewTests {
    /// The height the view asks for, as the panel hears it.
    private func height(of state: CommandPanelState) async -> CGFloat {
        var heights: [CGFloat] = []
        let view = NSHostingView(
            rootView: CommandPanelView(
                state: state, instruction: .constant(state.instruction),
                actions: .init(resize: { heights.append($0) })))
        view.sizingOptions = []
        view.frame = CGRect(x: 0, y: 0, width: CommandPanelFrame.width, height: 400)
        for _ in 0..<5 {
            view.layoutSubtreeIfNeeded()
            await Task.yield()
        }
        return heights.last ?? 0
    }

    @Test func itAsksForTheHeightOfItsText() async {
        let line = CommandPanelState(
            instruction: "Shorter", kind: .write, content: .result(.blocks([.text("One line.")])))
        var long = line
        long.content = .result(.blocks([.text(Array(repeating: "One line.", count: 60).joined(separator: "\n"))]))
        let short = await height(of: line)
        #expect(short > 80 && short < 180)
        #expect(await height(of: long) > short + 1_000)
    }

    /// The typed command's field takes the focus as the panel opens, so the person can type without a click, and Return
    /// finds an editable field (`CommandPanel.isEditingCommand` in the App). SwiftUI's own request came through when this
    /// test ran alone and never in the full suite, so the panel asks AppKit.
    @Test func theTypedFieldTakesTheFocus() {
        func focused(_ content: CommandPanelState.Content) -> Bool {
            let window = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: CommandPanelFrame.width, height: 200), styleMask: [.borderless],
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let view = NSHostingView(
                rootView: CommandPanelView(
                    state: CommandPanelState(instruction: "", kind: .write, content: content, source: .command),
                    instruction: .constant("")))
            view.sizingOptions = []
            window.contentView = view
            let took = CommandPanelView.focusField(in: window)
            #expect(took == ((window.firstResponder as? NSTextView)?.isEditable == true))
            return took
        }
        #expect(focused(.typing))
        #expect(!focused(.message(.unusable)))
    }
}

/// The panel's window takes the height its view reports, so a lower window must not lower it: not with the words, and not
/// with the field that a typed or edited command has.
@MainActor @Suite(.serialized) struct CommandPanelHeightTests {
    @Test(arguments: [CommandPanelState.Content.typing, .result(.blocks([.text("Friday works.")]))])
    func theHeightDoesNotDependOnTheWindow(content: CommandPanelState.Content) async {
        let text = String(repeating: "make this a little friendlier for Jon and Cameron ", count: 4)
        var reported: CGFloat = 0
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: CommandPanelFrame.width, height: 400), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(
            rootView: CommandPanelView(
                state: CommandPanelState(instruction: text, kind: .change, content: content),
                instruction: .constant(text), actions: .init(resize: { reported = $0 })))
        host.sizingOptions = []
        window.contentView = host
        defer { window.contentView = nil }
        /// The height once it has not changed for 20 turns.
        func settled() async -> CGFloat {
            var last = reported
            var turns = 0
            for _ in 0..<400 where turns < 20 {
                try? await Task.sleep(for: .milliseconds(5))
                turns = reported == last && reported > 0 ? turns + 1 : 0
                last = reported
            }
            return reported
        }
        let roomy = await settled()
        window.setContentSize(NSSize(width: CommandPanelFrame.width, height: 100))
        let low = await settled()
        // Three lines or more: the panel of a one-line command is at most 126 points high.
        #expect(roomy > 140 && low == roomy, "\(roomy) \(low)")
    }
}
