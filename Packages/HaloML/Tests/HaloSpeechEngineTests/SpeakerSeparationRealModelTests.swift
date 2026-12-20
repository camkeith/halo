import FluidAudio
import Foundation
import HaloCore
import Testing

@testable import HaloSpeechEngine

/// The installed speaker model on recorded meetings (add-meeting-speakers tasks 1.4 and 1.9). Opt-in only, and an
/// idle-Mac run the lead schedules: `TEST_RUNNER_HALO_MODEL_TESTS=1 TEST_RUNNER_HALO_SPEAKER_EVAL=<folder> make test`.
/// The folder holds `<name>.Mix-Headset.wav` (16 kHz mono 16-bit) and `<name>.rttm` pairs, such as the four AMI
/// meetings; it is never in Git. Reads the installed store, never writes or downloads. Prints one line per result.
@Suite(
    .enabled(
        if: ProcessInfo.processInfo.environment["HALO_MODEL_TESTS"] == "1"
            && ProcessInfo.processInfo.environment["HALO_SPEAKER_EVAL"] != nil),
    .serialized)
struct SpeakerSeparationRealModelTests {
    static let folder = URL(filePath: ProcessInfo.processInfo.environment["HALO_SPEAKER_EVAL"] ?? "/nonexistent")

    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    /// The meetings in the folder: name, samples, reference turns (speaker, start ms, end ms).
    static func meetings() throws -> [(name: String, samples: [Int16], reference: [(String, Int, Int)])] {
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { $0.hasSuffix(".Mix-Headset.wav") }.map { String($0.dropLast(".Mix-Headset.wav".count)) }.sorted()
        guard !names.isEmpty else { throw Failure(description: "no <name>.Mix-Headset.wav in \(folder.path)") }
        return try names.map { name in
            let wav = try Data(contentsOf: folder.appending(path: "\(name).Mix-Headset.wav"))
            let rttm = try String(contentsOf: folder.appending(path: "\(name).rttm"), encoding: .utf8)
            return (name, try pcm16(wav), reference(rttm))
        }
    }

    /// The data chunk of a 16 kHz mono 16-bit PCM WAV file.
    static func pcm16(_ data: Data) throws -> [Int16] {
        var offset = 12
        while offset + 8 <= data.count {
            let id = String(decoding: data[offset..<offset + 4], as: UTF8.self)
            let size = Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset + 4, as: UInt32.self) })
            if id == "fmt " {
                let format = data.withUnsafeBytes { raw in
                    (
                        raw.loadUnaligned(fromByteOffset: offset + 10, as: UInt16.self),
                        raw.loadUnaligned(fromByteOffset: offset + 12, as: UInt32.self),
                        raw.loadUnaligned(fromByteOffset: offset + 22, as: UInt16.self)
                    )
                }
                guard format == (1, 16_000, 16) else { throw Failure(description: "not 16 kHz mono 16-bit: \(format)") }
            }
            if id == "data" {
                let end = min(data.count, offset + 8 + size)
                return data[(offset + 8)..<end].withUnsafeBytes { raw in
                    (0..<(raw.count / 2)).map {
                        Int16(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self))
                    }
                }
            }
            offset += 8 + size + size % 2
        }
        throw Failure(description: "no data chunk")
    }

    static func reference(_ rttm: String) -> [(String, Int, Int)] {
        rttm.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: " ", omittingEmptySubsequences: true)
            guard fields.count >= 8, fields[0] == "SPEAKER", let start = Double(fields[3]),
                let length = Double(fields[4])
            else { return nil }
            return (String(fields[7]), Int(start * 1_000), Int((start + length) * 1_000))
        }
    }

    static func separator() async throws -> SpeakerSeparator {
        let spec = HaloCore.ModelRegistry.speakerSeparation
        let directory = ModelStoreLocation.installDirectory(for: spec, root: ModelStoreLocation.defaultRoot())
        guard FileManager.default.fileExists(atPath: directory.path) else {
            throw Failure(description: "the speaker model is not installed; the owner downloads it by hand")
        }
        try ModelVerifier.verify(spec, in: directory)
        guard let separator = try await SpeakerSeparator.liveLoader(directory) as? SpeakerSeparator else {
            throw Failure(description: "the live loader returned another type")
        }
        return separator
    }

    static func peakResidentMegabytes() -> Int {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Int(usage.ru_maxrss) / (1_024 * 1_024)
    }

    /// Task 1.4: a dictation session opened in the middle of a run pauses it, and the turns equal those of a run
    /// without a pause.
    @Test func aPausedRunGivesTheSameTurns() async throws {
        let separator = try await Self.separator()
        let samples = Array(try Self.meetings()[0].samples.prefix(120 * SpeechAudioFormat.sampleRate))
        let free = try await separator.turns(in: samples, gate: SeparationGate(openSessions: { 0 }))
        let start = ContinuousClock.now
        let gate = SeparationGate(openSessions: {
            let elapsed = ContinuousClock.now - start
            return elapsed > .milliseconds(200) && elapsed < .milliseconds(2_200) ? 1 : 0
        })
        let paused = try await separator.turns(in: samples, gate: gate)
        print("SpeakerSeparationRealModelTests: pause pausedMs=\(gate.pausedMilliseconds) turns=\(free.count)")
        #expect(gate.pausedMilliseconds >= 2_000)
        #expect(paused == free)
    }

    /// Task 1.9: speakers found and the share of words whose speaker differs from the reference at the word's middle,
    /// after the best one to one mapping; seconds, clustering seconds and peak memory.
    @Test func wordSpeakerErrorOnEachMeeting() async throws {
        let separator = try await Self.separator()
        let runner = try RealModelTests.runner(await RealModelTests.ultra.value, .ultra)
        for meeting in try Self.meetings() {
            let clock = ContinuousClock()
            let floats = meeting.samples.map { Float($0) / 32_768 }
            var words: [TimedWord] = []
            var start = 0
            for block in MeetingRepass.plan(floats) {
                var pieces: [[Float]] = []
                var starts: [Int] = []
                for end in block {
                    pieces.append(Array(floats[start..<end]))
                    starts.append(start * 1_000 / SpeechAudioFormat.sampleRate)
                    start = end
                }
                for (decoded, offset) in zip(try await runner.transcribePieces(pieces, language: .en), starts) {
                    words += decoded.map {
                        TimedWord(
                            text: $0.text, startMilliseconds: $0.startMilliseconds + offset,
                            endMilliseconds: $0.endMilliseconds + offset)
                    }
                }
            }
            let began = clock.now
            let manager = OfflineDiarizerManager(config: SpeakerSeparator.configuration)
            manager.initialize(models: separator.models)
            let prepared = try await manager.prepare(
                audioSource: PausingSampleSource(samples: meeting.samples, gate: SeparationGate(openSessions: { 0 })))
            let clusterBegan = clock.now
            let result = try manager.cluster(prepared)
            let clusterSeconds = (clock.now - clusterBegan) / .seconds(1)
            let seconds = (clock.now - began) / .seconds(1)
            let turns = SpeakerSeparator.turns(
                from: result.segments.map {
                    (speaker: $0.speakerId, start: $0.startTimeSeconds, end: $0.endTimeSeconds)
                })
            let speakers = SpeakerAlignment.speakers(for: words, turns: turns)
            let error = Self.wordError(words: words, speakers: speakers, reference: meeting.reference)
            let found = Set(turns.map(\.speaker)).count
            let truth = Set(meeting.reference.map(\.0)).count
            print(
                "SpeakerSeparationRealModelTests: \(meeting.name) speakersFound=\(found) reference=\(truth) words=\(error.scored) wrongShare=\(String(format: "%.4f", error.share)) unplaced=\(error.unplaced) seconds=\(String(format: "%.1f", seconds)) clusterSeconds=\(String(format: "%.2f", clusterSeconds)) peakResidentMB=\(Self.peakResidentMegabytes()) on \(RealModelTests.machine())"
            )
            if ["ES2004a", "EN2002a"].contains(meeting.name) { #expect(error.share <= 0.06) }
        }
    }

    /// Seconds, clustering seconds and peak memory for a 60 minute and a 4 hour track, built by repeating the
    /// meetings' audio.
    @Test func timeAndMemoryForOneAndFourHours() async throws {
        let separator = try await Self.separator()
        let all = try Self.meetings().flatMap(\.samples)
        for minutes in [60, 240] {
            let count = minutes * 60 * SpeechAudioFormat.sampleRate
            var track: [Int16] = []
            track.reserveCapacity(count)
            while track.count < count { track += all.prefix(count - track.count) }
            let clock = ContinuousClock()
            let began = clock.now
            let manager = OfflineDiarizerManager(config: SpeakerSeparator.configuration)
            manager.initialize(models: separator.models)
            let prepared = try await manager.prepare(
                audioSource: PausingSampleSource(samples: track, gate: SeparationGate(openSessions: { 0 })))
            let clusterBegan = clock.now
            let result = try manager.cluster(prepared)
            print(
                "SpeakerSeparationRealModelTests: \(minutes) min seconds=\(String(format: "%.1f", (clock.now - began) / .seconds(1))) clusterSeconds=\(String(format: "%.2f", (clock.now - clusterBegan) / .seconds(1))) speakers=\(Set(result.segments.map(\.speakerId)).count) peakResidentMB=\(Self.peakResidentMegabytes()) on \(RealModelTests.machine())"
            )
        }
    }

    /// Each word's reference speaker is the one speaking at its middle (words with none or with two are not
    /// scored); the hypothesis speakers are mapped one to one onto the reference to match the most words. An unplaced
    /// word counts as wrong.
    static func wordError(
        words: [TimedWord], speakers: [Int?], reference: [(String, Int, Int)]
    ) -> (share: Double, scored: Int, unplaced: Int) {
        var pairs: [(hypothesis: Int?, reference: String)] = []
        for (word, speaker) in zip(words, speakers) {
            let middle = (word.startMilliseconds + word.endMilliseconds) / 2
            let active = Set(reference.filter { $0.1 <= middle && middle < $0.2 }.map(\.0))
            guard active.count == 1, let truth = active.first else { continue }
            pairs.append((speaker, truth))
        }
        let hypotheses = Array(Set(pairs.compactMap(\.hypothesis))).sorted()
        let truths = Array(Set(pairs.map(\.reference))).sorted()
        var counts: [Int: [String: Int]] = [:]
        for pair in pairs {
            if let hypothesis = pair.hypothesis { counts[hypothesis, default: [:]][pair.reference, default: 0] += 1 }
        }
        // Small sets: try every assignment of hypotheses to distinct references.
        func best(_ index: Int, _ used: Set<String>) -> Int {
            guard index < hypotheses.count else { return 0 }
            var top = best(index + 1, used)
            for truth in truths where !used.contains(truth) {
                top = max(top, (counts[hypotheses[index]]?[truth] ?? 0) + best(index + 1, used.union([truth])))
            }
            return top
        }
        let matched = best(0, [])
        let unplaced = pairs.filter { $0.hypothesis == nil }.count
        return (pairs.isEmpty ? 0 : Double(pairs.count - matched) / Double(pairs.count), pairs.count, unplaced)
    }

}

/// The eval's scoring, which runs without models.
@Suite struct SpeakerEvalScoringTests {
    @Test func wordErrorMapsSpeakersOneToOne() {
        let words = (0..<6).map {
            TimedWord(text: "w", startMilliseconds: $0 * 1_000, endMilliseconds: $0 * 1_000 + 500)
        }
        let reference = [("Jon", 0, 3_000), ("Cameron", 3_000, 6_000)]
        let result = SpeakerSeparationRealModelTests.wordError(
            words: words, speakers: [1, 1, 0, 0, 0, nil], reference: reference)
        #expect(result.scored == 6)
        #expect(result.unplaced == 1)
        #expect(abs(result.share - 2.0 / 6) < 1e-9)
    }
}
