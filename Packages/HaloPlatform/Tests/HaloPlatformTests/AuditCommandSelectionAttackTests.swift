import ApplicationServices
import CoreGraphics
import Foundation
import Synchronization
import Testing

@testable import HaloPlatform

/// Audit attack tests (independent auditor, not the builder): hostile answers from another app's AX tree, against
/// `CommandSelection` and `AXTextRange`.
@MainActor @Suite struct AuditCommandSelectionAttackTests {
    typealias FakeAX = CommandSelectionTests.FakeSelectionAX

    static let own = OwnWindowText(pid: 1) { nil }
    static let mail = FrontmostApp(pid: 400, bundleID: "com.apple.mail", name: "Mail", bundleURL: nil)
    static let chrome = FrontmostApp(pid: 403, bundleID: "com.google.Chrome", name: "Chrome", bundleURL: nil)
    static let iterm = FrontmostApp(pid: 404, bundleID: "com.googlecode.iterm2", name: "iTerm", bundleURL: nil)
    static let field = ElementToken(rawValue: 10)
    static let window = ElementToken(rawValue: 20)

    static func element(
        _ token: ElementToken = field, role: String = "AXTextArea", subrole: String? = nil, web: Bool = false
    ) -> FocusRead {
        .focused(
            FocusedElement(
                token: token, window: window, role: role, subrole: subrole, selectedTextSettable: true,
                hasWebAreaAncestor: web))
    }

    private func read(_ app: FrontmostApp, _ ax: FakeAX) async -> CommandSelection.Result {
        await CommandSelection.read(app: app, accessibility: ax, typingAllowed: { _ in true }, ownWindow: Self.own)
    }

    /// An app whose select "succeeds" but puts the selection somewhere else that happens to read the same words (a
    /// repeated phrase earlier in the text). Undo must not write over that other place.
    @Test func undoRefusesWhenTheAppSelectsAnotherPlaceWithTheSameWords() async throws {
        let ax = FakeAX()
        ax.setFocus(Self.element())
        ax.setSelection(SelectionRead(text: "hey jon", range: 40..<47, bounds: nil), token: Self.field)
        guard case .selected(let proof) = await read(Self.mail, ax) else {
            Issue.record("not selected")
            return
        }
        // After Halo wrote "Hi Jon" at 40, the app's select lands on an earlier "Hi Jon" at 0.
        ax.state.withLock { $0.selectAnswers = false }
        ax.setSelection(SelectionRead(text: "Hi Jon", range: 0..<6, bounds: nil), token: Self.field)
        // The field still holds "Hi Jon" where Halo wrote it, so only the selection's range can tell.
        ax.setValue("Hi Jon, see below." + String(repeating: " ", count: 22) + "Hi Jon", token: Self.field)
        let hostile = HostileSelectAX(ax, landsAt: 0..<6)
        let fresh = await CommandSelection.reselect(
            "Hi Jon", at: 40, in: proof, app: Self.mail, accessibility: hostile, typingAllowed: { _ in true },
            ownWindow: Self.own)
        #expect(fresh == nil)
    }

    /// The first read reported a range; the field now reports none. Same words is not proof of the same place.
    @Test func recheckFailsWhenTheRangeDisappears() async throws {
        let ax = FakeAX()
        ax.setFocus(Self.element())
        ax.setSelection(SelectionRead(text: "hey jon", range: 4..<11, bounds: nil), token: Self.field)
        guard case .selected(let proof) = await read(Self.mail, ax) else {
            Issue.record("not selected")
            return
        }
        ax.setSelection(SelectionRead(text: "hey jon", range: nil, bounds: nil), token: Self.field)
        #expect(
            await CommandSelection.recheck(
                proof, app: Self.mail, accessibility: ax, typingAllowed: { _ in true }, ownWindow: Self.own) == nil)
    }

    /// A terminal named only by bundle id (iTerm) is refused without any AX call; a password field in a Chrome page
    /// is refused after the focus read only.
    @Test func otherTerminalsAndChromePasswordsReadNothing() async {
        let ax = FakeAX()
        ax.setFocus(Self.element())
        ax.setSelection(SelectionRead(text: "secret", range: 0..<6, bounds: nil), token: Self.field)
        #expect(await read(Self.iterm, ax) == .refused(.terminal))
        #expect(ax.calls.isEmpty)
        ax.setFocus(Self.element(role: "AXTextField", subrole: "AXSecureTextField", web: true))
        #expect(await read(Self.chrome, ax) == .refused(.secure))
        #expect(ax.textReads == 0)
        // Chrome's omnibox: a text field with no web area above it.
        ax.setFocus(Self.element(role: "AXTextField"))
        #expect(await read(Self.chrome, ax) == .refused(.browserChrome))
        #expect(ax.textReads == 0)
    }

    /// A field that turned into a password field between the read and Return is never read again.
    @Test func recheckNeverReadsAFieldThatBecameSecure() async throws {
        let ax = FakeAX()
        ax.setFocus(Self.element(web: true))
        ax.setSelection(SelectionRead(text: "hey jon", range: 4..<11, bounds: nil), token: Self.field)
        guard case .selected(let proof) = await read(Self.chrome, ax) else {
            Issue.record("not selected")
            return
        }
        let reads = ax.textReads
        ax.setFocus(Self.element(ElementToken(rawValue: 13), subrole: "AXSecureTextField", web: true))
        #expect(
            await CommandSelection.recheck(
                proof, app: Self.chrome, accessibility: ax, typingAllowed: { _ in true }, ownWindow: Self.own) == nil)
        #expect(ax.textReads == reads)
    }

    /// Ranges with every hostile shape: none traps, none comes back.
    @Test func hostileRangesNeverTrap() {
        let bad: [(Int, Int, Int?)] = [
            (.max, .max, nil), (.min, 0, nil), (0, .min, nil), (.max - 1, 2, nil), (5, 1, 5), (6, 0, 5), (-1, 0, 0),
        ]
        for (location, length, textLength) in bad {
            #expect(AXTextRange.range(location: location, length: length, textLength: textLength) == nil)
        }
        var raw = CFRange(location: 3, length: 4)
        let value = AXValueCreate(.cfRange, &raw)
        #expect(AXTextRange.range(of: value, textLength: 6) == nil)
        #expect(AXTextRange.range(of: value, textLength: 7) == 3..<7)
        var rect = CGRect(x: 1, y: 2, width: 3, height: 4)
        #expect(AXTextRange.range(of: AXValueCreate(.cgRect, &rect)) == nil)
        #expect(AXTextRange.range(of: [1, 2] as CFArray) == nil)
    }
}

/// Wraps the builder's fake, but its select "succeeds" while the selection lands at `landsAt`.
final class HostileSelectAX: AccessibilityClient {
    let base: CommandSelectionTests.FakeSelectionAX
    let landsAt: Range<Int>

    init(_ base: CommandSelectionTests.FakeSelectionAX, landsAt: Range<Int>) {
        self.base = base
        self.landsAt = landsAt
    }

    func focusedTarget(pid: pid_t) async -> FocusRead { await base.focusedTarget(pid: pid) }
    func write(_ text: String, to token: ElementToken, proceed: @escaping @Sendable () -> Bool) async -> Bool { false }
    func readBack(token: ElementToken) async -> TextState? { await base.readBack(token: token) }
    func readRole(pid: pid_t) async {}
    func contextRead(token: ElementToken, window: ElementToken?, options: ContextReadOptions) async -> ContextRead {
        .empty
    }
    func selectedText(token: ElementToken) async -> String? { nil }
    func selection(token: ElementToken) async -> SelectionRead? { await base.selection(token: token) }
    func select(_ range: Range<Int>, token: ElementToken) async -> Bool {
        base.state.withLock { state in
            if var read = state.selections[token] {
                read.range = landsAt
                state.selections[token] = read
            }
        }
        return true
    }
}
