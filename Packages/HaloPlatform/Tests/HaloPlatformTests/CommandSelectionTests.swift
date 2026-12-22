import AppKit
import CoreGraphics
import Foundation
import Synchronization
import Testing

@testable import HaloPlatform

/// add-voice-commands task 2.2 (D10): what a command reads in another app, and the checks before it replaces and
/// before it undoes. Every refusal reads no text, and those decided by the app alone make no AX call.
@MainActor @Suite struct CommandSelectionTests {
    /// Counts every AX call; answers from a focus and a selection per element.
    final class FakeSelectionAX: AccessibilityClient {
        struct State {
            var focus = FocusRead.unreadable
            var selections: [ElementToken: SelectionRead] = [:]
            /// Each field's whole text, for Undo's check before it selects.
            var values: [ElementToken: String] = [:]
            var selectAnswers = true
            /// Text is selected although `selection` answers nil, as in a page being read.
            var holdsSelection = false
            var calls: [String] = []
        }

        let state = Mutex(State())

        var calls: [String] { state.withLock { $0.calls } }
        var textReads: Int { calls.count { $0 == "selection" } }

        func setFocus(_ focus: FocusRead) { state.withLock { $0.focus = focus } }
        func setSelection(_ read: SelectionRead?, token: ElementToken) {
            state.withLock { $0.selections[token] = read }
        }

        func focusedTarget(pid: pid_t) async -> FocusRead {
            state.withLock {
                $0.calls.append("focus")
                return $0.focus
            }
        }
        func write(_ text: String, to token: ElementToken, proceed: @escaping @Sendable () -> Bool) async -> Bool {
            state.withLock { $0.calls.append("write") }
            return false
        }
        func readBack(token: ElementToken) async -> TextState? {
            state.withLock {
                $0.calls.append("readBack")
                return $0.values[token].map { TextState(value: $0, caret: nil) }
            }
        }
        func setValue(_ value: String?, token: ElementToken) { state.withLock { $0.values[token] = value } }
        func readRole(pid: pid_t) async { state.withLock { $0.calls.append("role") } }
        func contextRead(token: ElementToken, window: ElementToken?, options: ContextReadOptions) async -> ContextRead {
            state.withLock { $0.calls.append("context") }
            return .empty
        }
        func selectedText(token: ElementToken) async -> String? {
            state.withLock { $0.calls.append("selectedText") }
            return nil
        }
        func selection(token: ElementToken) async -> SelectionRead? {
            state.withLock {
                $0.calls.append("selection")
                return $0.selections[token]
            }
        }
        func holdsSelection(token: ElementToken) async -> Bool {
            state.withLock {
                $0.calls.append("holdsSelection")
                return $0.holdsSelection
            }
        }
        func select(_ range: Range<Int>, token: ElementToken) async -> Bool {
            state.withLock {
                $0.calls.append("select")
                guard $0.selectAnswers, var read = $0.selections[token] else { return false }
                read.range = range
                $0.selections[token] = read
                return true
            }
        }
    }

    /// A fake written before voice commands, which the protocol's defaults cover.
    final class OldAX: AccessibilityClient {
        func focusedTarget(pid: pid_t) async -> FocusRead { .unreadable }
        func write(_ text: String, to token: ElementToken, proceed: @escaping @Sendable () -> Bool) async -> Bool {
            false
        }
        func readBack(token: ElementToken) async -> TextState? { nil }
        func readRole(pid: pid_t) async {}
        func contextRead(token: ElementToken, window: ElementToken?, options: ContextReadOptions) async -> ContextRead {
            .empty
        }
        func selectedText(token: ElementToken) async -> String? { nil }
    }

    static let own = OwnWindowText(pid: 1) { nil }
    static let mail = FrontmostApp(pid: 400, bundleID: "com.apple.mail", name: "Mail", bundleURL: nil)
    static let safari = FrontmostApp(pid: 401, bundleID: "com.apple.Safari", name: "Safari", bundleURL: nil)
    static let terminal = FrontmostApp(pid: 402, bundleID: "com.apple.Terminal", name: "Terminal", bundleURL: nil)
    static let field = ElementToken(rawValue: 10)
    static let window = ElementToken(rawValue: 20)

    static func element(
        _ token: ElementToken = field, role: String = "AXTextArea", subrole: String? = nil, web: Bool = false,
        window: ElementToken? = window
    ) -> FocusRead {
        .focused(
            FocusedElement(
                token: token, window: window, role: role, subrole: subrole, selectedTextSettable: true,
                hasWebAreaAncestor: web))
    }

    static let message = SelectionRead(
        text: "hey jon can u send the plan", range: 12..<39, bounds: CGRect(x: 100, y: 200, width: 180, height: 16))

    private func read(
        _ app: FrontmostApp = mail, _ ax: FakeSelectionAX, allowed: Bool = true
    ) async -> CommandSelection.Result {
        await CommandSelection.read(app: app, accessibility: ax, typingAllowed: { _ in allowed }, ownWindow: Self.own)
    }

    private func proof(_ ax: FakeSelectionAX, app: FrontmostApp = mail) async throws -> CommandSelection.Proof {
        guard case .selected(let proof) = await read(app, ax) else { throw CancellationError() }
        return proof
    }

    // MARK: Read

    @Test func aSelectionInAnAllowedAppIsReadOnce() async throws {
        let ax = FakeSelectionAX()
        ax.setFocus(Self.element())
        ax.setSelection(Self.message, token: Self.field)
        let proof = try await proof(ax)
        #expect(proof.text == Self.message.text && proof.range == 12..<39)
        #expect(proof.bounds == Self.message.bounds)
        #expect(proof.target.app == Self.mail && proof.target.appClass == .native)
        #expect(ax.calls == ["focus", "selection"])
    }

    @Test func refusalsDecidedByTheAppMakeNoAXCall() async {
        let ax = FakeSelectionAX()
        ax.setFocus(Self.element())
        ax.setSelection(Self.message, token: Self.field)
        #expect(await read(Self.mail, ax, allowed: false) == .refused(.notAllowed))
        #expect(await read(Self.terminal, ax) == .refused(.terminal))
        let halo = FrontmostApp(pid: 1, bundleID: "io.github.camkeith.halo", name: "Halo", bundleURL: nil)
        #expect(await read(halo, ax) == .refused(.unreadable))
        #expect(ax.calls.isEmpty)
    }

    /// Halo's own field is refused before anything reads it, even with a focused, editable text view of its own
    /// (audit mutant M07: the earlier check passed only because the own window had no focus).
    @Test func halosOwnFocusedFieldIsNeverRead() async {
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 40))
        view.string = "hey jon can u send the plan"
        view.setSelectedRange(NSRange(location: 0, length: 3))
        let own = OwnWindowText(pid: 1) { view }
        guard case .focused = own.focus() else {
            Issue.record("the own window must have a focused field for this check")
            return
        }
        let ax = FakeSelectionAX()
        ax.setFocus(Self.element())
        ax.setSelection(Self.message, token: Self.field)
        let halo = FrontmostApp(pid: 1, bundleID: "io.github.camkeith.halo", name: "Halo", bundleURL: nil)
        let result = await CommandSelection.read(
            app: halo, accessibility: ax, typingAllowed: { _ in true }, ownWindow: own)
        #expect(result == .refused(.unreadable))
        #expect(ax.calls.isEmpty)
    }

    @Test func refusalsDecidedByTheFieldReadNoText() async {
        let cases: [(FrontmostApp, FocusRead, CommandSelection.Reason)] = [
            (Self.mail, Self.element(role: "AXTextField", subrole: "AXSecureTextField"), .secure),
            (Self.safari, Self.element(role: "AXTextField", subrole: "AXSecureTextField", web: true), .secure),
            (Self.safari, Self.element(role: "AXTextField"), .browserChrome),
            (Self.mail, .apiDisabled, .notAllowed),
            (Self.mail, .noFocusedElement, .unreadable),
            (Self.mail, .unreadable, .unreadable),
        ]
        for (app, focus, reason) in cases {
            let ax = FakeSelectionAX()
            ax.setFocus(focus)
            ax.setSelection(Self.message, token: Self.field)
            #expect(await read(app, ax) == .refused(reason))
            #expect(ax.calls == ["focus"], "\(reason)")
        }
    }

    @Test func aWebPageFieldInABrowserIsRead() async throws {
        let ax = FakeSelectionAX()
        ax.setFocus(Self.element(web: true))
        ax.setSelection(Self.message, token: Self.field)
        let proof = try await proof(ax, app: Self.safari)
        #expect(proof.target.appClass == .web)
    }

    @Test func nothingSelectedIsEmptyAndTooMuchIsRefused() async {
        let ax = FakeSelectionAX()
        ax.setFocus(Self.element())
        for text in ["", "  \n\t"] {
            ax.setSelection(
                SelectionRead(text: text, range: 4..<(4 + text.utf16.count), bounds: nil), token: Self.field)
            guard case .empty(let proof) = await read(Self.mail, ax) else {
                Issue.record("not empty: \(text.debugDescription)")
                continue
            }
            #expect(proof.target.app == Self.mail && proof.text == text && proof.range?.lowerBound == 4)
        }
        ax.setSelection(SelectionRead(text: "", isTooLong: true, range: 0..<70_000, bounds: nil), token: Self.field)
        #expect(await read(Self.mail, ax) == .refused(.tooLong))
        ax.setSelection(nil, token: Self.field)
        #expect(await read(Self.mail, ax) == .refused(.unreadable))
    }

    /// A page or a message being read is no place for a draft. WebKit answers no selected text and no range for it,
    /// whether or not text is selected there (measured on a WKWebView), so what it holds decides what the person hears.
    @Test(arguments: ["AXWebArea", "AXLink", "AXRow", "AXTable"])
    func whatIsOnlyReadHasNoPlaceForADraft(role: String) async {
        let web = role == "AXLink" || role == "AXRow"
        for app in [Self.mail, Self.safari] where app == Self.mail || role != "AXTable" {
            let ax = FakeSelectionAX()
            ax.setFocus(Self.element(role: role, web: web))
            #expect(await read(app, ax) == .refused(.noTextField))
            // Text is selected there and Halo cannot read it: the person must not be told to select it.
            ax.state.withLock { $0.holdsSelection = true }
            #expect(await read(app, ax) == .refused(.unreadable))
            // An app that answers with an empty selection, and one that answers with text.
            ax.setSelection(Self.cursor(at: 0), token: Self.field)
            #expect(await read(app, ax) == .refused(.noTextField))
            ax.setSelection(Self.message, token: Self.field)
            guard case .selected = await read(app, ax) else {
                Issue.record("a selection needs no text field")
                return
            }
        }
    }

    /// A text field whose selection cannot be read says so, with nothing more asked of it.
    @Test func aFieldThatCannotBeReadIsUnreadable() async {
        let ax = FakeSelectionAX()
        ax.setFocus(Self.element(web: true))
        #expect(await read(Self.safari, ax) == .refused(.unreadable))
        #expect(ax.calls == ["focus", "selection"])
    }

    // MARK: Before replacing

    private func recheck(
        _ proof: CommandSelection.Proof, _ ax: FakeSelectionAX, app: FrontmostApp? = mail, allowed: Bool = true
    ) async -> InsertionTarget? {
        await CommandSelection.recheck(
            proof, app: app, accessibility: ax, typingAllowed: { _ in allowed }, ownWindow: Self.own)
    }

    @Test func theSameSelectionPasses() async throws {
        let ax = FakeSelectionAX()
        ax.setFocus(Self.element())
        ax.setSelection(Self.message, token: Self.field)
        let proof = try await proof(ax)
        let fresh = try #require(await recheck(proof, ax))
        #expect(fresh.element?.token == Self.field)
        #expect(ax.textReads == 2)
    }

    @Test func anotherNativeElementFailsWithoutReadingIt() async throws {
        let ax = FakeSelectionAX()
        ax.setFocus(Self.element())
        ax.setSelection(Self.message, token: Self.field)
        let proof = try await proof(ax)
        let other = ElementToken(rawValue: 11)
        ax.setFocus(Self.element(other))
        ax.setSelection(Self.message, token: other)
        #expect(await recheck(proof, ax) == nil)
        #expect(ax.textReads == 1)
    }

    @Test func aRebuiltWebElementInTheSameWindowPasses() async throws {
        let ax = FakeSelectionAX()
        ax.setFocus(Self.element(web: true))
        ax.setSelection(Self.message, token: Self.field)
        let proof = try await proof(ax, app: Self.safari)
        let rebuilt = ElementToken(rawValue: 12)
        ax.setFocus(Self.element(rebuilt, web: true))
        ax.setSelection(Self.message, token: rebuilt)
        #expect(await recheck(proof, ax, app: Self.safari)?.element?.token == rebuilt)

        // Another window, or a window that cannot be read, proves nothing.
        ax.setFocus(Self.element(rebuilt, web: true, window: ElementToken(rawValue: 21)))
        #expect(await recheck(proof, ax, app: Self.safari) == nil)
        var unread = proof
        unread.target.focus = Self.element(web: true, window: nil)
        ax.setFocus(Self.element(rebuilt, web: true, window: nil))
        #expect(await recheck(unread, ax, app: Self.safari) == nil)
    }

    @Test func theSameElementWithOtherTextOrAnotherRangeFails() async throws {
        let ax = FakeSelectionAX()
        ax.setFocus(Self.element())
        ax.setSelection(Self.message, token: Self.field)
        let proof = try await proof(ax)
        var edited = Self.message
        edited.text = "hey jon can you send the plan"
        ax.setSelection(edited, token: Self.field)
        #expect(await recheck(proof, ax) == nil)
        var moved = Self.message
        moved.range = 40..<67
        ax.setSelection(moved, token: Self.field)
        #expect(await recheck(proof, ax) == nil)
        var collapsed = Self.message
        collapsed.text = ""
        collapsed.range = 39..<39
        ax.setSelection(collapsed, token: Self.field)
        #expect(await recheck(proof, ax) == nil)
    }

    @Test func anotherAppALostPermissionOrAPasswordFieldFails() async throws {
        let ax = FakeSelectionAX()
        ax.setFocus(Self.element())
        ax.setSelection(Self.message, token: Self.field)
        let proof = try await proof(ax)
        let reads = ax.calls.count
        #expect(await recheck(proof, ax, app: Self.safari) == nil)
        #expect(await recheck(proof, ax, app: nil) == nil)
        #expect(await recheck(proof, ax, allowed: false) == nil)
        // None of those even read the focus.
        #expect(ax.calls.count == reads)
        ax.setFocus(Self.element(subrole: "AXSecureTextField"))
        #expect(await recheck(proof, ax) == nil)
        #expect(ax.textReads == 1)
    }

    // MARK: Before inserting a draft (slice 3)

    private func emptyProof(_ ax: FakeSelectionAX, app: FrontmostApp = mail) async throws -> CommandSelection.Proof {
        guard case .empty(let proof) = await read(app, ax) else { throw CancellationError() }
        return proof
    }

    private func caret(
        _ proof: CommandSelection.Proof, _ ax: FakeSelectionAX, app: FrontmostApp? = mail, allowed: Bool = true
    ) async -> CommandSelection.Proof? {
        await CommandSelection.caret(
            proof, app: app, accessibility: ax, typingAllowed: { _ in allowed }, ownWindow: Self.own)
    }

    private static func cursor(at location: Int) -> SelectionRead {
        SelectionRead(text: "", range: location..<location, bounds: nil)
    }

    /// The draft goes where the cursor is now, and Undo must look there, not where the command began.
    @Test func aDraftFollowsTheCursorInItsField() async throws {
        let ax = FakeSelectionAX()
        ax.setFocus(Self.element())
        ax.setSelection(Self.cursor(at: 4), token: Self.field)
        let proof = try await emptyProof(ax)
        ax.setSelection(Self.cursor(at: 9), token: Self.field)
        let fresh = try #require(await caret(proof, ax))
        #expect(fresh.range == 9..<9 && fresh.target.element?.token == Self.field)
        #expect(ax.calls == ["focus", "selection", "focus", "selection"])
    }

    /// A draft never replaces text: something selected meanwhile, a selection too long to read, or one that cannot be
    /// read any more all stop it.
    @Test func aDraftNeverGoesOverSelectedText() async throws {
        let ax = FakeSelectionAX()
        ax.setFocus(Self.element())
        ax.setSelection(Self.cursor(at: 4), token: Self.field)
        let proof = try await emptyProof(ax)
        for read in [Self.message, SelectionRead(text: "", isTooLong: true, range: 0..<70_000, bounds: nil), nil] {
            ax.setSelection(read, token: Self.field)
            #expect(await caret(proof, ax) == nil)
        }
        // Spaces are not text, and the proof holds them so that Undo puts them back.
        ax.setSelection(SelectionRead(text: "  ", range: 4..<6, bounds: nil), token: Self.field)
        #expect(await caret(proof, ax)?.text == "  ")
    }

    @Test func aDraftStaysInItsAppAndField() async throws {
        let ax = FakeSelectionAX()
        ax.setFocus(Self.element())
        ax.setSelection(Self.cursor(at: 4), token: Self.field)
        let proof = try await emptyProof(ax)
        #expect(await caret(proof, ax, app: Self.safari) == nil)
        #expect(await caret(proof, ax, app: nil) == nil)
        #expect(await caret(proof, ax, allowed: false) == nil)
        let reads = ax.textReads
        let other = ElementToken(rawValue: 11)
        ax.setFocus(Self.element(other))
        ax.setSelection(Self.cursor(at: 0), token: other)
        #expect(await caret(proof, ax) == nil)
        ax.setFocus(Self.element(subrole: "AXSecureTextField"))
        #expect(await caret(proof, ax) == nil)
        #expect(ax.textReads == reads)
    }

    /// In a web page a rebuilt element of the same kind passes, and another kind of field in the same window does not:
    /// with nothing selected there is no text to tell them apart.
    @Test func aDraftInAWebPageStaysInItsKindOfField() async throws {
        let ax = FakeSelectionAX()
        ax.setFocus(Self.element(web: true))
        ax.setSelection(Self.cursor(at: 4), token: Self.field)
        let proof = try await emptyProof(ax, app: Self.safari)
        let rebuilt = ElementToken(rawValue: 12)
        ax.setSelection(Self.cursor(at: 0), token: rebuilt)
        ax.setFocus(Self.element(rebuilt, web: true))
        #expect(await caret(proof, ax, app: Self.safari)?.target.element?.token == rebuilt)
        let reads = ax.textReads
        for other in [
            Self.element(rebuilt, role: "AXTextField", web: true),
            Self.element(rebuilt, subrole: "AXSearchField", web: true),
            Self.element(rebuilt, web: true, window: ElementToken(rawValue: 21)),
        ] {
            ax.setFocus(other)
            #expect(await caret(proof, ax, app: Self.safari) == nil)
        }
        #expect(ax.textReads == reads)
    }

    // MARK: Undo

    @Test func undoSelectsHalosTextAndConfirmsIt() async throws {
        let ax = FakeSelectionAX()
        ax.setFocus(Self.element())
        ax.setSelection(Self.message, token: Self.field)
        let proof = try await proof(ax)
        let inserted = "Jon, could you send the plan?"
        ax.setSelection(SelectionRead(text: inserted, range: 12..<41, bounds: nil), token: Self.field)
        ax.setValue("Hi there, a " + inserted + " Thanks", token: Self.field)
        let fresh = await CommandSelection.reselect(
            inserted, at: 12, in: proof, app: Self.mail, accessibility: ax, typingAllowed: { _ in true },
            ownWindow: Self.own)
        #expect(fresh?.element?.token == Self.field)
        // The field's text is checked before anything is selected.
        #expect(ax.calls.suffix(4) == ["focus", "readBack", "select", "selection"])
    }

    /// Audit note 4: when the field no longer holds Halo's text where it put it, or its text cannot be read, Undo
    /// never moves the selection in the other app.
    @Test func aFailedUndoNeverMovesTheSelection() async throws {
        let ax = FakeSelectionAX()
        ax.setFocus(Self.element())
        ax.setSelection(Self.message, token: Self.field)
        let proof = try await proof(ax)
        let inserted = "Jon, could you send the plan?"
        for value in [
            nil, "Hi there, a Jon, could you send it? Thanks", "Hi there, Jon, could you send the plan? Thanks",
            "short",
        ] {
            ax.setValue(value, token: Self.field)
            let fresh = await CommandSelection.reselect(
                inserted, at: 12, in: proof, app: Self.mail, accessibility: ax, typingAllowed: { _ in true },
                ownWindow: Self.own)
            #expect(fresh == nil, "\(value ?? "nil")")
            #expect(!ax.calls.contains("select"), "\(value ?? "nil")")
        }
    }

    @Test func holdsComparesUTF16UnitsAtTheRange() {
        #expect(CommandSelection.holds("ab😀cd", "😀", at: 2..<4))
        #expect(!CommandSelection.holds("ab😀cd", "😀", at: 1..<3))
        #expect(!CommandSelection.holds("abc", "c", at: 3..<4))
        #expect(CommandSelection.holds("abc", "", at: 3..<3))
    }

    /// A location that would overflow or is negative is refused before any AX call, never trapping.
    @Test func undoAtAnImpossibleLocationMakesNoCall() async throws {
        let ax = FakeSelectionAX()
        ax.setFocus(Self.element())
        ax.setSelection(Self.message, token: Self.field)
        let proof = try await proof(ax)
        let before = ax.calls.count
        for location in [Int.max, Int.max - 3, -1, Int.min] {
            let fresh = await CommandSelection.reselect(
                "Jon, could you send the plan?", at: location, in: proof, app: Self.mail, accessibility: ax,
                typingAllowed: { _ in true }, ownWindow: Self.own)
            #expect(fresh == nil)
        }
        #expect(ax.calls.count == before)
    }

    @Test func undoFailsWhenTheTextWasEditedOrTheElementIsGone() async throws {
        let ax = FakeSelectionAX()
        ax.setFocus(Self.element())
        ax.setSelection(Self.message, token: Self.field)
        let proof = try await proof(ax)
        let inserted = "Jon, could you send the plan?"
        func reselect(_ app: FrontmostApp? = Self.mail) async -> InsertionTarget? {
            await CommandSelection.reselect(
                inserted, at: 12, in: proof, app: app, accessibility: ax, typingAllowed: { _ in true },
                ownWindow: Self.own)
        }
        ax.setValue("Hi there, a " + inserted + " Thanks", token: Self.field)
        ax.setSelection(SelectionRead(text: "Jon, could you send it?", range: 12..<35, bounds: nil), token: Self.field)
        #expect(await reselect() == nil)
        // An evicted token: the client cannot select.
        ax.state.withLock { $0.selectAnswers = false }
        ax.setSelection(SelectionRead(text: inserted, range: 12..<41, bounds: nil), token: Self.field)
        #expect(await reselect() == nil)
        // The app quit, or another is in front.
        #expect(await reselect(nil) == nil)
        #expect(await reselect(Self.safari) == nil)
        // Nothing to undo: no AX call at all.
        let calls = ax.calls.count
        #expect(
            await CommandSelection.reselect(
                "", at: 12, in: proof, app: Self.mail, accessibility: ax, typingAllowed: { _ in true },
                ownWindow: Self.own) == nil)
        #expect(ax.calls.count == calls)
    }

    @Test func aFakeWithoutSelectionsReadsNothing() async {
        let ax = OldAX()
        #expect(await ax.selection(token: Self.field) == nil)
        #expect(await !ax.select(0..<1, token: Self.field))
        #expect(await !ax.holdsSelection(token: Self.field))
    }
}
