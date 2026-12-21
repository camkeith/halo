import Foundation
import HaloCore
import Testing

@testable import HaloPlatform

/// Auditor's attack tests for Always-on's recorder (add-always-on 3.3). Each test states the behavior the spec and
/// D6 promise; a failing test is a finding.
@Suite struct AlwaysOnRecorderAttackTests {
    typealias T = AlwaysOnRecorderTests
    static let rate = 16_000

    static func cancelled(_ id: UUID) -> DictationSignal {
        .settled(sessionID: id, outcome: .cancelled, endToInsertMilliseconds: nil, engine: nil)
    }

    /// Nonzero samples of `samples[range]`.
    static func leaked(_ samples: [Float], _ range: Range<Int>) -> Int {
        let upper = min(range.upperBound, samples.count)
        guard range.lowerBound < upper else { return 0 }
        return samples[range.lowerBound..<upper].filter { $0 != 0 }.count
    }

    // MARK: Late key-down (builder doubt 7)

    /// The key-down signal reaches the recorder 100 ms after its instant, just after the second that holds it was
    /// assembled and journaled inside an open piece.
    @Test func aLateKeyDownInsideAPieceStillZeroesTheDictation() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(10)
        rig.tape.quiet(40)
        try await rig.recorder.start()
        await rig.play(0..<15)
        let id = UUID()
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(14.9)), at: T.host(14.9))
        await rig.recorder.dictation(Self.cancelled(id), at: T.host(16.25))
        await rig.play(15..<60)
        let samples = await rig.sink.pieces.first?.samples ?? []
        let zeroStart = Int(6.9 * Double(Self.rate))
        let zeroEnd = Int(8.25 * Double(Self.rate))
        let leaked = Self.leaked(samples, zeroStart..<zeroEnd)
        #expect(leaked == 0, "dictated samples written to the conversation: \(leaked)")
    }

    /// The same, while the detector's reply for that second has not come yet: nothing was journaled, so the
    /// recorder could still zero it.
    @Test func aLateKeyDownBeforeTheReplyStillZeroesTheDictation() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(10)
        rig.tape.quiet(40)
        try await rig.recorder.start()
        await rig.play(0..<14)
        await rig.detector.hold()
        await rig.play(14..<15, settle: false)
        let id = UUID()
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(14.9)), at: T.host(14.9))
        await rig.detector.release()
        await rig.recorder.settled()
        await rig.recorder.dictation(Self.cancelled(id), at: T.host(16.25))
        await rig.play(15..<60)
        let samples = await rig.sink.pieces.first?.samples ?? []
        let leaked = Self.leaked(samples, Int(6.9 * Double(Self.rate))..<Int(8.25 * Double(Self.rate)))
        #expect(leaked == 0, "dictated samples written to the conversation: \(leaked)")
    }

    /// In a quiet room, the owner presses the dictation key at 14.7 s and speaks at once; the key-down reaches the
    /// recorder 300 ms late. Nothing of the dictation may reach the sink, and it must not open a conversation.
    @Test func aLateKeyDownInAQuietRoomStoresNothing() async throws {
        var rig = T.Rig()
        rig.tape.quiet(14)
        rig.tape.burst(at: 11_200)
        rig.tape.speech(5)
        rig.tape.quiet(40)
        try await rig.recorder.start()
        await rig.play(0..<15)
        let id = UUID()
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(14.7)), at: T.host(14.7))
        await rig.recorder.dictation(Self.cancelled(id), at: T.host(20))
        await rig.play(15..<60)
        let pieces = await rig.sink.pieces
        let leaked = pieces.reduce(0) { $0 + Self.leaked($1.samples, 0..<$1.samples.count) }
        #expect(pieces.isEmpty, "a dictation opened \(pieces.count) piece(s) holding \(leaked) nonzero samples")
    }

    // MARK: Clock drift between samples and host time

    /// The input's clock runs 50 ppm slow against host time, as a USB microphone's can. After two hours of a quiet
    /// room the owner dictates; the hub stamps every chunk with its true host time. The dictation must be zero.
    @Test func aDictationAfterTwoHoursOfDriftIsStillZero() async throws {
        let rig = T.Rig()
        try await rig.recorder.start()
        let drift = 1.000_05
        func host(_ sample: Int) -> UInt64 { T.host(Double(sample) / Double(Self.rate) * drift) }
        let quietSeconds = 7_200
        let quiet = rig.tape.second(1)
        for second in 0..<quietSeconds {
            await rig.recorder.ingest(TimedChunk(samples: quiet, hostTime: host(second * Self.rate)))
        }
        await rig.recorder.settled()
        // The owner speaks from sample `start` (a whole second) and dictates exactly that span.
        let start = quietSeconds * Self.rate
        let id = UUID()
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: host(start)), at: host(start))
        let tone = T.Tape.toneTable
        for second in 0..<6 {
            await rig.recorder.ingest(TimedChunk(samples: tone, hostTime: host(start + second * Self.rate)))
            await rig.recorder.settled()
        }
        await rig.recorder.dictation(Self.cancelled(id), at: host(start + 6 * Self.rate))
        for second in 6..<45 {
            await rig.recorder.ingest(TimedChunk(samples: quiet, hostTime: host(start + second * Self.rate)))
            await rig.recorder.settled()
        }
        let pieces = await rig.sink.pieces
        let leaked = pieces.reduce(0) { $0 + Self.leaked($1.samples, 0..<$1.samples.count) }
        // Faint noise around it may be kept; the tone (0.3 peak) is the dictation.
        let loud = pieces.reduce(0) { $0 + $1.samples.filter { abs($0) > 0.01 }.count }
        #expect(loud == 0, "dictated samples written after drift: \(loud) (nonzero \(leaked))")
    }

    /// The same drift, then Off in the middle of speech: nothing heard after the click may be written.
    @Test func stopAfterTwoHoursOfDriftWritesNothingLater() async throws {
        let rig = T.Rig()
        try await rig.recorder.start()
        let drift = 1.000_05
        func host(_ sample: Int) -> UInt64 { T.host(Double(sample) / Double(Self.rate) * drift) }
        let quietSeconds = 7_200
        let quiet = rig.tape.second(1)
        for second in 0..<quietSeconds {
            await rig.recorder.ingest(TimedChunk(samples: quiet, hostTime: host(second * Self.rate)))
        }
        await rig.recorder.settled()
        let start = quietSeconds * Self.rate
        let tone = T.Tape.toneTable
        for second in 0..<4 {
            await rig.recorder.ingest(TimedChunk(samples: tone, hostTime: host(start + second * Self.rate)))
            await rig.recorder.settled()
        }
        await rig.detector.hold()
        await rig.recorder.ingest(TimedChunk(samples: tone, hostTime: host(start + 4 * Self.rate)))
        await rig.recorder.ingest(
            TimedChunk(samples: Array(tone.prefix(12_000)), hostTime: host(start + 5 * Self.rate)))
        // The click: true sample start + 5.25 s, at its true host time.
        let cut = start + 5 * Self.rate + 4_000
        await rig.recorder.stop(at: host(cut))
        await rig.detector.release()
        let piece = await rig.sink.pieces.first
        let offset = (piece?.offset ?? 0)
        let conversationHost = await rig.sink.conversations.first ?? 0
        // Sample index of the piece's first sample in the run, from the run start at host(0) without drift.
        // Head 3399c061c anchors to true host times, so the conversation's host maps back through the drift.
        let seconds = (Double(conversationHost) - Double(T.base)) / 1e9 / drift
        let firstSample = Int((seconds * Double(Self.rate)).rounded()) + offset
        let samples = piece?.samples ?? []
        #expect(!samples.isEmpty)
        let afterCut = max(0, cut - firstSample)
        let leaked = Self.leaked(samples, min(afterCut, samples.count)..<samples.count)
        #expect(leaked == 0, "samples after the click written: \(leaked)")
    }

    // MARK: Second edges and discontinuities

    @Test func aDictationOnExactSecondEdgesIsZeroToTheSample() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(10)
        rig.tape.quiet(40)
        try await rig.recorder.start()
        await rig.play(0..<14)
        let id = UUID()
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(14)), at: T.host(14))
        await rig.recorder.dictation(Self.cancelled(id), at: T.host(16))
        await rig.play(14..<60)
        let samples = await rig.sink.pieces.first?.samples ?? []
        var expected = rig.expected(seconds: 8...21)
        for index in (6 * Self.rate)..<(8 * Self.rate) { expected[index] = 0 }
        #expect(samples == expected)
        #expect(await rig.sink.shape.contains(.dictation(6 * Self.rate, 8 * Self.rate)))
    }

    /// A dictation that ends on a second edge right where the piece's last journaled second ends.
    @Test func aDictationEndingAtThePieceEndIsReported() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(4)
        rig.tape.quiet(40)
        try await rig.recorder.start()
        await rig.play(0..<12)
        let id = UUID()
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(12)), at: T.host(12))
        await rig.recorder.dictation(Self.cancelled(id), at: T.host(14))
        await rig.play(12..<54)
        let shape = await rig.sink.shape
        #expect(shape.contains(.dictation(4 * Self.rate, 6 * Self.rate)))
        let samples = await rig.sink.pieces.first?.samples ?? []
        #expect(Self.leaked(samples, (4 * Self.rate)..<(6 * Self.rate)) == 0)
    }

    /// A device change (discontinuity) in the middle of a dictation: the new run must stay zero until it settles.
    @Test func aDictationAcrossADiscontinuityStaysZero() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(40)
        rig.tape.quiet(40)
        try await rig.recorder.start()
        await rig.play(0..<14)
        let id = UUID()
        // In time: the key-down arrives before second 14 is assembled.
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(14.5)), at: T.host(14.5))
        await rig.play(14..<18)
        // The input is rebuilt; the next chunk comes 1.5 s later with a discontinuity.
        let resumeHost = T.host(19.5)
        await rig.recorder.ingest(
            TimedChunk(samples: T.Tape.toneTable, hostTime: resumeHost, discontinuity: true))
        await rig.recorder.settled()
        await rig.recorder.dictation(Self.cancelled(id), at: T.host(21.5))
        for second in 1..<45 {
            let samples = second < 10 ? T.Tape.toneTable : rig.tape.second(1)
            await rig.recorder.ingest(TimedChunk(samples: samples, hostTime: T.host(19.5 + Double(second))))
            await rig.recorder.settled()
        }
        let pieces = await rig.sink.pieces
        #expect(pieces.count >= 2)
        // Second conversation: run sample 0 is host 19.5; the dictation is muted through host 21.5.
        if let second = pieces.last {
            let runOffset = second.offset
            let conversationStartHost = await rig.sink.conversations.last ?? 0
            let startInRun = Int((Double(conversationStartHost) - Double(resumeHost)) / 1e9 * Double(Self.rate))
            let muteEndInConversation = 2 * Self.rate - startInRun - runOffset
            #expect(Self.leaked(second.samples, 0..<max(0, muteEndInConversation)) == 0)
        }
        let count = pieces[0].samples.count
        #expect(Self.leaked(pieces[0].samples, min(Int(6.5 * Double(Self.rate)), count)..<count) == 0)
    }

    // MARK: Stop (builder doubt 5)

    /// Off while the detector is slow: only the speech and its 2 s tail may be written, never the silence that was
    /// still waiting for flags.
    @Test func stopWithASlowDetectorWritesNoSilenceBeyondTheTail() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech()
        rig.tape.quiet(40)
        try await rig.recorder.start()
        await rig.play(0..<12)
        await rig.detector.hold()
        await rig.play(12..<35, settle: false)
        await rig.recorder.stop(at: T.host(35))
        await rig.detector.release()
        let written = await rig.sink.counts.reduce(0, +)
        #expect(
            written <= (12 - 8 + 1) * Self.rate,
            "seconds written at stop: \(written / Self.rate), speech and tail are 5")
    }

    /// Off in the middle of a dictation: nothing later than the cut, and the dictation is zero up to it.
    @Test func stopDuringADictationWritesZerosOnly() async throws {
        var rig = T.Rig()
        rig.tape.quiet(10)
        rig.tape.speech(10)
        try await rig.recorder.start()
        await rig.play(0..<14)
        let id = UUID()
        await rig.recorder.dictation(.keyDown(sessionID: id, uptimeNanoseconds: T.host(14.5)), at: T.host(14.5))
        await rig.detector.hold()
        await rig.play(14..<16, settle: false)
        await rig.play(16..<17, chunk: 8_000, settle: false)
        await rig.recorder.stop(at: T.host(16.25))
        await rig.detector.release()
        let samples = await rig.sink.pieces.first?.samples ?? []
        #expect(Self.leaked(samples, min(Int(6.5 * Double(Self.rate)), samples.count)..<samples.count) == 0)
        #expect(samples.count <= (16 - 8 + 1) * Self.rate)
    }

    // MARK: Long speech and long silence

    /// 70 minutes of speech: every second in exactly one piece, no second twice.
    @Test func seventyMinutesOfSpeechKeepEverySecondOnce() async throws {
        var rig = T.Rig()
        rig.tape.quiet(5)
        rig.tape.speech(4_200)
        rig.tape.quiet(40)
        await rig.sink.setKeepsSamples(false)
        await rig.detector.setRecords(false)
        try await rig.recorder.start()
        await rig.play(0..<rig.tape.seconds.count)
        let shape = await rig.sink.shape
        let conversations = shape.filter { if case .conversation = $0 { true } else { false } }.count
        #expect(conversations == 3)
        let counts = await rig.sink.counts
        // From the 2 s lead at 3 through the 2 s tail at 4206.
        #expect(counts.reduce(0, +) == (4_206 - 3 + 1) * Self.rate)
    }
}
