import Synchronization
import Testing

@testable import HaloPlatform

/// A probe runner that returns fixed samples and counts its runs (add-meeting-capture D22).
final class FakeProbe: TapProbeRunner {
    private let samples: Mutex<[Float]>
    private let runs = Mutex(0)

    init(samples: [Float]) {
        self.samples = Mutex(samples)
    }

    func run() async throws -> TapProbeReading {
        runs.withLock { $0 += 1 }
        return TapProbeReading(samples: samples.withLock { $0 })
    }

    func set(_ new: [Float]) { samples.withLock { $0 = new } }
    var runCount: Int { runs.withLock { $0 } }
}

/// The self-probe's verdict (add-meeting-capture D3): only non-zero samples mean the grant.
@Suite struct TapProbeTests {
    @Test func oneNonZeroSampleIsGranted() async throws {
        var samples = [Float](repeating: 0, count: 48_000)
        samples[31_000] = 0.000_01
        let probe = FakeProbe(samples: samples)
        let reading = try await probe.run()
        #expect(reading.verdict == .granted)
        #expect(reading.nonZeroSamples == 1)
        #expect(TapProbeVerdict(samples: samples) == .granted)
    }

    @Test func allZerosIsNotGranted() async throws {
        let probe = FakeProbe(samples: [Float](repeating: 0, count: 48_000))
        #expect(try await probe.run().verdict == .notGranted)
        #expect(TapProbeVerdict(samples: [Float]()) == .notGranted)
        #expect(TapProbeReading(buffers: 0, nonZeroSamples: 0).verdict == .notGranted)
    }

    @Test func theVerdictRawValuesAreTheProbeFileValues() {
        #expect(TapProbeVerdict.granted.rawValue == "granted")
        #expect(TapProbeVerdict.notGranted.rawValue == "notGranted")
    }
}

/// The in-meeting zeros rule (add-meeting-capture D3): seconds of the Others track, one call per second.
@Suite struct ZerosSignalTests {
    private func feed(
        _ signal: inout ZerosSignal, seconds: Int, allZero: Bool = true, candidate: Bool = true, speech: Bool = true
    ) -> Int {
        (0..<seconds).count { _ in
            signal.observe(duration: 1, allZero: allZero, candidateRunsOutput: candidate, meSpeech: speech)
        }
    }

    @Test func thirtySecondsOfZerosDoNotFire() {
        var signal = ZerosSignal()
        #expect(feed(&signal, seconds: 30) == 0)
        #expect(!signal.fired)
    }

    @Test func sixtySecondsWithACandidateAndSpeechFireOnce() {
        var signal = ZerosSignal()
        #expect(feed(&signal, seconds: 59) == 0)
        #expect(feed(&signal, seconds: 1) == 1)
        #expect(signal.fired)
        #expect(feed(&signal, seconds: 120) == 0)
    }

    @Test func sixtySecondsWithoutSpeechFlagsDoNotFire() {
        var signal = ZerosSignal()
        #expect(feed(&signal, seconds: 90, speech: false) == 0)
    }

    @Test func zerosWhileNoCandidatePlaysDoNotCount() {
        var signal = ZerosSignal()
        #expect(feed(&signal, seconds: 90, candidate: false) == 0)
        #expect(feed(&signal, seconds: 59) == 0)
    }

    @Test func audioRestartsTheCount() {
        var signal = ZerosSignal()
        #expect(feed(&signal, seconds: 50) == 0)
        #expect(feed(&signal, seconds: 1, allZero: false) == 0)
        #expect(feed(&signal, seconds: 50) == 0)
        #expect(feed(&signal, seconds: 10) == 1)
    }
}
