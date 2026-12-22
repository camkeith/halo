import Foundation
import HaloCore
import Testing

@testable import HaloPlatform

/// Run audit round 8: own-sound runs in instant order, fuzzed over arrival orders within one recorder and across a
/// Resume, and signals that cross recorders through `AlwaysOnRewrites` (D6.10).
@Suite struct AlwaysOnRecorderAttack8Tests {
    typealias T = AlwaysOnRecorderTests
    typealias Timing = AlwaysOnRecorderTimingTests
    static let rate = 16_000

    static func sample(_ second: Double) -> Int { Int((second * Double(rate)).rounded()) }
    static func timebase() -> MachTimebase { MachTimebase(numer: 1, denom: 1) }

    // MARK: Fuzz

    /// Every permutation of `count` items whose longest decreasing run is at most `paths` long: the orders a merge of
    /// `paths` instant-ordered paths can give.
    static func orders(_ count: Int, paths: Int) -> [[Int]] {
        var result: [[Int]] = []
        func longestDecreasing(_ p: [Int]) -> Int {
            var best = [Int](repeating: 1, count: p.count)
            for i in p.indices {
                for j in 0..<i where p[j] > p[i] { best[i] = max(best[i], best[j] + 1) }
            }
            return best.max() ?? 0
        }
        func build(_ prefix: [Int], _ left: [Int]) {
            if left.isEmpty {
                if longestDecreasing(prefix) <= paths { result.append(prefix) }
                return
            }
            if longestDecreasing(prefix) > paths { return }
            for (i, item) in left.enumerated() {
                var rest = left
                rest.remove(at: i)
                build(prefix + [item], rest)
            }
        }
        build([], Array(0..<count))
        return result
    }

    struct Case: Sendable, CustomTestStringConvertible {
        let sounds: Int
        let paths: Int
        let shard: Int
        let shards: Int
        var testDescription: String { "n\(sounds) p\(paths) shard \(shard)/\(shards)" }
    }

    /// Every order of two sounds, and every merge of two ordered paths for three; four sounds (1,430 orders) ran once
    /// in the audit and are left out for time.
    static let cases: [Case] =
        (0..<1).map { Case(sounds: 2, paths: 4, shard: $0, shards: 1) }
        + (0..<4).map { Case(sounds: 3, paths: 2, shard: $0, shards: 4) }

    /// Sounds k at 4 + 0.7 k to that plus 0.3 over speech from 3 to 11. Signal 2k is sound k's start, 2k + 1 its
    /// stop. Before each arrival i the tape is fed to 4 + 0.45 i, so later arrivals find their seconds written.
    @Test(arguments: cases) func everyArrivalOrderMutesEachSoundAndKeepsLaterSpeech(_ c: Case) async throws {
        let all = Self.orders(2 * c.sounds, paths: c.paths)
        let mine = all.enumerated().filter { $0.offset % c.shards == c.shard }.map(\.element)
        var failures: [String] = []
        for order in mine {
            var rig = T.Rig()
            rig.tape.quiet(3)
            rig.tape.speech(8)
            rig.tape.quiet(4)
            var feeder = Timing.Feeder(rig)
            feeder.chunk = 4_000
            try await rig.recorder.start()
            func instant(_ signal: Int) -> Double { 4 + 0.7 * Double(signal / 2) + (signal % 2 == 0 ? 0 : 0.3) }
            for (i, signal) in order.enumerated() {
                await feeder.play(to: 4 + 0.45 * Double(i))
                await rig.recorder.ownSound(playing: signal % 2 == 0, at: T.host(instant(signal)))
            }
            await feeder.play(to: 15)
            await rig.recorder.stop(at: T.host(15))
            var problems: [String] = []
            for k in 0..<c.sounds {
                let leaked = await Timing.loudWritten(
                    rig, tape: Self.sample(instant(2 * k))..<Self.sample(instant(2 * k + 1)))
                if leaked > 0 { problems.append("sound\(k) leaked \(leaked)") }
            }
            let last = instant(2 * c.sounds - 1) + 0.15
            let range = Self.sample(last)..<Self.sample(11)
            let kept = await Timing.loudWritten(rig, tape: range)
            let loud = Timing.loud(rig.tape.samples(range))
            if kept != loud { problems.append("later kept \(kept) of \(loud)") }
            if !problems.isEmpty { failures.append("\(order): \(problems.joined(separator: ", "))") }
        }
        print("AUDIT r8 fuzz \(c.testDescription) orders=\(mine.count) failures=\(failures.count)")
        for failure in failures.prefix(10) { print("AUDIT r8 fuzz fail \(failure)") }
        #expect(failures.isEmpty, "\(failures.count) of \(mine.count) orders failed")
    }

    // MARK: Across recorders

    /// X1: the first recorder gets a sound's stop (12) and stops; a newer recorder runs; the sound's stale start (10)
    /// reaches the stopped recorder and is forwarded to the newer one, which never saw the stop.
    @Test func aStaleStartForwardedToANewerRecorderWhoseStopWentToTheOldOne() async throws {
        let rewrites = AlwaysOnRewrites(timebase: Self.timebase())
        var first = T.Rig(rewrites: rewrites)
        first.tape.quiet(10)
        first.tape.speech(5)
        first.tape.quiet(5)
        var feeder = Timing.Feeder(first)
        try await first.recorder.start()
        await feeder.play(to: 13)
        await first.recorder.ownSound(playing: false, at: T.host(12))
        await feeder.play(to: 14)
        await first.recorder.stop(at: T.host(14))
        var second = T.Rig(rewrites: rewrites)
        second.tape.quiet(3)
        second.tape.speech(20)
        second.tape.quiet(10)
        var next = Timing.Feeder(second)
        next.host = { T.host(15 + Double($0) / Double(AlwaysOnRecorderTimingTests.rate)) }
        try await second.recorder.start()
        await next.play(to: 2)
        await first.recorder.ownSound(playing: true, at: T.host(10))
        #expect(await rewrites.drain(timeout: waitLimit(.seconds(5))))
        await next.play(to: 33)
        await second.recorder.stop(at: T.host(48))
        let range = Self.sample(4)..<Self.sample(22)
        let kept = await Timing.loudWritten(second, tape: range, shift: 15)
        let loud = Timing.loud(second.tape.samples(range))
        print("AUDIT r8 X1 kept=\(kept) of \(loud)")
        #expect(kept == loud, "the newer recorder kept \(kept) of \(loud)")
    }

    /// X1b: the stop (12) comes while no recorder runs and goes to `AlwaysOnRewrites`; a newer recorder then runs and
    /// the stale start (10) reaches the owner.
    @Test func aStopWithNoRecorderThenAStaleStartAfterResume() async throws {
        let rewrites = AlwaysOnRewrites(timebase: Self.timebase())
        rewrites.ownSound(playing: false, at: T.host(12))
        #expect(await rewrites.drain(timeout: waitLimit(.seconds(5))))
        var second = T.Rig(rewrites: rewrites)
        second.tape.quiet(3)
        second.tape.speech(20)
        second.tape.quiet(10)
        var next = Timing.Feeder(second)
        next.host = { T.host(15 + Double($0) / Double(AlwaysOnRecorderTimingTests.rate)) }
        try await second.recorder.start()
        await next.play(to: 2)
        rewrites.ownSound(playing: true, at: T.host(10))
        #expect(await rewrites.drain(timeout: waitLimit(.seconds(5))))
        await next.play(to: 33)
        await second.recorder.stop(at: T.host(48))
        let range = Self.sample(4)..<Self.sample(22)
        let kept = await Timing.loudWritten(second, tape: range, shift: 15)
        let loud = Timing.loud(second.tape.samples(range))
        print("AUDIT r8 X1b kept=\(kept) of \(loud)")
        #expect(kept == loud, "the newer recorder kept \(kept) of \(loud)")
    }

    /// X2: a sound starts (10) while the first recorder runs, the first recorder stops (11), a newer one runs from
    /// 11.5, and the sound's stop (14) reaches the newer one: in instant order the sound plays 11.5 to 14 there.
    @Test func aSoundPlayingAcrossAResumeIsMutedInTheNewerRecorder() async throws {
        let rewrites = AlwaysOnRewrites(timebase: Self.timebase())
        var first = T.Rig(rewrites: rewrites)
        first.tape.quiet(5)
        first.tape.speech(10)
        var feeder = Timing.Feeder(first)
        try await first.recorder.start()
        await feeder.play(to: 10.5)
        await first.recorder.ownSound(playing: true, at: T.host(10))
        await feeder.play(to: 11)
        await first.recorder.stop(at: T.host(11))
        var second = T.Rig(rewrites: rewrites)
        second.tape.quiet(3)
        second.tape.speech(20)
        second.tape.quiet(10)
        var next = Timing.Feeder(second)
        next.host = { T.host(8.5 + Double($0) / Double(AlwaysOnRecorderTimingTests.rate)) }
        try await second.recorder.start()
        await next.play(to: 5)
        await second.recorder.ownSound(playing: false, at: T.host(14))
        await next.play(to: 33)
        await second.recorder.stop(at: T.host(42))
        // Host 11.5 to 14 is tape 3 to 5.5 of the second recorder.
        let own = Self.sample(3)..<Self.sample(5.5)
        let leaked = await Timing.loudWritten(second, tape: own, shift: 8.5)
        let later = Self.sample(6)..<Self.sample(22)
        let kept = await Timing.loudWritten(second, tape: later, shift: 8.5)
        print("AUDIT r8 X2 ownWritten=\(leaked) of \(Timing.loud(second.tape.samples(own))) later=\(kept)")
        #expect(leaked == 0, "\(leaked) samples of Halo's own sound written by the newer recorder")
        #expect(kept == Timing.loud(second.tape.samples(later)), "the newer recorder kept \(kept) after the stop")

    }

    /// X2 with the stop 4 s late: the newer recorder, seeded from the owner's signals at its start, mutes the sound
    /// as it writes, so the stop has nothing written to zero late.
    @Test func aRecorderStartedWhileASoundPlaysMutesItAsItWrites() async throws {
        let rewrites = AlwaysOnRewrites(timebase: Self.timebase())
        var first = T.Rig(rewrites: rewrites)
        first.tape.quiet(5)
        first.tape.speech(10)
        var feeder = Timing.Feeder(first)
        try await first.recorder.start()
        await feeder.play(to: 10.5)
        await first.recorder.ownSound(playing: true, at: T.host(10))
        await feeder.play(to: 11)
        await first.recorder.stop(at: T.host(11))
        var second = T.Rig(rewrites: rewrites)
        second.tape.quiet(3)
        second.tape.speech(20)
        second.tape.quiet(10)
        var next = Timing.Feeder(second)
        next.host = { T.host(8.5 + Double($0) / Double(AlwaysOnRecorderTimingTests.rate)) }
        try await second.recorder.start()
        await next.play(to: 9.5)
        await second.recorder.ownSound(playing: false, at: T.host(14))
        await next.play(to: 33)
        await second.recorder.stop(at: T.host(42))
        let own = Self.sample(3)..<Self.sample(5.5)
        #expect(await Timing.loudWritten(second, tape: own, shift: 8.5) == 0)
        // Seconds written while the run was open stay zero (D6.10); speech from the stop's arrival (tape 9.5) is kept.
        let later = Self.sample(10)..<Self.sample(22)
        let kept = await Timing.loudWritten(second, tape: later, shift: 8.5)
        #expect(kept == Timing.loud(second.tape.samples(later)))
        #expect(!(await second.sink.ops).contains { if case .zeroed = $0 { true } else { false } })
    }

    // MARK: Across a Resume

    static let resumeCases: [Case] = (0..<4).map { Case(sounds: 3, paths: 2, shard: $0, shards: 4) }

    /// The fuzz across a Resume, the same sounds over speech from 3 to 11: the first three arrivals reach the first
    /// recorder, which stops at 5.35; the fourth reaches the owner while none runs; a newer recorder starts (its
    /// tape at host 2.4 on, speech from 5.4); the last two reach the stopped first recorder (forwarded) and the newer
    /// one. Each sound is muted in whichever recorder wrote its time, and the newer one keeps the speech after the
    /// newest stop.
    @Test(arguments: resumeCases) func everyArrivalOrderAcrossAResume(_ c: Case) async throws {
        let all = Self.orders(2 * c.sounds, paths: c.paths)
        let mine = all.enumerated().filter { $0.offset % c.shards == c.shard }.map(\.element)
        let shift = 2.4
        func instant(_ signal: Int) -> Double { 4 + 0.7 * Double(signal / 2) + (signal % 2 == 0 ? 0 : 0.3) }
        var failures: [String] = []
        for order in mine {
            let rewrites = AlwaysOnRewrites(timebase: Self.timebase())
            var first = T.Rig(rewrites: rewrites)
            first.tape.quiet(3)
            first.tape.speech(8)
            first.tape.quiet(4)
            var feeder = Timing.Feeder(first)
            feeder.chunk = 4_000
            try await first.recorder.start()
            for (i, signal) in order.prefix(3).enumerated() {
                await feeder.play(to: 4 + 0.45 * Double(i))
                await first.recorder.ownSound(playing: signal % 2 == 0, at: T.host(instant(signal)))
            }
            await feeder.play(to: 5.35)
            await first.recorder.stop(at: T.host(5.35))
            rewrites.ownSound(playing: order[3] % 2 == 0, at: T.host(instant(order[3])))
            #expect(await rewrites.drain(timeout: waitLimit(.seconds(5))))
            var second = T.Rig(rewrites: rewrites)
            second.tape.quiet(3)
            second.tape.speech(6)
            second.tape.quiet(4)
            var next = Timing.Feeder(second)
            next.chunk = 4_000
            next.host = { T.host(shift + Double($0) / Double(Self.rate)) }
            try await second.recorder.start()
            for (i, signal) in order.enumerated().dropFirst(4) {
                await next.play(to: 4 + 0.45 * Double(i) - shift)
                let recorder = i % 2 == 0 ? first.recorder : second.recorder
                await recorder.ownSound(playing: signal % 2 == 0, at: T.host(instant(signal)))
            }
            #expect(await rewrites.drain(timeout: waitLimit(.seconds(5))))
            await next.play(to: 15 - shift)
            await second.recorder.stop(at: T.host(15))
            var problems: [String] = []
            for k in 0..<c.sounds {
                let start = instant(2 * k)
                let stop = instant(2 * k + 1)
                let firstLeak = await Timing.loudWritten(first, tape: Self.sample(start)..<Self.sample(stop))
                let secondLeak = await Timing.loudWritten(
                    second, tape: Self.sample(start - shift)..<Self.sample(stop - shift), shift: shift)
                if firstLeak + secondLeak > 0 { problems.append("sound\(k) leaked \(firstLeak) + \(secondLeak)") }
            }
            let later = Self.sample(instant(2 * c.sounds - 1) + 0.15 - shift)..<Self.sample(11 - shift)
            let kept = await Timing.loudWritten(second, tape: later, shift: shift)
            let loud = Timing.loud(second.tape.samples(later))
            if kept != loud { problems.append("later kept \(kept) of \(loud)") }
            if !problems.isEmpty { failures.append("\(order): \(problems.joined(separator: ", "))") }
        }
        print("AUDIT r8 resume fuzz \(c.testDescription) orders=\(mine.count) failures=\(failures.count)")
        for failure in failures.prefix(10) { print("AUDIT r8 resume fuzz fail \(failure)") }
        #expect(failures.isEmpty, "\(failures.count) of \(mine.count) orders failed")
    }

    // MARK: Bound

    /// B: 40 short sounds in order, then later speech: bounded state and no open mute.
    @Test func manySoundsInOrderEndAndKeepLaterSpeech() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(20)
        rig.tape.quiet(10)
        var feeder = Timing.Feeder(rig)
        try await rig.recorder.start()
        await feeder.play(to: 10)
        for sound in 0..<40 {
            let start = 10 + Double(sound) * 0.1
            await rig.recorder.ownSound(playing: true, at: T.host(start))
            await rig.recorder.ownSound(playing: false, at: T.host(start + 0.03))
        }
        await feeder.play(to: 40)
        await rig.recorder.stop(at: T.host(40))
        let range = Self.sample(14.2)..<Self.sample(29)
        let kept = await Timing.loudWritten(rig, tape: range)
        #expect(kept == Timing.loud(rig.tape.samples(range)))
    }
}
