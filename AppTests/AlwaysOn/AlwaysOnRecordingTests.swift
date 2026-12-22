import Foundation
import HaloCore
import HaloPlatform
import HaloUI
import Synchronization
import Testing

@testable import Halo

/// The controller, the real recorder and the sink together (add-always-on D6, tasks 5.1 and 5.12): scripted sound in,
/// what the library holds out. No microphone, speech service or store; host ticks are nanoseconds.
@MainActor @Suite struct AlwaysOnRecordingTests {
    /// Always-on recording from the scripted microphone.
    @MainActor private final class Live {
        let microphone = ScriptedMicrophone()
        /// One entry for each time the output's latency was read.
        let reads = AlwaysOnOrder()
        /// One entry for each conversation the wiring heard end.
        let ended = AlwaysOnOrder()
        let rig: AlwaysOnRig

        /// `before` runs before Always-on turns on.
        init(
            latency: Double = 0, quitBound: Duration = .seconds(2),
            before: @MainActor (AlwaysOnRig) -> Void = { _ in }
        ) async {
            let microphone = microphone
            let speech = LoudnessSpeech()
            let reads = reads
            let ended = ended
            let route = OutputRouteObserver(
                onChange: { _ in },
                latency: {
                    reads.note("latency")
                    return latency
                })
            rig = AlwaysOnRig(
                quitBound: quitBound,
                make: { rig in
                    let parts = AlwaysOnWiring.RecorderParts(
                        settings: rig.settings, microphone: microphone, speech: speech, language: { .en }, route: route,
                        timebase: MachTimebase(numer: 1, denom: 1), hostNow: { ScriptedMicrophone.base })
                    return AlwaysOnWiring.recorder(
                        parts, library: rig.library, rewrites: rig.rewrites, ended: { ended.note("ended") })
                })
            before(rig)
            rig.controller.turnOn(from: .menu)
            await rig.settle()
        }

        /// Whether the conversation's sample at `seconds` on the microphone's clock is sound.
        func isSound(_ conversation: String, at seconds: Double, start: Double) -> Bool? {
            rig.library.conversations[conversation]?.samples[Int((seconds - start) * 16_000)].map { $0 != 0 }
        }

        func holds(_ conversation: String, seconds: Int) -> Bool {
            (rig.library.conversations[conversation]?.samples.count ?? 0) >= seconds * 16_000
        }
    }

    /// Two seconds of quiet, then speech from 4 s; the conversation starts 2 s before it.
    private static let conversationStart = 2.0

    private static func keyDown(_ id: UUID, at seconds: Double) -> DictationSignal {
        .keyDown(sessionID: id, uptimeNanoseconds: ScriptedMicrophone.instant(seconds))
    }

    private static func settled(_ id: UUID) -> DictationSignal {
        .settled(sessionID: id, outcome: .cancelled, endToInsertMilliseconds: nil, engine: nil)
    }

    @Test func offInTheMiddleOfASentenceKeepsNothingLater() async {
        let live = await Live()
        live.microphone.play(from: 0, to: 4, speech: false)
        live.microphone.play(from: 4, to: 10, speech: true)
        #expect(await eventually { live.holds("conversation-1", seconds: 5) })
        live.rig.hostNow = ScriptedMicrophone.instant(9.5)
        live.rig.controller.turnOff(from: .menu)
        await live.rig.settle()
        let stored = live.rig.library.conversations["conversation-1"]
        #expect(stored?.endedAt != nil)
        #expect(live.isSound("conversation-1", at: 9.4, start: Self.conversationStart) == true)
        #expect(live.isSound("conversation-1", at: 9.6, start: Self.conversationStart) != true)
        #expect(stored?.samples.count == 8 * 16_000)
        #expect(await eventually { live.ended.all.count == 1 }, "Nothing starts its transcript")
    }

    /// A dictation that began just before Off: its seconds are silence, though its signal came a moment before the
    /// click, and the speech before it stays.
    @Test func aDictationJustBeforeOffIsSilence() async {
        let live = await Live()
        live.microphone.play(from: 0, to: 4, speech: false)
        live.microphone.play(from: 4, to: 10, speech: true)
        #expect(await eventually { live.holds("conversation-1", seconds: 5) })
        live.rig.hostNow = ScriptedMicrophone.instant(9.4)
        live.rig.controller.dictationSignal(Self.keyDown(UUID(), at: 8.5))
        live.rig.hostNow = ScriptedMicrophone.instant(9.5)
        live.rig.controller.turnOff(from: .menu)
        await live.rig.settle()
        #expect(live.isSound("conversation-1", at: 8.3, start: Self.conversationStart) == true)
        for silent in [8.6, 9.2, 9.45] {
            #expect(live.isSound("conversation-1", at: silent, start: Self.conversationStart) == false, "\(silent)")
        }
    }

    /// Turned on in the middle of a dictation: nothing of it is heard, and the speech after it settled is.
    @Test func aRecorderStartedDuringADictationKeepsNothingUntilItSettles() async {
        let id = UUID()
        let live = await Live(before: { rig in
            rig.hostNow = ScriptedMicrophone.instant(0)
            rig.controller.dictationSignal(Self.keyDown(id, at: 0))
        })
        live.microphone.play(from: 0, to: 3, speech: false)
        live.rig.hostNow = ScriptedMicrophone.instant(8)
        live.rig.controller.dictationSignal(Self.settled(id))
        await live.rig.settle()
        live.microphone.play(from: 3, to: 16, speech: true)
        #expect(await eventually { live.holds("conversation-1", seconds: 8) })
        let stored = live.rig.library.conversations["conversation-1"]
        // The conversation begins 2 s before the first speech heard, which is the settle.
        #expect(live.isSound("conversation-1", at: 7.5, start: 6) == false)
        #expect(live.isSound("conversation-1", at: 8.5, start: 6) == true)
        #expect(stored?.samples[0] == 0)
        live.rig.hostNow = ScriptedMicrophone.instant(16)
        live.rig.controller.turnOff(from: .menu)
        await live.rig.settle()
    }

    /// Two key-downs from before Pause, one arriving after it and one after Resume: both are silence in the first
    /// recorder's conversation (D6.8).
    @Test func aLateKeyDownIsZeroedInTheRecorderThatStopped() async {
        let live = await Live()
        live.microphone.play(from: 0, to: 4, speech: false)
        live.microphone.play(from: 4, to: 12, speech: true)
        #expect(await eventually { live.holds("conversation-1", seconds: 7) })
        live.rig.hostNow = ScriptedMicrophone.instant(12)
        live.rig.controller.pause(from: .menu)
        await live.rig.settle()
        #expect(live.isSound("conversation-1", at: 5.5, start: Self.conversationStart) == true)
        #expect(live.isSound("conversation-1", at: 9.5, start: Self.conversationStart) == true)

        let second = UUID()
        live.rig.hostNow = ScriptedMicrophone.instant(12.1)
        live.rig.controller.dictationSignal(Self.keyDown(second, at: 9))
        await live.rig.settle()
        #expect(await live.rig.rewrites.drain(timeout: .seconds(5)))
        #expect(live.isSound("conversation-1", at: 9.5, start: Self.conversationStart) == false)
        #expect(live.isSound("conversation-1", at: 5.5, start: Self.conversationStart) == true)
        live.rig.controller.dictationSignal(Self.settled(second))

        live.rig.controller.resume(from: .menu)
        let first = UUID()
        live.rig.controller.dictationSignal(Self.keyDown(first, at: 5))
        await live.rig.settle()
        #expect(await live.rig.rewrites.drain(timeout: .seconds(5)))
        #expect(live.isSound("conversation-1", at: 5.5, start: Self.conversationStart) == false)
        #expect(live.isSound("conversation-1", at: 4.5, start: Self.conversationStart) == true)
        live.rig.controller.turnOff(from: .menu)
        await live.rig.settle()
    }

    /// The own-sound mute ends the route's cached latency after the stop, plus 100 ms for the room, and no Core
    /// Audio property is read for it (D6.9).
    @Test func anOwnSoundsMuteUsesTheCachedLatency() async {
        let live = await Live(latency: 0.5)
        let reads = live.reads.all.count
        live.microphone.play(from: 0, to: 4, speech: false)
        live.rig.hostNow = ScriptedMicrophone.instant(6)
        live.rig.controller.ownSound(.meetingPlayer, playing: true)
        live.rig.hostNow = ScriptedMicrophone.instant(7)
        live.rig.controller.ownSound(.meetingPlayer, playing: false)
        await live.rig.settle()
        live.microphone.play(from: 4, to: 12, speech: true)
        #expect(await eventually { live.holds("conversation-1", seconds: 7) })
        #expect(live.isSound("conversation-1", at: 5.9, start: Self.conversationStart) == true)
        for silent in [6.05, 7.0, 7.55] {
            #expect(live.isSound("conversation-1", at: silent, start: Self.conversationStart) == false, "\(silent)")
        }
        #expect(live.isSound("conversation-1", at: 7.7, start: Self.conversationStart) == true)
        #expect(live.reads.all.count == reads, "The stop read the output's latency again")
        live.rig.hostNow = ScriptedMicrophone.instant(12)
        live.rig.controller.turnOff(from: .menu)
        await live.rig.settle()
    }

    // MARK: Quit (D6.8, Quit)

    /// A store that never answers holds quit for the bound and no longer, whichever write it holds.
    @Test(arguments: ["zero", "append"])
    func aStoreThatDoesNotAnswerHoldsQuitForTheBoundOnly(call: String) async {
        let live = await Live(quitBound: .milliseconds(200))
        if call == "append" { live.rig.library.hold(call) }
        live.microphone.play(from: 0, to: 4, speech: false)
        live.microphone.play(from: 4, to: 12, speech: true)
        live.rig.hostNow = ScriptedMicrophone.instant(12)
        if call == "zero" {
            #expect(await eventually { live.holds("conversation-1", seconds: 7) })
            live.rig.library.hold(call)
            live.rig.controller.dictationSignal(Self.keyDown(UUID(), at: 6))
            await live.rig.settle()
        } else {
            let library = live.rig.library
            #expect(await eventually { library.calls.contains { if case .append = $0 { true } else { false } } })
        }
        var replies = 0
        let start = ContinuousClock.now
        #expect(live.rig.controller.terminate { replies += 1 } == .terminateLater)
        #expect(await eventually { replies == 1 })
        #expect(ContinuousClock.now - start < timingBudget(.seconds(2)))
        #expect(live.rig.log.contains("alwaysOn drain timedOut=1"))
        live.rig.library.release(call)
        await live.rig.settle()
    }
}
