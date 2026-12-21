import Foundation
import HaloCore
import Testing

@testable import HaloPlatform

/// Run audit round 9: a signal given to a recorder that has not started, the owner's zero bounded by a kept stop, and
/// the spec's stated loss for a stop whose signal comes late (D6.10).
@Suite struct AlwaysOnRecorderAttack9Tests {
    typealias T = AlwaysOnRecorderTests
    typealias Timing = AlwaysOnRecorderTimingTests
    static let rate = 16_000

    static func sample(_ second: Double) -> Int { Int((second * Double(rate)).rounded()) }
    static func timebase() -> MachTimebase { MachTimebase(numer: 1, denom: 1) }

    /// N1: a recorder made but not started takes no own-sound signal; it forwards it, so the running recorder mutes the
    /// sound as it writes.
    @Test func aStartGivenToARecorderNotYetStartedWhileAnotherRuns() async throws {
        let rewrites = AlwaysOnRewrites(timebase: Self.timebase())
        var first = T.Rig(rewrites: rewrites)
        first.tape.quiet(5)
        first.tape.speech(15)
        first.tape.quiet(5)
        let idle = T.Rig(rewrites: rewrites)
        var feeder = Timing.Feeder(first)
        try await first.recorder.start()
        await feeder.play(to: 10.2)
        await idle.recorder.ownSound(playing: true, at: T.host(10))
        #expect(await rewrites.drain(timeout: waitLimit(.seconds(5))))
        await feeder.play(to: 18)
        await first.recorder.stop(at: T.host(18), signalsDelivered: true)
        #expect(await rewrites.drain(timeout: waitLimit(.seconds(5))))
        let leaked = await Timing.loudWritten(first, tape: Self.sample(10)..<Self.sample(18))
        #expect(leaked == 0, "\(leaked) loud samples of the sound written")
    }

    /// L2: no recorder runs; the stop (11) reaches the owner, then its start (10). The zero ends at the kept stop plus
    /// 1.1 s, the most a recorder pads, so the speech from 12.1 is kept and 11.1 to 12.1 is the fail-safe pad.
    @Test func anOwnerStartWithNoRecorderEndsAtItsKeptStop() async throws {
        let rewrites = AlwaysOnRewrites(timebase: Self.timebase())
        var rig = T.Rig(rewrites: rewrites)
        rig.tape.quiet(10)
        rig.tape.speech(20)
        rig.tape.quiet(10)
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 14)
        await rig.recorder.stop(at: T.host(14), signalsDelivered: true)
        rewrites.ownSound(playing: false, at: T.host(11))
        rewrites.ownSound(playing: true, at: T.host(10))
        #expect(await rewrites.drain(timeout: waitLimit(.seconds(5))))
        let own = await Timing.loudWritten(rig, tape: Self.sample(10)..<Self.sample(12.05))
        let after = Self.sample(12.15)..<Self.sample(13.9)
        let kept = await Timing.loudWritten(rig, tape: after)
        #expect(own == 0, "\(own) loud samples written inside the sound and its 1.1 s pad")
        #expect(kept == Timing.loud(rig.tape.samples(after)), "speech after the pad kept \(kept)")
    }

    /// With no recorder running, a start's zero ends at the first kept stop at or after it: an earlier stop (8) does
    /// not end it, and a stop at the start's own instant (a zero-length sound) does.
    @Test(arguments: [false, true]) func anOwnerStartEndsAtTheFirstStopAtOrAfterIt(_ zeroLength: Bool) async throws {
        let rewrites = AlwaysOnRewrites(timebase: Self.timebase())
        var rig = T.Rig(rewrites: rewrites)
        rig.tape.quiet(5)
        rig.tape.speech(25)
        rig.tape.quiet(10)
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 14)
        await rig.recorder.stop(at: T.host(14), signalsDelivered: true)
        rewrites.ownSound(playing: false, at: T.host(8))
        rewrites.ownSound(playing: false, at: T.host(zeroLength ? 10 : 11))
        rewrites.ownSound(playing: true, at: T.host(10))
        #expect(await rewrites.drain(timeout: waitLimit(.seconds(5))))
        let stop = zeroLength ? 10.0 : 11.0
        let own = await Timing.loudWritten(rig, tape: Self.sample(10)..<Self.sample(stop + 1.05))
        let before = Self.sample(7)..<Self.sample(9.9)
        let after = Self.sample(stop + 1.15)..<Self.sample(13.9)
        let keptBefore = await Timing.loudWritten(rig, tape: before)
        let kept = await Timing.loudWritten(rig, tape: after)
        #expect(own == 0, "\(own) loud samples written inside the sound and its pad")
        #expect(keptBefore == Timing.loud(rig.tape.samples(before)))
        #expect(kept == Timing.loud(rig.tape.samples(after)), "speech after the pad kept \(kept)")
    }

    /// With no recorder running, a start bounded by a stop a recorder took ends at that recorder's padded end (its
    /// latency 0 here, so 11.1), not at the 1.1 s the owner pads a stop of its own.
    @Test func anOwnerStartEndsAtThePaddedEndOfAStopARecorderTook() async throws {
        let rewrites = AlwaysOnRewrites(timebase: Self.timebase())
        var rig = T.Rig(rewrites: rewrites)
        rig.tape.quiet(10)
        rig.tape.speech(20)
        rig.tape.quiet(10)
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 11.2)
        await rig.recorder.ownSound(playing: false, at: T.host(11))
        await feeder.play(to: 14)
        await rig.recorder.stop(at: T.host(14), signalsDelivered: true)
        rewrites.ownSound(playing: true, at: T.host(10))
        #expect(await rewrites.drain(timeout: waitLimit(.seconds(5))))
        let own = await Timing.loudWritten(rig, tape: Self.sample(10)..<Self.sample(11.1))
        let after = Self.sample(11.15)..<Self.sample(13.9)
        let kept = await Timing.loudWritten(rig, tape: after)
        #expect(own == 0)
        #expect(kept == Timing.loud(rig.tape.samples(after)), "speech after the recorder's padding kept \(kept)")
    }

    /// L2b, the control: the same arrivals with a newer recorder running, which pads the stop by its own latency, so
    /// the first recorder keeps everything after 11.1.
    @Test func anOwnerStopThenStartWithARecorderRunningUsesItsPadding() async throws {
        let rewrites = AlwaysOnRewrites(timebase: Self.timebase())
        var rig = T.Rig(rewrites: rewrites)
        rig.tape.quiet(10)
        rig.tape.speech(20)
        rig.tape.quiet(10)
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 14)
        await rig.recorder.stop(at: T.host(14), signalsDelivered: true)
        var second = T.Rig(rewrites: rewrites)
        second.tape.quiet(10)
        var next = Timing.Feeder(second)
        next.host = { T.host(14.5 + Double($0) / Double(Self.rate)) }
        try await second.recorder.start()
        await next.play(to: 1)
        rewrites.ownSound(playing: false, at: T.host(11))
        rewrites.ownSound(playing: true, at: T.host(10))
        #expect(await rewrites.drain(timeout: waitLimit(.seconds(5))))
        await next.play(to: 5)
        await second.recorder.stop(at: T.host(19.5))
        #expect(await rewrites.drain(timeout: waitLimit(.seconds(5))))
        let own = await Timing.loudWritten(rig, tape: Self.sample(10)..<Self.sample(11))
        let after = Self.sample(11.2)..<Self.sample(13.9)
        let kept = await Timing.loudWritten(rig, tape: after)
        #expect(own == 0)
        #expect(kept == Timing.loud(rig.tape.samples(after)), "speech after the stop kept \(kept)")
    }

    /// L3, the spec's stated loss: the start on time, its stop's signal 3 s late on one recorder. Speech written before
    /// the stop's signal arrived stays silent; speech still held back then, and after, is kept.
    @Test func speechWrittenBeforeALateStopArrivedStaysSilent() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(20)
        rig.tape.quiet(10)
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 10.2)
        await rig.recorder.ownSound(playing: true, at: T.host(10))
        await feeder.play(to: 14)
        await rig.recorder.ownSound(playing: false, at: T.host(11))
        await feeder.play(to: 40)
        await rig.recorder.stop(at: T.host(40))
        let own = await Timing.loudWritten(rig, tape: Self.sample(10)..<Self.sample(11))
        let written = await Timing.loudWritten(rig, tape: Self.sample(11.2)..<Self.sample(13))
        let later = Self.sample(13)..<Self.sample(30)
        let kept = await Timing.loudWritten(rig, tape: later)
        #expect(own == 0)
        #expect(written == 0, "\(written) loud samples kept of speech written before the stop arrived")
        #expect(kept == Timing.loud(rig.tape.samples(later)), "speech after the stop arrived kept \(kept)")
    }
}
