import CoreGraphics
import Foundation
import HaloCore
import HaloUI
import Testing

@testable import Halo

/// Quick Ask's pure placement on fixture screens (add-ask D12, task 11.1).
@Suite @MainActor struct QuickAskPlacementTests {
    /// A 1512 × 982 laptop with a notch: the visible frame loses the 33 pt menu bar.
    nonisolated static let laptop = CGRect(x: 0, y: 0, width: 1512, height: 949)
    /// A 2560 × 1440 external display to the right of the laptop, with a 25 pt menu bar.
    nonisolated static let external = CGRect(x: 1512, y: 0, width: 2560, height: 1415)
    /// A 1280 × 800 display with its menu bar.
    nonisolated static let small = CGRect(x: 0, y: 0, width: 1280, height: 775)

    // CGFloat arguments: `#expect` compares through a generic, where a Double would not convert to CGFloat.
    @Test(arguments: [
        (QuickAskPlacementTests.laptop, CGFloat(266), CGFloat(671)),
        (QuickAskPlacementTests.external, CGFloat(396), CGFloat(720)),
        (QuickAskPlacementTests.small, CGFloat(217), CGFloat(546)),
    ])
    func defaultFrameSitsAboveTheLowerThirdAndCapsItsHeight(screen: CGRect, bottom: CGFloat, cap: CGFloat) {
        let placement = QuickAskPlacement(visibleFrame: screen)
        #expect(placement.width == HaloTokens.Layout.quickAskWidth)
        #expect(placement.bottom == screen.minY + bottom)
        #expect(placement.heightCap == cap)
        let empty = placement.frame(height: 120)
        #expect(empty.midX == screen.midX)
        #expect(empty.minY == placement.bottom)
        #expect(empty.height == 120)
        // Growth keeps the bottom edge and stops at the cap, which keeps 12 pt below the top of the visible frame.
        let grown = placement.frame(height: 5_000)
        #expect(grown.minY == empty.minY)
        #expect(grown.height == cap)
        #expect(grown.maxY <= screen.maxY - 12)
    }

    @Test func narrowScreenKeepsAGutterOnBothSides() {
        let placement = QuickAskPlacement(visibleFrame: CGRect(x: 0, y: 0, width: 400, height: 700))
        #expect(placement.width == 352)
        let frame = placement.frame(height: 100)
        #expect(frame.minX == 24 && frame.maxX == 376)
    }

    @Test func shortScreenStillLeavesRoomForTheComposer() {
        let screen = CGRect(x: 0, y: 0, width: 1280, height: 300)
        let placement = QuickAskPlacement(visibleFrame: screen)
        #expect(placement.bottom == 88)
        #expect(placement.frame(height: 400).maxY <= screen.maxY - 12)
    }

    /// A dragged position is kept per display as an offset from its visible frame and clamped when the display
    /// changed or the composer grew.
    @Test(arguments: [QuickAskPlacementTests.laptop, QuickAskPlacementTests.external, QuickAskPlacementTests.small])
    func rememberedOffsetIsClampedToTheVisibleFrame(screen: CGRect) {
        let placement = QuickAskPlacement(visibleFrame: screen)
        let kept = placement.frame(height: 120, offset: CGPoint(x: 40, y: 80), composerHeight: 120)
        #expect(kept.origin == CGPoint(x: screen.minX + 40, y: screen.minY + 80))
        let farRight = placement.frame(height: 120, offset: CGPoint(x: 9_000, y: 80), composerHeight: 120)
        #expect(farRight.maxX == screen.maxX)
        let belowLeft = placement.frame(height: 120, offset: CGPoint(x: -500, y: -500), composerHeight: 120)
        #expect(belowLeft.origin == CGPoint(x: screen.minX, y: screen.minY))
        let tooHigh = placement.frame(height: 120, offset: CGPoint(x: 40, y: 9_000), composerHeight: 300)
        #expect(tooHigh.minY == screen.minY + screen.height - 312)
        #expect(tooHigh.maxY <= screen.maxY)
    }
}

/// Quick Ask's dismissal rules (add-ask D12, task 11.1).
@Suite @MainActor struct QuickAskDismissalTests {
    @Test func summonTogglesOnlyWhenTheKeyPanelShows() {
        #expect(
            QuickAskDismissal.summon(
                isPresented: true, isKey: true, hasChat: true, hiddenFor: nil, timeout: .fifteenMinutes) == .hide)
        #expect(
            QuickAskDismissal.summon(
                isPresented: true, isKey: false, hasChat: true, hiddenFor: nil, timeout: .fifteenMinutes) == .show)
        #expect(
            QuickAskDismissal.summon(
                isPresented: false, isKey: false, hasChat: false, hiddenFor: nil, timeout: .fifteenMinutes) == .show)
    }

    @Test func idleResetStartsOnlyPastTheTimeoutWithAChat() {
        func summon(_ hidden: Duration?, _ timeout: AskSettingsView.IdleTimeout, chat: Bool = true)
            -> QuickAskDismissal.Summon
        {
            QuickAskDismissal.summon(
                isPresented: false, isKey: false, hasChat: chat, hiddenFor: hidden, timeout: timeout)
        }
        #expect(summon(.seconds(15 * 60 - 1), .fifteenMinutes) == .show)
        #expect(summon(.seconds(15 * 60), .fifteenMinutes) == .checkIdleReset)
        #expect(summon(.seconds(15 * 60), .fifteenMinutes, chat: false) == .show)
        #expect(summon(.seconds(24 * 3_600), .never) == .show)
        #expect(summon(nil, .fifteenMinutes) == .show)
    }

    @Test func freshChatWaitsForAPendingReplyAndKeepsAMovingDraft() {
        #expect(QuickAskDismissal.startsFreshChat(pendingReply: false, canMoveDraft: true, sheetOpen: false))
        #expect(!QuickAskDismissal.startsFreshChat(pendingReply: true, canMoveDraft: true, sheetOpen: false))
        #expect(!QuickAskDismissal.startsFreshChat(pendingReply: false, canMoveDraft: false, sheetOpen: false))
        #expect(!QuickAskDismissal.startsFreshChat(pendingReply: false, canMoveDraft: true, sheetOpen: true))
    }

    @Test func placeholderTeachesEscOnTheFirstThreeEmptySummons() {
        let hint = "Ask Halo. Esc hides this and keeps your draft."
        #expect((1...3).map { QuickAskDismissal.placeholder(summons: $0, hasChat: false) } == [hint, hint, hint])
        #expect(QuickAskDismissal.placeholder(summons: 4, hasChat: false) == nil)
        #expect(QuickAskDismissal.placeholder(summons: 1, hasChat: true) == nil)
    }

    @Test func outsideClickHidesOnRelease() {
        var rules = QuickAskDismissal()
        do {
            let dismissed = rules.observe(.leftDown, inside: false, dictating: false, sheetOpen: false)
            #expect(!dismissed)
        }
        #expect(rules.awaitingRelease == .leftUp)
        do {
            let dismissed = rules.observe(.leftUp, inside: false, dictating: false, sheetOpen: false)
            #expect(dismissed)
        }
        #expect(rules.awaitingRelease == nil)
        do {
            let dismissed = rules.observe(.rightDown, inside: false, dictating: false, sheetOpen: false)
            #expect(!dismissed)
        }
        do {
            let dismissed = rules.observe(.rightUp, inside: false, dictating: false, sheetOpen: false)
            #expect(dismissed)
        }
    }

    @Test func dragFromOutsideIntoThePanelKeepsIt() {
        var rules = QuickAskDismissal()
        do {
            let dismissed = rules.observe(.leftDown, inside: false, dictating: false, sheetOpen: false)
            #expect(!dismissed)
        }
        do {
            let dismissed = rules.observe(.leftUp, inside: true, dictating: false, sheetOpen: false)
            #expect(!dismissed)
        }
        #expect(rules.awaitingRelease == nil)
    }

    @Test func insideDictationAndSheetsNeverDismiss() {
        var rules = QuickAskDismissal()
        for (inside, dictating, sheet) in [(true, false, false), (false, true, false), (false, false, true)] {
            do {
                let dismissed = rules.observe(.leftDown, inside: inside, dictating: dictating, sheetOpen: sheet)
                #expect(!dismissed)
            }
            do {
                let dismissed = rules.observe(.leftUp, inside: inside, dictating: dictating, sheetOpen: sheet)
                #expect(!dismissed)
            }
        }
        // A release that does not match the press, or a stray release, does nothing.
        do {
            let dismissed = rules.observe(.leftDown, inside: false, dictating: false, sheetOpen: false)
            #expect(!dismissed)
        }
        do {
            let dismissed = rules.observe(.rightUp, inside: false, dictating: false, sheetOpen: false)
            #expect(!dismissed)
        }
        rules.reset()
        do {
            let dismissed = rules.observe(.leftUp, inside: false, dictating: false, sheetOpen: false)
            #expect(!dismissed)
        }
    }
}

extension ComposerDictationTests {
    /// The composer's live capsule adds its timer once a dictation passes 5 s (composer spec 12.1).
    @Test func capsuleTimerJoinsAfterFiveSeconds() {
        let start = Date(timeIntervalSince1970: 1_000)
        #expect(AskSessionComposer.capsuleTimer(since: nil, now: start) == nil)
        #expect(AskSessionComposer.capsuleTimer(since: start, now: start.addingTimeInterval(4.9)) == nil)
        #expect(AskSessionComposer.capsuleTimer(since: start, now: start.addingTimeInterval(5)) == "00:05")
        #expect(AskSessionComposer.capsuleTimer(since: start, now: start.addingTimeInterval(75)) == "01:15")
    }
}

/// Rename from All Chats (add-ask 10.1): one journaled change, refused when empty.
@Suite(.serialized) @MainActor struct AskRenameTests {
    @Test func renameChangesTheTitleAndRefusesAnEmptyOne() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let now = Date.now
        let chat = AskThread.start(
            text: "What did I dictate about the orchard?", attachments: [],
            lookIn: AskScope(shipped: [.dictations]), at: now)
        let version = try #require(chat.selectedPath().first)
        try await fixture.store.createConversation(id: chat.id, firstVersion: version, attachments: [], at: now)
        let session = AskSession(
            store: fixture.store, runner: AskRunner(store: fixture.store, service: NoModel(), tier: .essentials))
        #expect(await session.renameChat(chat.id, to: "  Orchard plan  "))
        #expect(try await fixture.store.conversation(id: chat.id)?.title == "Orchard plan")
        #expect(session.recent.first { $0.id == chat.id }?.title == "Orchard plan")
        #expect(await !session.renameChat(chat.id, to: "   "))
        #expect(try await fixture.store.conversation(id: chat.id)?.title == "Orchard plan")
    }

    private actor NoModel: AskStreamingService {
        func streamAsk(_ request: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void)
            async throws -> LLMResult
        {
            Issue.record("Renaming must not start a model")
            throw LLMServiceError.cancelled
        }
        func cancel(requestID: UUID) async {}
    }
}

/// The streamed reply maps to stable blocks (add-ask 10.1, D11): completed blocks never change once emitted, and the
/// open block never shows an unclosed `**` marker.
@Suite struct AskViewInputsTests {
    @Test @MainActor func streamedReplyKeepsCompletedBlocksAndHidesAnOpenMarker() {
        let final =
            "We agreed on **three apple trees** [1].\n\nThe pears wait until **next spring** [1].\n\n- Order soil"
        let citations = AskCitations(final, passages: [1])
        let step = max(1, final.count / 10)
        var emitted: [AskBlockInput] = []
        for end in Array(stride(from: step, through: final.count, by: step)) + [final.count] {
            let text = String(final.prefix(end))
            let blocks = AskViewInputs.replyBlocks(text, final: false, citations: AskCitations(text, passages: [1]))
            #expect(Array(blocks.completed.prefix(emitted.count)) == emitted, "A completed block changed at \(end)")
            if blocks.completed.count > emitted.count { emitted = blocks.completed }
            if let open = blocks.open {
                let words = Self.text(open)
                #expect(words.components(separatedBy: "**").count % 2 == 1, "Unclosed marker shown: \(words)")
            }
        }
        let done = AskViewInputs.replyBlocks(final, final: true, citations: citations)
        #expect(done.open == nil)
        #expect(Array(done.completed.prefix(emitted.count)) == emitted)
        #expect(done.completed.contains { Self.runs($0).contains(.anchor(1)) })
    }

    private static func runs(_ block: AskBlockInput) -> [AskRunInput] {
        switch block {
        case .paragraph(let runs), .bullet(let runs), .numbered(_, let runs): runs
        case .code(let text): [.text(text)]
        }
    }

    private static func text(_ block: AskBlockInput) -> String {
        runs(block).map {
            switch $0 {
            case .text(let text): text
            case .anchor(let number): "[\(number)]"
            }
        }.joined()
    }
}
