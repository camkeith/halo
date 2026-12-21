import Foundation
import HaloCore
import Testing

@testable import HaloPlatform

/// Run audit round 7: own-sound signals on two ordered paths arrive in any order, and the mutes follow their
/// instants (D6.10).
@Suite struct AlwaysOnRecorderAttack7Tests {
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

    /// R1: sound A (10 to 12) and B (15 to 16). A's start is on a stale path, the rest direct, so the recorder gets
    /// A's stop, B's start, B's stop, then A's start: A's mute ends at its stop and later speech is kept.
    @Test func aStopKeptBeforeANewerSoundThenItsStart() async throws {
        let rig = Self.rig()
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 13)
        await rig.recorder.ownSound(playing: false, at: T.host(12))
        await feeder.play(to: 15)
        await rig.recorder.ownSound(playing: true, at: T.host(15))
        await feeder.play(to: 16)
        await rig.recorder.ownSound(playing: false, at: T.host(16))
        await feeder.play(to: 17)
        await rig.recorder.ownSound(playing: true, at: T.host(10))
        await feeder.play(to: 70)
        let (kept, loud) = await Self.kept(rig, 18, 29)
        print("AUDIT r7 R1 kept=\(kept) of \(loud)")
        #expect(kept == loud, "later speech kept \(kept) of \(loud)")
    }

    /// R1 with A's start forwarded through `AlwaysOnRewrites` (a stopped recorder or the owner) after B was handled.
    @Test func aForwardedStartAfterItsStopAndANewerSound() async throws {
        let rewrites = AlwaysOnRewrites(timebase: Self.timebase())
        let rig = Self.rig(rewrites: rewrites)
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 13)
        await rig.recorder.ownSound(playing: false, at: T.host(12))
        await feeder.play(to: 15)
        await rig.recorder.ownSound(playing: true, at: T.host(15))
        await feeder.play(to: 16)
        await rig.recorder.ownSound(playing: false, at: T.host(16))
        await feeder.play(to: 17)
        rewrites.ownSound(playing: true, at: T.host(10))
        #expect(await rewrites.drain(timeout: waitLimit(.seconds(5))))
        await feeder.play(to: 70)
        let (kept, loud) = await Self.kept(rig, 18, 29)
        print("AUDIT r7 R1f kept=\(kept) of \(loud)")
        #expect(kept == loud, "later speech kept \(kept) of \(loud)")
    }

    /// R2: a stale start (10) opens the mute, B's start (15) comes while it is open, then A's stale stop (12): A is
    /// muted 10 to 12, B from 15 to its stop (16), and the gap between them that was still held back is kept.
    @Test func aStaleStopBetweenTwoStartsEndsTheEarlierSound() async throws {
        let rig = Self.rig()
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 15)
        await rig.recorder.ownSound(playing: true, at: T.host(10))
        await rig.recorder.ownSound(playing: true, at: T.host(15))
        await rig.recorder.ownSound(playing: false, at: T.host(12))
        await feeder.play(to: 16)
        await rig.recorder.ownSound(playing: false, at: T.host(16))
        await feeder.play(to: 70)
        let (gap, gapLoud) = await Self.kept(rig, 14, 15)
        let (kept, loud) = await Self.kept(rig, 17, 29)
        print("AUDIT r7 R2 gap=\(gap) of \(gapLoud) kept=\(kept) of \(loud)")
        #expect(await Self.kept(rig, 10, 12.1).kept == 0)
        #expect(await Self.kept(rig, 15, 16.1).kept == 0)
        #expect(gap == gapLoud)
        #expect(kept == loud)
    }

    /// R3: a zero-length sound (start and stop at one host time) ends its mute; pins the tie (`<`, not `<=`).
    @Test func aZeroLengthSoundEnds() async throws {
        let rig = Self.rig()
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 15)
        await rig.recorder.ownSound(playing: true, at: T.host(15))
        await rig.recorder.ownSound(playing: false, at: T.host(15))
        await feeder.play(to: 70)
        let (kept, loud) = await Self.kept(rig, 16, 29)
        print("AUDIT r7 R3 kept=\(kept) of \(loud)")
        #expect(kept == loud)
    }

    /// R4: a stale start (10) that comes while a newer sound (15) plays mutes its own seconds (10 to 12) too.
    @Test func aStaleStartMergedIntoANewerMute() async throws {
        let rig = Self.rig()
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 15)
        await rig.recorder.ownSound(playing: true, at: T.host(15))
        await rig.recorder.ownSound(playing: true, at: T.host(10))
        await rig.recorder.ownSound(playing: false, at: T.host(12))
        await feeder.play(to: 16)
        await rig.recorder.ownSound(playing: false, at: T.host(16))
        await feeder.play(to: 70)
        let (leaked, loud) = await Self.kept(rig, 10, 12.1)
        print("AUDIT r7 R4 staleSoundKept=\(leaked) of \(loud)")
        #expect(loud > 0)
        #expect(leaked == 0)
        #expect(await Self.kept(rig, 15, 16.1).kept == 0)
        let (kept, later) = await Self.kept(rig, 17, 29)
        #expect(kept == later)
    }

    /// R5: three sounds, C (13 to 14) and B (15 to 16) after a stale stop. Path one gives B's stop (16); path two, in
    /// order, gives C's start, C's stop and B's start. The recorder gets 16 off, 13 on, 14 off, 15 on.
    @Test func threeSoundsOnTwoOrderedPaths() async throws {
        let rig = Self.rig()
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 17)
        await rig.recorder.ownSound(playing: false, at: T.host(16))
        await rig.recorder.ownSound(playing: true, at: T.host(13))
        await rig.recorder.ownSound(playing: false, at: T.host(14))
        await rig.recorder.ownSound(playing: true, at: T.host(15))
        await feeder.play(to: 70)
        let (kept, loud) = await Self.kept(rig, 18, 29)
        print("AUDIT r7 R5 kept=\(kept) of \(loud)")
        #expect(kept == loud, "later speech kept \(kept) of \(loud)")
    }

    /// Past `ownSoundSignalLimit` the earliest signal is forgotten: 16 short sounds fill it, a start older than all of
    /// them is then ignored, and a newer sound is still muted to its stop with later speech kept.
    @Test func pastTheSignalLimitTheEarliestIsForgotten() async throws {
        let rig = Self.rig()
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 20)
        #expect(AlwaysOnRecorder.ownSoundSignalLimit == 32)
        for sound in 0..<16 {
            let start = 13 + Double(sound) * 0.1
            await rig.recorder.ownSound(playing: true, at: T.host(start))
            await rig.recorder.ownSound(playing: false, at: T.host(start + 0.02))
        }
        await rig.recorder.ownSound(playing: true, at: T.host(11))
        await feeder.play(to: 21)
        await rig.recorder.ownSound(playing: true, at: T.host(21))
        await feeder.play(to: 22)
        await rig.recorder.ownSound(playing: false, at: T.host(21.5))
        await feeder.play(to: 70)
        let (stale, staleLoud) = await Self.kept(rig, 11, 12.9)
        let (kept, loud) = await Self.kept(rig, 21.7, 29)
        #expect(stale == staleLoud, "the forgotten start muted \(staleLoud - stale)")
        #expect(await Self.kept(rig, 21, 21.6).kept == 0)
        #expect(kept == loud, "later speech kept \(kept) of \(loud)")
    }
}
