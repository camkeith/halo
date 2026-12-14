import AppKit
import Testing

@testable import HaloPlatform

/// Dictation and Paste Last into Halo's own window (QA F1): AppKit answers an AX call aimed at its own process on the
/// calling thread, and the AX queue is not the main thread, so Halo's own text views are read and written on the main
/// actor and never through the AX client.
@MainActor
struct OwnWindowInsertionTests {
    /// `fakeTarget`'s pid stands in for Halo's own process.
    static let ownPID: pid_t = 4242

    private let world = World()

    private func ownWindow(_ view: NSTextView?) -> OwnWindowText {
        OwnWindowText(pid: Self.ownPID) { view }
    }

    private func inserter(_ view: NSTextView?) -> TextInserter {
        TextInserter(
            accessibility: world,
            pasteboard: FakePasteboard(world: world),
            snapshotter: FakeSnapshotter(world: world),
            poster: world.makePoster(),
            clock: world.clock,
            scope: { .full },
            trusted: { _ in true },
            pasteKey: { 9 },
            inputMode: { false },
            osVersion: OperatingSystemVersion(majorVersion: 26, minorVersion: 1, patchVersion: 0),
            ownWindow: ownWindow(view))
    }

    private static func textView(_ text: String = "Hi ") -> NSTextView {
        let view = NSTextView()
        view.string = text
        view.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        return view
    }

    /// AppKit makes the field a field editor edits its delegate; Swift's `delegate` type does not admit a field.
    private static func fieldEditor(editing field: NSTextField) -> NSTextView {
        let editor = NSTextView()
        editor.isFieldEditor = true
        editor.setValue(field, forKey: "delegate")
        return editor
    }

    @Test func insertsIntoHalosOwnTextViewWithoutAXOrKeys() async {
        let view = Self.textView()
        let result = await inserter(view).insert("hello there", into: fakeTarget(.native))
        #expect(result.route == .ownWindow)
        #expect(result.outcome == .inserted(.verified))
        #expect(view.string == "Hi hello there")
        #expect(world.snapshot.axWrites == 0)
        #expect(world.snapshot.events.isEmpty)
        #expect(world.snapshot.clip == .user)
    }

    @Test func withNoTextFieldInHaloTheWordsAreCopied() async {
        let result = await inserter(nil).insert("hello there", into: fakeTarget(.native))
        #expect(result.route == .clipboardOnly(.noTextField))
        #expect(result.outcome == .failed(.copiedInstead(.noTextField, appName: "Notes")))
        #expect(world.snapshot.axWrites == 0)
        #expect(world.snapshot.events.isEmpty)
        #expect(world.snapshot.clip == .plain("hello there"))
    }

    @Test func aPasswordFieldInHaloRefusesTheWords() async {
        let field = NSSecureTextField()
        let editor = Self.fieldEditor(editing: field)
        let result = await inserter(editor).insert("hello there", into: fakeTarget(.native))
        #expect(result.route == .refused)
        #expect(result.outcome == .failed(.notInserted(.secureField, appName: "Notes")))
        #expect(editor.string.isEmpty)
        #expect(world.snapshot.clip == .user)
    }

    @Test func anotherAppStillTakesTheAXRoute() async {
        let view = Self.textView()
        let result = await inserter(view).insert("hello there", into: fakeTarget(.native, pid: 4243))
        #expect(result.route.code == "axWrite")
        #expect(world.snapshot.axWrites == 1)
        #expect(view.string == "Hi ")
    }

    @Test func halosOwnFocusIsReadWithoutAX() async {
        let app = FrontmostApp(pid: Self.ownPID, bundleID: "io.github.camkeith.halo", name: "Halo", bundleURL: nil)
        let view = Self.textView()
        let target = await InsertionTarget.capture(
            app: app, readFocus: false, accessibility: world, ownWindow: ownWindow(view))
        #expect(target.hasTextField)
        #expect(!target.isSecure)
        #expect(target.appClass == .native)
        let token = target.element?.token.rawValue ?? 0
        #expect(token & OwnWindowText.ownTokenBit != 0)

        let nothing = await InsertionTarget.capture(
            app: app, readFocus: true, accessibility: world, ownWindow: ownWindow(nil))
        #expect(nothing.focus == .noFocusedElement)

        let other = FrontmostApp(pid: 4243, bundleID: "com.example.notes", name: "Notes", bundleURL: nil)
        let elsewhere = await InsertionTarget.capture(
            app: other, readFocus: true, accessibility: world, ownWindow: ownWindow(view))
        #expect(elsewhere.focus == .unreadable)
    }

    @Test func twoFieldsSharingTheFieldEditorAreDifferentTargets() {
        let first = NSTextField()
        let second = NSTextField()
        let one = ownWindow(Self.fieldEditor(editing: first)).focus()
        let two = ownWindow(Self.fieldEditor(editing: second)).focus()
        guard case .focused(let a) = one, case .focused(let b) = two else {
            Issue.record("Expected focused elements")
            return
        }
        #expect(a.role == "AXTextField")
        #expect(a.token != b.token)
    }
}
