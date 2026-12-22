import Foundation
import Testing

@testable import Halo

/// The transcripts of finished conversations (add-always-on D7, D17, task 5.2): meetings first, one at a time, Low
/// Power Mode, and no conversation kept without words.
@MainActor @Suite struct AlwaysOnTranscriptsTests {
    @MainActor private final class Rig {
        let library = InMemoryAlwaysOnLibrary()
        let clock = TestClock()
        var meetingWaits = false
        var lowPower = false
        var now = Date(timeIntervalSince1970: 0)
        /// False: a pass ends without a transcript, and its conversation goes on waiting.
        var writes = true
        /// Passes wait until `finish()` or a cancel.
        var holds = false
        private(set) var passes: [String] = []
        private(set) var cancelled: [String] = []
        private(set) var log: [String] = []
        private var held: CheckedContinuation<Bool, Never>?
        private(set) var transcripts: AlwaysOnTranscripts!

        init(_ waiting: [AlwaysOnWaitingConversation] = []) {
            library.setWaiting(waiting)
            let clock = clock
            transcripts = AlwaysOnTranscripts(
                .init(
                    library: library, transcribe: { [self] in await transcribe($0) },
                    cancel: { [self] id in
                        cancelled.append(id)
                        end(false)
                    },
                    meetingWaits: { [self] in meetingWaits }, lowPower: { [self] in lowPower },
                    now: { [self] in now }, wait: { try await clock.sleep(for: .seconds($0)) },
                    log: { [self] in log.append($0) }))
        }

        var isHolding: Bool { held != nil }

        func finish() { end(true) }

        private func end(_ written: Bool) {
            held?.resume(returning: written)
            held = nil
        }

        private func transcribe(_ id: String) async -> Bool {
            passes.append(id)
            let written = holds ? await withCheckedContinuation { held = $0 } : writes
            if written { drop(id) }
            return written
        }

        private var waiting: [AlwaysOnWaitingConversation] = []

        func wait(_ conversations: [AlwaysOnWaitingConversation]) {
            waiting = conversations
            library.setWaiting(conversations)
        }

        private func drop(_ id: String) { wait(waiting.filter { $0.id != id }) }
    }

    private static func conversation(_ id: String, expiresIn seconds: TimeInterval = 86_400)
        -> AlwaysOnWaitingConversation
    {
        AlwaysOnWaitingConversation(id: id, audioExpiresAt: Date(timeIntervalSince1970: seconds))
    }

    @Test func conversationsLeftByAnEarlierRunAreWrittenOldestFirst() async {
        let rig = Rig()
        rig.wait([Self.conversation("a"), Self.conversation("b")])
        rig.transcripts.update()
        #expect(await eventually { rig.log == ["alwaysOn conversation words=1", "alwaysOn conversation words=1"] })
        #expect(rig.passes == ["a", "b"])
    }

    @Test func aConversationWithNoWordsIsDeletedWithItsAudio() async {
        let rig = Rig()
        rig.wait([Self.conversation("television"), Self.conversation("talk")])
        rig.library.setWordless(["television"])
        rig.transcripts.update()
        #expect(await eventually { rig.log == ["alwaysOn conversation words=0", "alwaysOn conversation words=1"] })
        #expect(rig.passes == ["television", "talk"], "The deleted conversation ran again")
    }

    /// A late zero or an open brought back audio while the pass ran: the library keeps the conversation without words, so
    /// no line says it has any, and the next pass takes it up.
    @Test func audioNoPassHasReadIsHeardAgainAndNotLoggedAsWords() async {
        let rig = Rig()
        rig.wait([Self.conversation("a")])
        rig.library.setUnread(["a"])
        rig.holds = true
        rig.transcripts.update()
        for _ in 0..<3 {
            #expect(await eventually { rig.isHolding })
            rig.finish()
            #expect(await eventually { rig.transcripts.running == nil })
            rig.wait([Self.conversation("a")])
            rig.transcripts.update()
        }
        #expect(await eventually { rig.isHolding })
        #expect(rig.log.isEmpty)
        rig.library.setUnread([])
        rig.finish()
        #expect(await eventually { rig.log == ["alwaysOn conversation words=1"] })
        #expect(rig.passes == ["a", "a", "a", "a"])
    }

    @Test func aWaitingMeetingGoesFirst() async {
        let rig = Rig()
        rig.wait([Self.conversation("a")])
        rig.meetingWaits = true
        rig.transcripts.update()
        try? await Task.sleep(for: .milliseconds(30))
        #expect(rig.passes.isEmpty)
        rig.meetingWaits = false
        rig.transcripts.update()
        #expect(await eventually { rig.passes == ["a"] })
    }

    /// A meeting that ends while a conversation's pass runs takes its turn, however often that happens.
    @Test func aMeetingStopsARunningPassWhichThenStartsAgain() async {
        let rig = Rig()
        rig.wait([Self.conversation("a")])
        rig.holds = true
        rig.transcripts.update()
        for round in 1...3 {
            #expect(await eventually { rig.isHolding })
            rig.meetingWaits = true
            rig.transcripts.update()
            rig.transcripts.update()
            #expect(rig.cancelled.count == round)
            #expect(await eventually { rig.transcripts.running == nil })
            rig.meetingWaits = false
            rig.transcripts.update()
        }
        #expect(await eventually { rig.isHolding })
        rig.finish()
        #expect(await eventually { rig.log == ["alwaysOn conversation words=1"] })
        #expect(rig.passes == ["a", "a", "a", "a"])
    }

    @Test func aPassThatFailsIsTriedTwiceAndNeverBlocksTheNext() async {
        let rig = Rig()
        rig.wait([Self.conversation("a"), Self.conversation("b")])
        rig.writes = false
        rig.transcripts.update()
        #expect(await eventually { rig.passes == ["a", "a", "b", "b"] && rig.transcripts.running == nil })
        rig.transcripts.update()
        try? await Task.sleep(for: .milliseconds(30))
        #expect(rig.passes.count == 4)
    }

    // MARK: Low Power Mode

    @Test func inLowPowerModeAConversationWaitsUntilHalfAnHourBeforeItsAudioGoes() async {
        let rig = Rig()
        rig.lowPower = true
        rig.wait([Self.conversation("a", expiresIn: 7_200)])
        rig.transcripts.update()
        #expect(await eventually { rig.clock.sleepers == 1 })
        #expect(rig.passes.isEmpty)
        rig.clock.advance(by: .seconds(5_399))
        try? await Task.sleep(for: .milliseconds(20))
        #expect(rig.passes.isEmpty)
        rig.now = Date(timeIntervalSince1970: 5_400)
        rig.clock.advance(by: .seconds(1))
        #expect(await eventually { rig.passes == ["a"] })
    }

    @Test func theEndOfLowPowerModeStartsThemAtOnce() async {
        let rig = Rig()
        rig.lowPower = true
        rig.wait([Self.conversation("late"), Self.conversation("soon", expiresIn: 1_700)])
        rig.transcripts.update()
        // The one about to lose its audio does not wait, even behind an older one.
        #expect(await eventually { rig.passes == ["soon"] && rig.clock.sleepers == 1 })
        rig.lowPower = false
        rig.transcripts.update()
        #expect(await eventually { rig.passes == ["soon", "late"] })
    }

    @Test func aLibraryThatCannotAnswerIsLoggedByCodeOnly() async {
        let rig = Rig()
        rig.wait([Self.conversation("a")])
        rig.library.fail("waiting")
        rig.transcripts.update()
        #expect(await eventually { rig.log == ["alwaysOn failed reason=transcript"] })
        rig.library.recover("waiting")
        rig.library.fail("discard")
        rig.transcripts.update()
        #expect(await eventually { rig.log.count == 2 })
        #expect(rig.log.last == "alwaysOn failed reason=transcript")
    }
}
