import Foundation
import HaloCore
import Testing

@Suite struct EnergyGateTests {
    /// Deterministic room noise: uniform samples of the given amplitude from a fixed linear congruential generator.
    struct Noise {
        var seed: UInt32 = 0x1234_5678
        mutating func samples(_ count: Int, amplitude: Float) -> [Float] {
            (0..<count).map { _ in
                seed = seed &* 1_664_525 &+ 1_013_904_223
                return (Float(seed >> 8) / Float(1 << 24) * 2 - 1) * amplitude
            }
        }
    }

    static func tone(_ count: Int, amplitude: Float) -> [Float] {
        (0..<count).map { amplitude * sin(Float($0) * 2 * .pi * 220 / 16_000) }
    }

    static let frame = EnergyGate.frameSamples

    // MARK: Energy gate

    @Test func aQuietMinuteNeverOpens() {
        var gate = EnergyGate()
        var noise = Noise()
        var events: [EnergyGate.Event] = []
        for _ in 0..<60 { events += gate.process(noise.samples(16_000, amplitude: 0.001)) }
        #expect(events.isEmpty)
        #expect(!gate.isOpen)
    }

    @Test func speechOpensWithTwoSecondsOfPreRollAndTwoSecondsBelowCloseIt() {
        var noise = Noise()
        let quietBefore = 320 * Self.frame
        let loud = 32 * Self.frame
        var input = noise.samples(quietBefore, amplitude: 0.001)
        input += Self.tone(loud, amplitude: 0.2)
        input += noise.samples(4 * 16_000, amplitude: 0.001)

        var gate = EnergyGate()
        let events = gate.process(input)
        let toneStart = Int64(quietBefore)
        #expect(
            events == [
                .opened(keepFrom: toneStart - 32_000),
                .closed(at: toneStart + Int64(loud) + Int64(EnergyGate.closeFrames * Self.frame)),
            ])
        #expect(EnergyGate.preRollSamples == 32_000)

        // The chunk size never changes a decision.
        var chunked = EnergyGate()
        var chunkedEvents: [EnergyGate.Event] = []
        var index = 0
        while index < input.count {
            let end = min(input.count, index + 1_000)
            chunkedEvents += chunked.process(Array(input[index..<end]))
            index = end
        }
        #expect(chunkedEvents == events)
    }

    @Test func oneLoudFrameDoesNotOpen() {
        var noise = Noise()
        var input = noise.samples(100 * Self.frame, amplitude: 0.001)
        input += Self.tone(Self.frame, amplitude: 0.2)
        input += noise.samples(100 * Self.frame, amplitude: 0.001)
        var gate = EnergyGate()
        #expect(gate.process(input).isEmpty)
    }

    @Test func preRollNeverStartsBeforeTheStream() {
        var noise = Noise()
        var input = noise.samples(4 * Self.frame, amplitude: 0.001)
        input += Self.tone(8 * Self.frame, amplitude: 0.2)
        var gate = EnergyGate()
        #expect(gate.process(input) == [.opened(keepFrom: 0)])
    }

    @Test func theFloorFollowsALouderRoom() {
        // A fan starts and stays on: once the floor has caught up, the gate closes and stays closed.
        var noise = Noise()
        var gate = EnergyGate()
        _ = gate.process(noise.samples(10 * 16_000, amplitude: 0.001))
        var events: [EnergyGate.Event] = []
        for _ in 0..<90 { events += gate.process(noise.samples(16_000, amplitude: 0.01)) }
        #expect(!gate.isOpen)
        #expect(events.count == 2)
        let tail = gate.process(noise.samples(60 * 16_000, amplitude: 0.01))
        #expect(tail.isEmpty)
    }

    @Test func anExactZeroSignalNeverOpens() {
        var gate = EnergyGate()
        var events: [EnergyGate.Event] = []
        for _ in 0..<120 { events += gate.process([Float](repeating: 0, count: 16_000)) }
        #expect(events.isEmpty)
        #expect(!gate.isOpen)
    }

    @Test func speechAfterDigitalSilenceStillOpens() {
        var gate = EnergyGate()
        let quiet = 320 * Self.frame
        var events = gate.process([Float](repeating: 0, count: quiet))
        events += gate.process(Self.tone(16_000, amplitude: 0.2))
        #expect(events == [.opened(keepFrom: Int64(quiet) - 32_000)])
    }

    // MARK: Pinned numbers

    /// Frames whose RMS is exactly `rms`: alternating plus and minus `rms`.
    static func level(frames: Int, rms: Float) -> [Float] {
        (0..<(frames * frame)).map { $0 % 2 == 0 ? rms : -rms }
    }

    /// The gate after 10 s at a floor of 0.01 RMS.
    static func settledGate() -> EnergyGate {
        var gate = EnergyGate()
        _ = gate.process(level(frames: 312, rms: 0.01))
        return gate
    }

    static func decibels(_ value: Float) -> Float { 0.01 * Float(pow(10, Double(value) / 20)) }

    @Test func sevenAndAHalfDecibelsAboveTheFloorDoesNotOpen() {
        var gate = Self.settledGate()
        #expect(gate.process(Self.level(frames: 60, rms: Self.decibels(7.5))).isEmpty)
        #expect(!gate.isOpen)
    }

    @Test func tenDecibelsAboveTheFloorOpensOnTheSecondFrame() {
        var gate = Self.settledGate()
        let start = Int64(312 * Self.frame)
        #expect(gate.process(Self.level(frames: 1, rms: Self.decibels(10))).isEmpty)
        #expect(gate.process(Self.level(frames: 1, rms: Self.decibels(10))) == [.opened(keepFrom: start - 32_000)])
    }

    @Test func theGateClosesOnTheSixtyThirdQuietFrame() {
        var gate = Self.settledGate()
        let opened = gate.process(Self.level(frames: 2, rms: Self.decibels(20)))
        #expect(opened.count == 1)
        #expect(gate.process(Self.level(frames: 62, rms: 0.01)).isEmpty)
        #expect(gate.isOpen)
        let end = Int64((312 + 2 + 63) * Self.frame)
        #expect(gate.process(Self.level(frames: 1, rms: 0.01)) == [.closed(at: end)])
    }

    @Test func theFirstFrameIsNeverLoud() {
        // The first frame sets the floor; a louder second frame is the first loud one, so it does not open alone.
        var gate = EnergyGate()
        #expect(gate.process(Self.level(frames: 1, rms: 0.01)).isEmpty)
        #expect(gate.process(Self.level(frames: 1, rms: 0.1)).isEmpty)
        #expect(!gate.isOpen)
    }

    @Test func digitalSilenceHasAFloorOfOneHundredThousandth() {
        // After silence the floor is 1e-5: 2e-5 (6 dB above) stays shut, 4e-5 (12 dB above) opens.
        var gate = EnergyGate()
        _ = gate.process([Float](repeating: 0, count: 312 * Self.frame))
        #expect(gate.process(Self.level(frames: 31, rms: 2e-5)).isEmpty)
        var other = EnergyGate()
        _ = other.process([Float](repeating: 0, count: 312 * Self.frame))
        #expect(other.process(Self.level(frames: 2, rms: 4e-5)).count == 1)
    }

    // MARK: Muted frames and restarts

    /// Ten seconds of a muted dictation leave the floor at the room's level: a sound 6 dB above the room stays
    /// shut. Unmuted zeros would have pulled the floor to digital silence and opened on it.
    @Test func mutedFramesStayOutOfTheFloor() {
        let zeros = [Float](repeating: 0, count: 312 * Self.frame)
        var muted = Self.settledGate()
        _ = muted.process(zeros, muted: [0..<zeros.count])
        #expect(muted.process(Self.level(frames: 31, rms: Self.decibels(6))).isEmpty)
        var unmuted = Self.settledGate()
        _ = unmuted.process(zeros)
        #expect(unmuted.process(Self.level(frames: 31, rms: Self.decibels(6))).count == 1)
    }

    /// A gate that starts under a mute takes the muted frames as its floor until it hears the room, so speech after
    /// the mute opens it.
    @Test func mutedFramesAtTheStartStillMakeAFloor() {
        var gate = EnergyGate()
        let zeros = [Float](repeating: 0, count: 125 * Self.frame)
        #expect(gate.process(zeros, muted: [0..<zeros.count]).isEmpty)
        #expect(gate.process(Self.level(frames: 2, rms: 0.01)).count == 1)
    }

    /// After a start under a 30 s mute, the room opens the gate once, then becomes its floor at once: it closes 2 s
    /// later and a minute of the room never opens it again (the zeros would have held the floor at digital silence for
    /// about that minute), while speech 20 dB above the room still opens it.
    @Test func aGateThatStartsMutedLearnsTheRoomAtOnce() {
        var gate = EnergyGate()
        let zeros = [Float](repeating: 0, count: 937 * Self.frame)
        #expect(gate.process(zeros, muted: [0..<zeros.count]).isEmpty)
        let room = gate.process(Self.level(frames: 1_875, rms: 0.01))
        let start = Int64(937 * Self.frame)
        #expect(room == [.opened(keepFrom: start - 32_000), .closed(at: start + Int64((2 + 63) * Self.frame))])
        #expect(gate.process(Self.level(frames: 2, rms: Self.decibels(20))).count == 1)
    }

    /// A run that restarts under a dictation (mutant G4): the restarted gate already heard the room, so 30 s of muted
    /// frames stay out of its floor and a sound 6 dB above the room stays shut.
    @Test func aRestartUnderAMuteKeepsMutedFramesOutOfTheFloor() {
        var gate = Self.settledGate().restarted()
        let zeros = [Float](repeating: 0, count: 937 * Self.frame)
        #expect(gate.process(zeros, muted: [0..<zeros.count]).isEmpty)
        #expect(gate.process(Self.level(frames: 31, rms: Self.decibels(6))).isEmpty)
    }

    /// A new gate learns its room from every frame for about 3 s: a room that gets 18 dB louder in its first
    /// frames opens it once, then becomes its floor within those 3 s, where a floor refreshed only once a second
    /// from the first frame would have stayed open on the room for longer.
    @Test func aNewGateLearnsALouderRoomWithinThreeSeconds() {
        var gate = EnergyGate()
        _ = gate.process(Self.level(frames: 1, rms: 0.01))
        var events = gate.process(Self.level(frames: EnergyGate.learningFrames, rms: Self.decibels(18)))
        events += gate.process(Self.level(frames: 1_875, rms: Self.decibels(18)))
        let closed = events.compactMap { event -> Int64? in if case .closed(let at) = event { at } else { nil } }
        #expect(events.count == 2)
        #expect(closed.allSatisfy { $0 <= Int64(80 * Self.frame) }, "\(events)")
    }

    /// A muted frame is never loud, and an open gate counts it as quiet.
    @Test func aMutedFrameIsQuiet() {
        var gate = Self.settledGate()
        let loud = Self.level(frames: 2, rms: Self.decibels(20))
        #expect(gate.process(loud, muted: [0..<1]).isEmpty)
        #expect(gate.process(loud).count == 1)
        let events = gate.process(Self.level(frames: 63, rms: Self.decibels(20)), muted: [0..<(63 * Self.frame)])
        #expect(events.count == 1)
        #expect(!gate.isOpen)
    }

    /// Muted ranges given across calls land on the right frames, whatever the chunk size.
    @Test func mutedRangesFollowTheChunks() {
        var gate = Self.settledGate()
        let loud = Self.level(frames: 4, rms: Self.decibels(20))
        // The range 100..<200 of the first call mutes the first frame only, so the gate opens from the second.
        #expect(gate.process(Array(loud[0..<700]), muted: [100..<200]).isEmpty)
        #expect(gate.process(Array(loud[700...])) == [.opened(keepFrom: Int64(312 * Self.frame + Self.frame) - 32_000)])
    }

    /// A restarted gate keeps the floor, so a run that begins in speech still opens, and its positions restart.
    @Test func aRestartedGateKeepsTheFloor() {
        let gate = Self.settledGate()
        var restarted = gate.restarted()
        #expect(!restarted.isOpen)
        #expect(restarted.process(Self.level(frames: 31, rms: Self.decibels(6))).isEmpty)
        var again = gate.restarted()
        #expect(again.process(Self.level(frames: 2, rms: Self.decibels(20))) == [.opened(keepFrom: 0)])
        var fresh = EnergyGate()
        #expect(fresh.process(Self.level(frames: 31, rms: Self.decibels(20))).isEmpty)
    }
}
