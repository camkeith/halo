import Foundation
import HaloCore
import Testing

@testable import HaloSpeechEngine

/// The per-session voice gate and Silero's local loading (add-meeting-capture D10).
@Suite(.timeLimit(.minutes(1))) struct VoiceGateTests {
    @Test func flagsFromContiguousWindows() async throws {
        let voice = FakeVoice()
        let gate = VoiceGate(stream: await voice.makeStream())
        var windows: [VoiceGate.Window] = []
        for _ in 0..<3 {
            windows += try await gate.append([Float](repeating: 0.5, count: SpeechAudioFormat.sampleRate))
        }
        // 48,000 samples hold 11 complete 4,096-sample windows; the other 2,944 wait for the next append.
        #expect(windows.count == 11)
        #expect(windows.map(\.start) == (0..<11).map { $0 * 4_096 })
        #expect(windows.allSatisfy { $0.speech == true && $0.samples.count == 4_096 })
        #expect(voice.counts.withLock { $0.windows } == 11)
        let rest = await gate.drain()
        #expect(rest.samples.count == 3 * SpeechAudioFormat.sampleRate - 11 * 4_096)
        #expect(rest.start == 11 * 4_096)
        #expect(rest.speech == nil)
    }

    @Test func windowsOutsideTheClassifiedRangeAreNotRun() async throws {
        let voice = FakeVoice()
        let gate = VoiceGate(stream: await voice.makeStream())
        let windows = try await gate.append([Float](repeating: 0.5, count: 5 * 4_096)) { $0 >= 2 * 4_096 }
        #expect(windows.map(\.speech) == [nil, nil, true, true, true])
        #expect(voice.counts.withLock { $0.windows } == 3)
    }

    /// An engine with the fake Ultra ready and the voice loader counting its calls.
    static func engine(
        _ store: FakeStore, voice: MeetingModelLoader<any VoiceActivityDetector>
    ) async throws -> SpeechEngine {
        try await MeetingSessionTests.engine(store: store, runner: FakeRunner(), voice: voice)
    }

    static func flags(_ engine: SpeechEngine) async throws -> [Bool] {
        let request = SpeechSessionRequest(sessionID: UUID(), language: .en, kind: .meetingLive, track: .me)
        guard case .success((_, let session)) = await engine.beginMeetingSession(request) else { throw FakeError() }
        var flags: [Bool] = []
        let second = [Float](repeating: 0.5, count: SpeechAudioFormat.sampleRate)
        for _ in 0..<3 { flags += await session.append(second).speech }
        return flags
    }

    @Test func notInstalledGivesNoFlagsNoErrorAndNoLoad() async throws {
        let store = try FakeStore()
        defer { store.remove() }
        let voice = MeetingModelLoader<any VoiceActivityDetector>(FakeVoice())
        let engine = try await Self.engine(store, voice: voice)
        #expect(try await Self.flags(engine).isEmpty)
        #expect(voice.directories.withLock { $0.isEmpty })
    }

    @Test func installedLoadsOnceFromTheVerifiedDirectory() async throws {
        let store = try FakeStore()
        defer { store.remove() }
        try store.install(store.voiceSpec)
        let voice = MeetingModelLoader<any VoiceActivityDetector>(FakeVoice())
        let engine = try await Self.engine(store, voice: voice)
        #expect(try await Self.flags(engine).count == 11)
        #expect(try await Self.flags(engine).count == 11)
        let directory = ModelStoreLocation.installDirectory(for: store.voiceSpec, root: store.root)
        #expect(voice.directories.withLock { $0 } == [directory])
    }

    @Test func aDamagedInstallIsNotLoaded() async throws {
        let store = try FakeStore()
        defer { store.remove() }
        try store.install(store.voiceSpec)
        let file = ModelStoreLocation.installDirectory(for: store.voiceSpec, root: store.root)
            .appending(path: "parakeet_vocab.json")
        try Data("{ }".utf8).write(to: file)
        let voice = MeetingModelLoader<any VoiceActivityDetector>(FakeVoice())
        let engine = try await Self.engine(store, voice: voice)
        #expect(try await Self.flags(engine).isEmpty)
        #expect(voice.directories.withLock { $0.isEmpty })
    }

    @Test func noDownloadingLoaderInTheSources() throws {
        let sources = URL(filePath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources/HaloSpeechEngine")
        let gate = try String(contentsOf: sources.appending(path: "VoiceGate.swift"), encoding: .utf8)
        #expect(gate.contains("computeUnits = .cpuOnly"))
        #expect(gate.contains("VadConfig(computeUnits: .cpuOnly), vadModel:"))
    }
}
