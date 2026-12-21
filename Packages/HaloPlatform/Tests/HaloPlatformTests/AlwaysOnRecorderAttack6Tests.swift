import Foundation
import HaloCore
import Testing

@testable import HaloPlatform

/// Run audit round 6: the stale own-sound stop rule against whole stale sounds and a stop before its start after a
/// newer sound, directly and forwarded.
@Suite struct AlwaysOnRecorderAttack6Tests {
    typealias T = AlwaysOnRecorderTests
    typealias Timing = AlwaysOnRecorderTimingTests
    static let rate = 16_000

    static func sample(_ second: Double) -> Int { Int((second * Double(rate)).rounded()) }
    static func timebase() -> MachTimebase { MachTimebase(numer: 1, denom: 1) }

    static func rig(rewrites: AlwaysOnRewrites? = nil) -> T.Rig {
        var rig = T.Rig(rewrites: rewrites)
        rig.tape.quiet(10)
        rig.tape.speech(20)
        rig.tape.quiet(40)
        return rig
    }

    static func kept(_ rig: T.Rig, _ from: Double, _ to: Double) async -> (kept: Int, loud: Int) {
        let range = Self.sample(from)..<Self.sample(to)
        return (await Timing.loudWritten(rig, tape: range), Timing.loud(rig.tape.samples(range)))
    }

    /// S1: a whole earlier sound (10 to 12) on a stale path lands after a newer one (15 to 16) was handled. Its stop
    /// ends the mute its start opened, so later speech is kept.
    @Test func aWholeStaleSoundAfterANewerOneEnds() async throws {
        let rig = Self.rig()
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 15)
        await rig.recorder.ownSound(playing: true, at: T.host(15))
        await feeder.play(to: 16)
        await rig.recorder.ownSound(playing: false, at: T.host(16))
        await feeder.play(to: 17)
        await rig.recorder.ownSound(playing: true, at: T.host(10))
        await rig.recorder.ownSound(playing: false, at: T.host(12))
        await feeder.play(to: 70)
        let (kept, loud) = await Self.kept(rig, 18, 29)
        print("AUDIT r6 S1 kept=\(kept) of \(loud)")
        #expect(await Self.kept(rig, 15, 16.1).kept == 0)
        #expect(kept == loud, "later speech kept \(kept) of \(loud)")
    }

    /// S2: D6.10's "a close that arrives before its open is kept": an earlier sound's stop (16) comes before its start
    /// (15), after a newer sound (20 to 21) was handled.
    @Test func aStopBeforeItsStartAfterANewerSoundIsKept() async throws {
        let rig = Self.rig()
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 20)
        await rig.recorder.ownSound(playing: true, at: T.host(20))
        await feeder.play(to: 21)
        await rig.recorder.ownSound(playing: false, at: T.host(21))
        await feeder.play(to: 22)
        await rig.recorder.ownSound(playing: false, at: T.host(16))
        await rig.recorder.ownSound(playing: true, at: T.host(15))
        await feeder.play(to: 70)
        let (kept, loud) = await Self.kept(rig, 22, 29)
        print("AUDIT r6 S2 kept=\(kept) of \(loud)")
        #expect(kept == loud, "later speech kept \(kept) of \(loud)")
    }

    /// S1 through `AlwaysOnRewrites`: the earlier sound is forwarded, in order, after the direct newer one.
    @Test func aForwardedWholeStaleSoundEnds() async throws {
        let rewrites = AlwaysOnRewrites(timebase: Self.timebase())
        let rig = Self.rig(rewrites: rewrites)
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 15)
        await rig.recorder.ownSound(playing: true, at: T.host(15))
        await feeder.play(to: 16)
        await rig.recorder.ownSound(playing: false, at: T.host(16))
        await feeder.play(to: 17)
        rewrites.ownSound(playing: true, at: T.host(10))
        rewrites.ownSound(playing: false, at: T.host(12))
        #expect(await rewrites.drain(timeout: waitLimit(.seconds(5))))
        await feeder.play(to: 70)
        let (kept, loud) = await Self.kept(rig, 18, 29)
        print("AUDIT r6 S1f kept=\(kept) of \(loud)")
        #expect(kept == loud, "later speech kept \(kept) of \(loud)")
    }
}
