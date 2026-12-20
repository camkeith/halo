import AppKit
import Foundation
import HaloCore
import HaloPlatform
import HaloUI
import Synchronization
import Testing

@testable import Halo

/// Voice commands on text selected in another app (add-voice-commands slice 2, D10): the read when a command begins,
/// the checks before Accept and before Undo, the toasts, and that the original lives only in the Undo toast. The other
/// app is a fake AX field; the selection checks are the real `CommandSelection`.
@MainActor @Suite(.timeLimit(.minutes(1)), .serialized) struct AppCommandTests {
    private typealias Fake = FakeModelService

    static let mail = FrontmostApp(pid: 4_000, bundleID: "com.apple.mail", name: "Mail", bundleURL: nil)
    static let message = "Hi Jon,\nhey can u send the plan by friday\nThanks"
    static let selected = "hey can u send the plan by friday"
    static let rewritten = "Could you send the plan by Friday?"

    /// One text field of another app, as AX reports it. Counts every call.
    final class FieldAX: AccessibilityClient {
        struct State: Sendable {
            var focus: FocusRead
            var value: String
            var selection: Range<Int>
            var selectAnswers = true
            var calls: [String] = []
        }

        static let field = ElementToken(rawValue: 10)
        static let window = ElementToken(rawValue: 20)
        let state: Mutex<State>

        init(value: String, selected: String) {
            let range = (value as NSString).range(of: selected)
            state = Mutex(
                State(
                    focus: Self.focus(), value: value, selection: range.location..<(range.location + range.length)))
        }

        static func focus(_ token: ElementToken = field, subrole: String? = nil) -> FocusRead {
            .focused(
                FocusedElement(
                    token: token, window: window, role: "AXTextArea", subrole: subrole, selectedTextSettable: true,
                    hasWebAreaAncestor: false))
        }

        var calls: [String] { state.withLock { $0.calls } }
        var value: String { state.withLock { $0.value } }

        /// What a paste over the selection does: the text replaces it and the caret follows it.
        func paste(_ text: String) {
            state.withLock { state in
                var units = Array(state.value.utf16)
                units.replaceSubrange(state.selection, with: Array(text.utf16))
                state.value = String(decoding: units, as: UTF16.self)
                let end = state.selection.lowerBound + text.utf16.count
                state.selection = end..<end
            }
        }

        func edit(_ change: (inout State) -> Void) { state.withLock { change(&$0) } }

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
            state.withLock { $0.calls.append("readBack") }
            return nil
        }
        func readRole(pid: pid_t) async {}
        func contextRead(token: ElementToken, window: ElementToken?, options: ContextReadOptions) async -> ContextRead {
            state.withLock { $0.calls.append("context") }
            return .empty
        }
        func selectedText(token: ElementToken) async -> String? { nil }
        func selection(token: ElementToken) async -> SelectionRead? {
            state.withLock { state in
                state.calls.append("selection")
                guard case .focused(let element) = state.focus, element.token == token else { return nil }
                let units = Array(state.value.utf16)
                let text = String(decoding: units[state.selection], as: UTF16.self)
                return SelectionRead(
                    text: text, range: state.selection, bounds: CGRect(x: 120, y: 300, width: 240, height: 18))
            }
        }
        func select(_ range: Range<Int>, token: ElementToken) async -> Bool {
            state.withLock { state in
                state.calls.append("select")
                guard state.selectAnswers, case .focused(let element) = state.focus, element.token == token,
                    range.upperBound <= state.value.utf16.count
                else { return false }
                state.selection = range
                return true
            }
        }
    }

    @MainActor private final class Rig {
        let service: FakeModelService
        let ax: FieldAX
        let center: NoticeCenter
        let sink: NoticeCenterTests.FakeToast
        let clock: TestClock
        let controller: CommandController
        let suite: String
        /// Titles and details of every toast posted, in order. Text only, so no action is held here.
        var posted: [String] = []
        var copied: [String] = []
        var said: [String] = []
        var guides = 0
        var hides = 0
        var presents = 0
        var front: FrontmostApp? = AppCommandTests.mail
        var allowed = true
        var busy = false
        var capture = NoteCommandTarget.Capture.elsewhere
        /// What each insert returns; verified by default. A verified or unverified one pastes into the field.
        var outcomes: [DictationOutcome] = []
        var inserts: [String] = []

        init(_ steps: [FakeModelService.Step], value: String = message, selected: String = selected) throws {
            let service = FakeModelService(steps)
            self.service = service
            let ax = FieldAX(value: value, selected: selected)
            self.ax = ax
            let clock = TestClock()
            self.clock = clock
            let start = clock.now
            let suite = "HaloTests.AppCommands.\(UUID())"
            self.suite = suite
            let defaults = try #require(UserDefaults(suiteName: suite))
            let sink = NoticeCenterTests.FakeToast()
            self.sink = sink
            let center = NoticeCenter(
                .init(
                    clock: {
                        let parts = start.duration(to: clock.now).components
                        return 10 + Double(parts.seconds) + Double(parts.attoseconds) / 1e18
                    },
                    announce: { _ in }, idleSeconds: { 0 }, sleep: { try await clock.sleep(for: $0) },
                    defaults: defaults))
            self.center = center
            let runner = CommandRunner(
                .init(
                    service: service, model: { .ready(ModelRegistry.qwen35_9B) }, contextTokens: 16_000,
                    sleep: { _ in try Task.checkCancellation() }))
            let box = Box()
            var apps = AppCommandTarget.Access.live(
                accessibility: ax,
                insert: { text, _ in
                    guard let rig = box.rig else { return .cancelled }
                    rig.inserts.append(text)
                    let outcome = rig.outcomes.isEmpty ? .inserted(.verified) : rig.outcomes.removeFirst()
                    if case .inserted = outcome { ax.paste(text) }
                    return outcome
                },
                typingAllowed: { _ in box.rig?.allowed ?? false }, dictationBusy: { box.rig?.busy ?? false },
                frontmost: { box.rig?.front }, ownWindow: OwnWindowText(pid: 1) { nil })
            apps.sleep = { _ in await Task.yield() }
            controller = CommandController(
                runner: runner,
                dependencies: .init(
                    capture: { box.rig?.capture ?? .elsewhere },
                    postNotice: { title, detail in
                        box.rig?.posted.append([title, detail].compactMap(\.self).joined(separator: " | "))
                        center.postToast(.init(key: CommandController.noticeKey, title: title, detail: detail))
                    },
                    openModels: {},
                    copy: {
                        box.rig?.copied.append($0)
                        return true
                    },
                    visibleFrame: { _ in CGRect(x: 0, y: 0, width: 1440, height: 900) },
                    present: { _ in box.rig?.presents += 1 }, isPanelKey: { _ in false },
                    announce: { box.rig?.said.append($0) }, apps: apps,
                    postToast: { toast in
                        box.rig?.posted.append([toast.title, toast.detail].compactMap(\.self).joined(separator: " | "))
                        center.postToast(toast)
                    },
                    retireToast: { center.retireToast(key: $0) }, openTypingGuide: { box.rig?.guides += 1 },
                    hide: { _ in box.rig?.hides += 1 }))
            box.rig = self
            center.toast = sink
        }

        private final class Box { weak var rig: Rig? }

        func close() {
            center.retireToast(key: CommandController.replacedKey)
            center.retireToast(key: CommandController.noticeKey)
            controller.drop()
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }

        /// Gives the command, waits for the read and the reply's checks.
        func give(_ words: String) async {
            let id = UUID()
            controller.began(id)
            controller.heard(CommandUtterance(sessionID: id, words: words, language: .en))
            await controller.settle()
            await controller.runner.settle()
        }

        func accept() async {
            controller.accept()
            await controller.settle()
        }

        var toast: HaloNotice? { sink.shown?.notice }

        /// Presses the visible toast's button, as a click on it does, and waits for what it started.
        func pressToast() async throws {
            let shown = try #require(sink.shown)
            center.actOnCard(shown.notice, presentationID: shown.presentationID, surface: shown.surface)
            await controller.settle()
        }
    }

    private static func reply(_ text: String = rewritten) -> Fake.Step { Fake.reply("<rewrite>\(text)</rewrite>") }

    // MARK: Replace and Undo

    @Test func acceptReplacesTheSelectionAndUndoPutsItBack() async throws {
        let rig = try Rig([Self.reply()])
        defer { rig.close() }
        await rig.give("make this friendlier")
        #expect(rig.controller.isPresented && rig.controller.target?.app != nil)
        let state = rig.controller.state
        #expect(state.canAccept && state.title(.accept) == "Replace" && !state.inNote)
        // The source is the selection only, and nothing was written before Accept.
        #expect(rig.controller.runner.job?.source == Self.selected)
        #expect(rig.inserts.isEmpty && rig.ax.value == Self.message)
        #expect(!rig.ax.calls.contains("write") && !rig.ax.calls.contains("select"))
        #expect(rig.ax.calls == ["focus", "selection"])

        await rig.accept()
        #expect(rig.hides == 1 && !rig.controller.isPresented && rig.controller.target == nil)
        #expect(rig.inserts == [Self.rewritten])
        #expect(rig.ax.value == "Hi Jon,\n\(Self.rewritten)\nThanks")
        #expect(rig.toast?.title == "Replaced in Mail" && rig.toast?.action?.verb == "Undo")
        #expect(CommandOriginal.live.load(ordering: .relaxed) == 1)

        try await rig.pressToast()
        #expect(rig.inserts == [Self.rewritten, Self.selected])
        #expect(rig.ax.value == Self.message)
        #expect(rig.said.last == "Undone")
        #expect(rig.toast == nil)
        #expect(CommandOriginal.live.load(ordering: .relaxed) == 0)
    }

    @Test func undoAfterTheTextWasEditedChangesNothingAndOffersTheOriginal() async throws {
        let rig = try Rig([Self.reply()])
        defer { rig.close() }
        await rig.give("make this friendlier")
        await rig.accept()
        rig.ax.edit { $0.value = "Hi Jon,\nCould you send it by Friday?\nThanks" }
        try await rig.pressToast()
        #expect(rig.inserts == [Self.rewritten])
        #expect(rig.ax.value == "Hi Jon,\nCould you send it by Friday?\nThanks")
        #expect(rig.toast?.title == "Couldn't undo in Mail")
        #expect(rig.toast?.detail == "Press \u{2318}Z there, or copy your original text.")
        #expect(rig.toast?.action?.verb == "Copy Original")
        try await rig.pressToast()
        #expect(rig.copied == [Self.selected])
        #expect(rig.toast == nil && CommandOriginal.live.load(ordering: .relaxed) == 0)
    }

    @Test func undoWithAnEvictedTokenOrTheAppGoneTakesTheCopyPath() async throws {
        for gone in ["evicted", "quit", "another app"] {
            let rig = try Rig([Self.reply()])
            defer { rig.close() }
            await rig.give("make this friendlier")
            await rig.accept()
            switch gone {
            case "evicted": rig.ax.edit { $0.selectAnswers = false }
            case "quit": rig.front = nil
            default: rig.front = FrontmostApp(pid: 4_001, bundleID: "com.apple.Notes", name: "Notes", bundleURL: nil)
            }
            try await rig.pressToast()
            #expect(rig.inserts == [Self.rewritten], "\(gone)")
            #expect(rig.toast?.title == "Couldn't undo in Mail", "\(gone)")
        }
    }

    @Test func anUnverifiedPasteOffersCopyOriginalInsteadOfUndo() async throws {
        let rig = try Rig([Self.reply()])
        defer { rig.close() }
        rig.outcomes = [.inserted(.unverified)]
        await rig.give("make this friendlier")
        await rig.accept()
        #expect(rig.toast?.title == "Replaced in Mail")
        #expect(rig.toast?.detail == "Halo couldn't check it. Press \u{2318}Z there to undo.")
        #expect(rig.toast?.action?.verb == "Copy Original")
        try await rig.pressToast()
        #expect(rig.copied == [Self.selected] && rig.inserts.count == 1)
    }

    // MARK: Accept that cannot replace

    @Test func aMovedSelectionChangesNothingAndLeavesCopy() async throws {
        let moves: [(String, (Rig) -> Void)] = [
            ("selection", { $0.ax.edit { $0.selection = 0..<6 } }),
            ("text", { $0.ax.edit { $0.value = "Hi Jon,\nhey can you send the plan by friday\nThanks" } }),
            ("field", { $0.ax.edit { $0.focus = FieldAX.focus(ElementToken(rawValue: 11)) } }),
            ("password", { $0.ax.edit { $0.focus = FieldAX.focus(subrole: "AXSecureTextField") } }),
            ("app", { $0.front = FrontmostApp(pid: 9, bundleID: "com.apple.Notes", name: "Notes", bundleURL: nil) }),
            ("closed", { $0.front = nil }),
            ("permission", { $0.allowed = false }),
        ]
        for (name, move) in moves {
            let rig = try Rig([Self.reply()])
            defer { rig.close() }
            await rig.give("make this friendlier")
            move(rig)
            // What the field holds after the move: Accept must leave it so.
            let before = rig.ax.value
            await rig.accept()
            #expect(rig.inserts.isEmpty && rig.ax.value == before, "\(name)")
            #expect(rig.controller.isPresented && rig.controller.refusal == .selectionChanged, "\(name)")
            #expect(rig.controller.state.buttons.first == .copy && rig.controller.state.returnCopies, "\(name)")
            #expect(rig.presents == 2, "\(name)")
            rig.controller.pressReturn()
            #expect(rig.copied == [Self.rewritten], "\(name)")
            #expect(rig.toast == nil, "\(name)")
        }
    }

    @Test func aRejectedClipboardChangesNothingAndClaimsNoCopy() async throws {
        let rig = try Rig([Self.reply()])
        defer { rig.close() }
        rig.outcomes = [.failed(.notInserted(.pasteboardRejected, appName: "Mail"))]
        await rig.give("make this friendlier")
        await rig.accept()
        #expect(rig.ax.value == Self.message)
        #expect(rig.controller.isPresented && rig.controller.refusal == .notPasted)
        #expect(rig.controller.state.canAccept)
        #expect(rig.posted.isEmpty && rig.copied.isEmpty)
        // Replace can be tried again.
        await rig.accept()
        #expect(rig.ax.value == "Hi Jon,\n\(Self.rewritten)\nThanks" && !rig.controller.isPresented)
    }

    @Test func aPasteThatDidNotLandIsCopiedInstead() async throws {
        let rig = try Rig([Self.reply()])
        defer { rig.close() }
        rig.outcomes = [.failed(.copiedInstead(.couldNotType, appName: "Mail"))]
        await rig.give("make this friendlier")
        await rig.accept()
        #expect(!rig.controller.isPresented && rig.ax.value == Self.message)
        #expect(rig.posted == ["Copied instead | Press \u{2318}V in Mail to paste the result."])
        #expect(CommandOriginal.live.load(ordering: .relaxed) == 0)
    }

    @Test func acceptWaitsForADictationAndRefusesWhileItRuns() async throws {
        let rig = try Rig([Self.reply()])
        defer { rig.close() }
        await rig.give("make this friendlier")
        rig.busy = true
        await rig.accept()
        #expect(rig.controller.isPresented && rig.controller.refusal == .dictating)
        #expect(rig.hides == 0 && rig.inserts.isEmpty)
        rig.busy = false
        await rig.accept()
        #expect(rig.inserts == [Self.rewritten] && !rig.controller.isPresented)
    }

    /// Only a dictation being written holds Accept and Undo back; a hands-free one still listening does not (build
    /// note 58).
    @Test func onlyADictationBeingWrittenCountsAsBusy() {
        let id = UUID()
        #expect(AppCommandTarget.dictationBusy(.finalizing(sessionID: id)))
        for state: DictationState in [
            .idle, .listening(.handsFree, sessionID: id), .listening(.pushToTalk, sessionID: id),
            .paused(.handsFree, sessionID: id), .inserted(.verified, appName: nil), .failed(.nothingHeard),
        ] {
            #expect(!AppCommandTarget.dictationBusy(state), "\(state)")
        }
    }

    @Test func aTableGoesInAsTabs() async throws {
        let table = "| Who | When |\n|---|---|\n| Jon | Friday |"
        let rig = try Rig([Self.reply(table)])
        defer { rig.close() }
        await rig.give("make a table of this")
        #expect(rig.controller.runner.acceptableText == "Who\tWhen\nJon\tFriday")
        await rig.accept()
        #expect(rig.inserts == ["Who\tWhen\nJon\tFriday"])
    }

    // MARK: Refusals

    @Test func eachRefusalIsAToastAndReadsNoText() async throws {
        let cases: [(String, (Rig) -> Void, String)] = [
            (
                "not allowed", { $0.allowed = false }, "Halo can't work with text in Mail yet."
            ),
            (
                "terminal",
                {
                    $0.front = FrontmostApp(
                        pid: 4_002, bundleID: "com.apple.Terminal", name: "Terminal", bundleURL: nil)
                }, CommandController.terminalNotice
            ),
            (
                "address bar",
                {
                    $0.front = FrontmostApp(pid: 4_003, bundleID: "com.apple.Safari", name: "Safari", bundleURL: nil)
                    $0.ax.edit {
                        $0.focus = .focused(
                            FocusedElement(
                                token: FieldAX.field, window: FieldAX.window, role: "AXTextField", subrole: nil,
                                selectedTextSettable: true, hasWebAreaAncestor: false))
                    }
                }, CommandController.addressBarNotice
            ),
            (
                "password", { $0.ax.edit { $0.focus = FieldAX.focus(subrole: "AXSecureTextField") } },
                CommandController.passwordNotice
            ),
            ("unreadable", { $0.ax.edit { $0.focus = .unreadable } }, CommandController.unreadableNotice),
            ("nothing selected", { $0.ax.edit { $0.selection = 8..<8 } }, CommandController.emptyNotice),
        ]
        for (name, setUp, text) in cases {
            let rig = try Rig([Self.reply()])
            defer { rig.close() }
            setUp(rig)
            await rig.give("make this friendlier")
            #expect(rig.posted == [text], "\(name)")
            #expect(!rig.controller.isPresented && rig.service.requests.isEmpty, "\(name)")
            if name != "nothing selected" { #expect(!rig.ax.calls.contains("selection"), "\(name)") }
        }
    }

    @Test func notAllowedOpensTheTypingGuide() async throws {
        let rig = try Rig([])
        defer { rig.close() }
        rig.allowed = false
        await rig.give("make this friendlier")
        #expect(rig.toast?.action?.verb == "Open Settings")
        try await rig.pressToast()
        #expect(rig.guides == 1 && rig.ax.calls.isEmpty)
    }

    @Test func halosOwnFieldsKeepTheNoteNotice() async throws {
        let rig = try Rig([])
        defer { rig.close() }
        rig.front = FrontmostApp(pid: 1, bundleID: "io.github.camkeith.halo", name: "Halo", bundleURL: nil)
        await rig.give("make this friendlier")
        #expect(rig.posted == [CommandController.elsewhereNotice])
        #expect(
            CommandController.elsewhereNotice == "Voice commands work in notes and on text you select in other apps.")
        #expect(rig.ax.calls.isEmpty)
    }

    // MARK: The original goes with its toast

    @Test func aSecondCommandRetiresTheToastAndDropsTheOriginal() async throws {
        let rig = try Rig([Self.reply(), Self.reply("Send the plan, please.")])
        defer { rig.close() }
        await rig.give("make this friendlier")
        await rig.accept()
        #expect(CommandOriginal.live.load(ordering: .relaxed) == 1)
        rig.ax.edit { $0.selection = 0..<6 }
        await rig.give("make this shorter")
        #expect(CommandOriginal.live.load(ordering: .relaxed) == 0)
        #expect(rig.toast == nil)
        #expect(rig.controller.isPresented && rig.controller.runner.job?.source == "Hi Jon")
    }

    @Test func theOriginalGoesWhenTheToastExpires() async throws {
        let rig = try Rig([Self.reply()])
        defer { rig.close() }
        await rig.give("make this friendlier")
        await rig.accept()
        #expect(CommandOriginal.live.load(ordering: .relaxed) == 1)
        rig.clock.advance(by: .seconds(3_600))
        #expect(await eventually { rig.toast == nil })
        #expect(await eventually { CommandOriginal.live.load(ordering: .relaxed) == 0 })
    }

    @Test(arguments: ["drop", "quit", "dismiss"]) func leavingDropsTheOriginal(how: String) async throws {
        let rig = try Rig([Self.reply()])
        defer { rig.close() }
        let workspace = NotificationCenter()
        rig.controller.observe(workspace: workspace, application: NotificationCenter(), distributed: nil)
        await rig.give("make this friendlier")
        await rig.accept()
        #expect(CommandOriginal.live.load(ordering: .relaxed) == 1)
        switch how {
        case "drop": workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
        case "quit": rig.controller.appQuit(Self.mail.pid)
        default: rig.center.close()
        }
        #expect(rig.toast == nil)
        #expect(CommandOriginal.live.load(ordering: .relaxed) == 0)
    }

    @Test func anotherAppQuittingLeavesTheToast() async throws {
        let rig = try Rig([Self.reply()])
        defer { rig.close() }
        await rig.give("make this friendlier")
        await rig.accept()
        rig.controller.appQuit(4_321)
        #expect(rig.toast?.title == "Replaced in Mail")
    }

    @Test func theAppQuittingClosesItsPanel() async throws {
        let rig = try Rig([Self.reply()])
        defer { rig.close() }
        await rig.give("make this friendlier")
        rig.controller.appQuit(Self.mail.pid)
        #expect(!rig.controller.isPresented && rig.controller.target == nil)
        #expect(rig.controller.runner.job == nil)
    }

    @Test func aDropDuringTheReadOpensNothing() async throws {
        let rig = try Rig([Self.reply()])
        defer { rig.close() }
        let id = UUID()
        rig.controller.began(id)
        rig.controller.heard(CommandUtterance(sessionID: id, words: "make this friendlier", language: .en))
        rig.controller.drop()
        await rig.controller.settle()
        #expect(!rig.controller.isPresented && rig.service.requests.isEmpty && rig.posted.isEmpty)
    }

    @Test func aCommandWithoutWordsReadsButOpensNothing() async throws {
        let rig = try Rig([Self.reply()])
        defer { rig.close() }
        let id = UUID()
        rig.controller.began(id)
        rig.controller.ended(id)
        rig.controller.heard(CommandUtterance(sessionID: id, words: "late", language: .en))
        await rig.controller.settle()
        #expect(!rig.controller.isPresented && rig.posted.isEmpty)
    }

    // MARK: Where the panel opens

    @Test func theAnchorFlipsAXBoundsAndFallsBackAboveTheBar() {
        let flipped = AppCommandTarget.anchor(
            bounds: CGRect(x: 100, y: 200, width: 50, height: 20), mainHeight: 1_000,
            visibleFrame: CGRect(x: 0, y: 0, width: 1_440, height: 900))
        #expect(flipped == CGRect(x: 100, y: 780, width: 50, height: 20))
        let screen = CGRect(x: 0, y: 40, width: 1_440, height: 860)
        for bounds in [nil, CGRect.zero] {
            let fallback = AppCommandTarget.anchor(bounds: bounds, mainHeight: 1_000, visibleFrame: screen)
            #expect(fallback.midX == screen.midX && fallback.minY == screen.minY + AppCommandTarget.barClearance)
        }
    }
}
