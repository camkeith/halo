import AppKit
import HaloCore
import HaloData
import HaloModels
import Testing

@testable import Halo
@testable import HaloUI

/// A voice command that is a question opens Quick Ask filled in and unsent (add-voice-commands slice 3, D12): nothing is
/// stored or asked before Send, and a draft that is already there is never touched.
@Suite(.serialized, .timeLimit(.minutes(1))) @MainActor struct QuickAskCommandTests {
    private actor NoReply: AskStreamingService {
        func streamAsk(_ request: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void)
            async throws -> LLMResult
        {
            Issue.record("A question from a voice command asked the model by itself")
            throw LLMServiceError.cancelled
        }
        func cancel(requestID: UUID) async {}
    }

    /// Answers once `release` ends. `QuickAskPanelTests` has the same actor, but Swift 6.4 does not compile that file in
    /// one batch with an earlier one that names it.
    private actor HeldReply: AskStreamingService {
        let release: AsyncStream<Void>
        private(set) var cancellations: [UUID] = []

        init(release: AsyncStream<Void>) { self.release = release }

        func streamAsk(_ request: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void)
            async throws -> LLMResult
        {
            onEvent(.init(requestID: request.id, sequence: 0, kind: .text("Working")))
            for await _ in release {}
            try Task.checkCancellation()
            return .init(text: "Finished", finish: .stop, stats: .init(modelID: HardwareModelTiers.qwen4B))
        }

        func cancel(requestID: UUID) async { cancellations.append(requestID) }
    }

    @MainActor private final class Rig {
        let fixture: TemporaryStore
        let session: AskSession
        let controller: QuickAskController
        var presentations = 0
        var frame: CGRect? = CGRect(x: 100, y: 40, width: 1512, height: 940)

        init(service: any AskStreamingService = NoReply()) async throws {
            _ = NSApplication.shared
            let fixture = try await TemporaryStore()
            self.fixture = fixture
            let session = AskSession(
                store: fixture.store, runner: AskRunner(store: fixture.store, service: service, tier: .essentials),
                resolveModel: { .init(id: HardwareModelTiers.qwen4B, contextTokens: 4096) })
            self.session = session
            let box = Box()
            controller = QuickAskController(
                session: session, visibleFrame: { box.rig?.frame }, dictationKey: { "Fn" },
                present: { _ in box.rig?.presentations += 1 }, openInHalo: { _, _ in false })
            box.rig = self
        }

        private final class Box { weak var rig: Rig? }

        func close() {
            controller.hide()
            fixture.remove()
        }

        func composer() async throws -> AskComposerTextView {
            func find(_ view: NSView?) -> AskComposerTextView? {
                guard let view else { return nil }
                return (view as? AskComposerTextView) ?? view.subviews.lazy.compactMap { find($0) }.first
            }
            #expect(
                await eventually {
                    self.controller.panel.contentView?.layoutSubtreeIfNeeded()
                    return find(self.controller.panel.contentView) != nil
                })
            return try #require(find(controller.panel.contentView))
        }

        /// What Send would have written: chats, and files of attachments.
        func stored() async throws -> Int {
            let files = fixture.root.appending(path: "Attachments")
            return try await fixture.store.recentConversations(limit: 5).count
                + ((try? FileManager.default.contentsOfDirectory(atPath: files.path)) ?? []).count
        }
    }

    private static func question(
        _ words: String = "When is the rent due?", isHeard: Bool = true, selection: String? = nil,
        isOwnWriting: Bool = false
    ) -> CommandController.Question {
        .init(
            words: words, origins: isHeard ? [AskInputSpan(0..<words.utf16.count, .dictated)] : [],
            selection: selection, isOwnWriting: isOwnWriting)
    }

    @Test func theQuestionWaitsInTheComposerWithTheSelection() async throws {
        let rig = try await Rig()
        defer { rig.close() }
        #expect(rig.controller.open(question: Self.question(selection: "The rent is due on March 3.")))
        #expect(rig.controller.isPresented && rig.presentations == 1 && rig.controller.chatID == nil)
        #expect(rig.session.draft == "When is the rent due?")
        let card = try #require(rig.session.draftFiles.first)
        #expect(rig.session.draftFiles.count == 1 && card.file.draft.kind == "pasted")
        #expect(card.file.draft.extractedText == "The rent is due on March 3.")
        // Text from another app is not the person's own writing.
        #expect(!card.file.reference.ownWriting)
        let composer = try await rig.composer()
        #expect(await eventually { composer.string == "When is the rent due?" })
        // The words are the person's own, spoken, with no dictation behind them; showing them keeps the mark.
        #expect(rig.session.draftOrigins == [AskInputSpan(0..<21, .dictated)])
        #expect(rig.session.canSend)
        try await Task.sleep(for: .milliseconds(50))
        #expect(rig.session.transcript == nil && rig.session.preview == nil)
        #expect(try await rig.stored() == 0)
        // Esc keeps it unsent, and a summon shows it again.
        rig.controller.hide()
        rig.controller.summon()
        #expect(await eventually { rig.controller.isPresented })
        #expect(rig.session.draft == "When is the rent due?" && rig.session.draftFiles.count == 1)
        #expect(try await rig.stored() == 0)
    }

    @Test func aNoteSelectionIsTheOwnersAndWordsWithoutAMarkGetNone() async throws {
        let rig = try await Rig()
        defer { rig.close() }
        #expect(
            rig.controller.open(
                question: Self.question(isHeard: false, selection: "Jon pays the rent.", isOwnWriting: true)))
        #expect(rig.session.draftFiles.map(\.file.reference.ownWriting) == [true])
        // Showing them in the composer adds none.
        let composer = try await rig.composer()
        #expect(await eventually { composer.string == "When is the rent due?" })
        #expect(rig.session.draftOrigins.isEmpty)
    }

    @Test func aQuestionAloneAttachesNothing() async throws {
        let rig = try await Rig()
        defer { rig.close() }
        #expect(rig.controller.open(question: Self.question()))
        #expect(rig.session.draftFiles.isEmpty && rig.session.draft == "When is the rent due?")
    }

    /// Words or a file already in the composer stay exactly as they are, shown or hidden, and nothing is added.
    @Test(arguments: [true, false]) func aDraftIsNeverTouched(byFile: Bool) async throws {
        let rig = try await Rig()
        defer { rig.close() }
        if byFile {
            _ = try #require(rig.session.attachPastedText("My own page."))
        } else {
            rig.session.updateDraft("Half a tho")
        }
        let files = rig.session.draftFiles.map(\.id)
        let draft = rig.session.draft
        #expect(!rig.controller.open(question: Self.question(selection: "The rent is due on March 3.")))
        #expect(!rig.controller.isPresented && rig.presentations == 0)
        #expect(rig.session.draft == draft && rig.session.draftFiles.map(\.id) == files)
        rig.controller.summon()
        #expect(await eventually { rig.controller.isPresented })
        #expect(!rig.controller.open(question: Self.question(selection: "The rent is due on March 3.")))
        #expect(rig.session.draft == draft && rig.session.draftFiles.map(\.id) == files)
        // A second question finds the first one unsent.
        rig.session.updateDraft("")
        for file in files { rig.session.removeDraftFile(id: file) }
        #expect(rig.controller.open(question: Self.question("First question")))
        #expect(!rig.controller.open(question: Self.question("Second question")))
        #expect(rig.session.draft == "First question")
    }

    /// A sheet on the panel, or a message being sent, keeps the question out even with an empty composer.
    @Test func aSheetOrASendKeepsTheQuestionOut() async throws {
        let release = AsyncStream<Void>.makeStream()
        defer { release.continuation.finish() }
        let rig = try await Rig(service: HeldReply(release: release.stream))
        defer { rig.close() }
        let question = Self.question(selection: "The rent is due on March 3.")
        let sheet = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered,
            defer: false)
        sheet.isReleasedWhenClosed = false
        rig.controller.panel.beginSheet(sheet, completionHandler: nil)
        try #require(rig.controller.panel.attachedSheet === sheet)
        #expect(!rig.controller.open(question: question))
        rig.controller.panel.endSheet(sheet)
        #expect(rig.session.draft.isEmpty && rig.session.draftFiles.isEmpty && !rig.controller.isPresented)

        rig.session.updateDraft("First question")
        Task { await rig.session.sendFirst { _ in } }
        for _ in 0..<100 where !rig.session.isSending { await Task.yield() }
        try #require(rig.session.isSending)
        rig.session.updateDraft("")
        #expect(!rig.controller.open(question: question))
        #expect(rig.session.draft.isEmpty && rig.session.draftFiles.isEmpty && !rig.controller.isPresented)
        #expect(await eventually { !rig.session.isSending })
        #expect(rig.controller.open(question: question))
    }

    @Test func withoutAScreenNothingIsFilled() async throws {
        let rig = try await Rig()
        defer { rig.close() }
        rig.frame = nil
        #expect(!rig.controller.open(question: Self.question(selection: "The rent is due on March 3.")))
        #expect(rig.session.draft.isEmpty && rig.session.draftFiles.isEmpty && !rig.controller.isPresented)
    }

    /// The question starts a new chat. The one the panel showed keeps its reply and is offered again.
    @Test func anOpenChatIsLeftRunning() async throws {
        let release = AsyncStream<Void>.makeStream()
        defer { release.continuation.finish() }
        let service = HeldReply(release: release.stream)
        let rig = try await Rig(service: service)
        defer { rig.close() }
        rig.controller.summon()
        rig.session.updateDraft("First question")
        rig.controller.send()
        #expect(
            await eventually {
                rig.controller.panel.contentView?.layoutSubtreeIfNeeded()
                return rig.controller.chatID != nil && rig.session.preview?.text == "Working"
                    && rig.session.transcript?.thread.id == rig.controller.chatID
            })
        let first = try #require(rig.controller.chatID)
        #expect(rig.controller.open(question: Self.question()))
        #expect(rig.controller.chatID == nil && rig.controller.isPresented)
        #expect(rig.session.draft == "When is the rent due?")
        rig.controller.hide()
        #expect(rig.controller.continueChat?.id == first)
        #expect(await service.cancellations.isEmpty)
        #expect(try await rig.fixture.store.recentConversations(limit: 5).map(\.id) == [first])
    }
}
