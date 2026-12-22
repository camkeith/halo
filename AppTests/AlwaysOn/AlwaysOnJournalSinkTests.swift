import Foundation
import HaloCore
import HaloPlatform
import Synchronization
import Testing

@testable import Halo

/// The recorder's sink over the store seam (add-always-on D6, D9): what a conversation is stored with, and late
/// zeros that find one that ended.
@Suite struct AlwaysOnJournalSinkTests {
    private static let second = [Float](repeating: 0.5, count: 16_000)
    private static let start = Date(timeIntervalSince1970: 10_000)

    /// A sink at host time 5 s, with ticks of 1 ns.
    private struct Rig {
        let library = InMemoryAlwaysOnLibrary()
        let ended = AlwaysOnOrder()
        let box = Box()
        let sink: AlwaysOnJournalSink

        init() {
            let ended = ended
            let box = box
            sink = AlwaysOnJournalSink(
                library: library, options: { box.value }, ended: { ended.note($0) },
                timebase: MachTimebase(numer: 1, denom: 1), hostNow: { 5_000_000_000 },
                now: { AlwaysOnJournalSinkTests.start })
        }
    }

    /// The options a sink reads at each conversation.
    private final class Box: Sendable {
        private let held = Mutex(
            AlwaysOnConversationOptions(language: "en", textSeconds: 90 * 86_400, audioSeconds: 86_400))
        var value: AlwaysOnConversationOptions {
            get { held.withLock { $0 } }
            set { held.withLock { $0 = newValue } }
        }
    }

    /// Two pieces with a gap: the first sample was heard 4 s ago, and every time follows from it.
    @Test func aConversationIsStoredFromItsFirstSample() async throws {
        let rig = Rig()
        try await rig.sink.beginConversation(at: 1_000_000_000)
        try await rig.sink.beginPiece(at: 0)
        try await rig.sink.append(Self.second + Self.second)
        try await rig.sink.endPiece()
        try await rig.sink.beginPiece(at: 60 * 16_000)
        try await rig.sink.append(Self.second)
        try await rig.sink.endPiece()
        try await rig.sink.endConversation()

        let first = Self.start.addingTimeInterval(-4)
        let id = "conversation-1"
        #expect(
            rig.library.calls == [
                .create(id, language: "en", textExpiresAt: first.addingTimeInterval(90 * 86_400)),
                .beginPiece(id, startOffsetMs: 0), .append(id, samples: 32_000), .finishPiece(id),
                .beginPiece(id, startOffsetMs: 60_000), .append(id, samples: 16_000), .finishPiece(id),
                .finish(id, endedAt: first.addingTimeInterval(61)),
            ])
        let stored = try #require(rig.library.conversations[id])
        #expect(stored.startedAt == first)
        #expect(stored.endedAt == first.addingTimeInterval(61))
        // The audio window runs from each piece's own first sample (D9).
        #expect(stored.audioExpiresAt == first.addingTimeInterval(60 + 86_400))
        #expect(rig.ended.all == [id])
    }

    @Test func foreverKeepsTheWordsAndAChangedChoiceAppliesToTheNextConversation() async throws {
        let rig = Rig()
        try await rig.sink.beginConversation(at: 5_000_000_000)
        try await rig.sink.endConversation()
        rig.box.value = AlwaysOnConversationOptions(language: "de", textSeconds: nil, audioSeconds: 3_600)
        try await rig.sink.beginConversation(at: 5_000_000_000)
        #expect(rig.library.calls.last == .create("conversation-2", language: "de", textExpiresAt: nil))
    }

    /// D6.8: the recorder numbers its conversations from 0, and a zero may come after one ended or after the next
    /// one began.
    @Test func aLateZeroFindsItsConversationByNumber() async throws {
        let rig = Rig()
        for _ in 0..<2 {
            try await rig.sink.beginConversation(at: 0)
            try await rig.sink.beginPiece(at: 0)
            try await rig.sink.append(Self.second)
            try await rig.sink.endPiece()
            try await rig.sink.endConversation()
        }
        try await rig.sink.zero(conversation: 0, from: 100, to: 200)
        try await rig.sink.dictation(conversation: 0, from: 100, to: 200)
        try await rig.sink.zero(conversation: 7, from: 0, to: 10)
        #expect(
            rig.library.calls.suffix(3) == [
                .zero("conversation-1", 100..<200), .again("conversation-1"),
                .dictation("conversation-1", 100..<200),
            ])
        #expect(rig.ended.all == ["conversation-1", "conversation-2", "conversation-1"], "Nothing writes it again")
        #expect(rig.library.conversations["conversation-1"]?.samples[150] == 0)
        #expect(rig.library.conversations["conversation-2"]?.samples[150] == 0.5)
    }

    /// The open conversation has no transcript to write again. One the library cannot queue is silent all the same, so
    /// the recorder must not hear of a failed zero.
    @Test func onlyAnEndedConversationIsHeardAgain() async throws {
        let rig = Rig()
        try await rig.sink.beginConversation(at: 0)
        try await rig.sink.beginPiece(at: 0)
        try await rig.sink.append(Self.second)
        try await rig.sink.zero(conversation: 0, from: 0, to: 10)
        #expect(!rig.library.calls.contains(.again("conversation-1")) && rig.ended.all.isEmpty)
        try await rig.sink.endPiece()
        try await rig.sink.endConversation()
        rig.library.fail("again")
        try await rig.sink.zero(conversation: 0, from: 0, to: 10)
        #expect(rig.library.calls.last == .again("conversation-1"))
    }

    /// A refused conversation still counts, so later numbers stay in step with the recorder's.
    @Test func aRefusedConversationKeepsTheNumbersInStep() async throws {
        let rig = Rig()
        rig.library.fail("create")
        await #expect(throws: AlwaysOnTestFailure.self) { try await rig.sink.beginConversation(at: 0) }
        try await rig.sink.endPiece()
        try await rig.sink.endConversation()
        #expect(rig.library.calls.count == 1, "Nothing was open to end")
        rig.library.recover("create")
        try await rig.sink.beginConversation(at: 0)
        try await rig.sink.zero(conversation: 1, from: 0, to: 1)
        #expect(rig.library.calls.last == .zero("conversation-2", 0..<1))
    }

    /// The journal failed before its first second: the piece is closed, and an empty conversation is not kept or
    /// transcribed.
    @Test func aConversationWithNoSecondIsDiscarded() async throws {
        let rig = Rig()
        try await rig.sink.beginConversation(at: 0)
        rig.library.fail("beginPiece")
        await #expect(throws: AlwaysOnTestFailure.self) { try await rig.sink.beginPiece(at: 0) }
        try await rig.sink.endPiece()
        try await rig.sink.endConversation()
        #expect(
            rig.library.calls.suffix(3) == [
                .finishPiece("conversation-1"), .finish("conversation-1", endedAt: Self.start.addingTimeInterval(-5)),
                .discard("conversation-1"),
            ])
        #expect(rig.library.conversations.isEmpty)
        #expect(rig.ended.all.isEmpty)
    }

    /// A later write that fails keeps what was sealed, with its true length.
    @Test func aFailedAppendKeepsTheSecondsBeforeIt() async throws {
        let rig = Rig()
        try await rig.sink.beginConversation(at: 0)
        try await rig.sink.beginPiece(at: 0)
        try await rig.sink.append(Self.second)
        rig.library.fail("append")
        await #expect(throws: AlwaysOnTestFailure.self) { try await rig.sink.append(Self.second) }
        try await rig.sink.endPiece()
        try await rig.sink.endConversation()
        #expect(
            rig.library.calls.last == .finish("conversation-1", endedAt: Self.start.addingTimeInterval(-4)))
        #expect(rig.ended.all == ["conversation-1"])
    }
}
