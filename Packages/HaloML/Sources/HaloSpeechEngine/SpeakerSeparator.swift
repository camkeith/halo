// Speaker separation for the final meeting pass (add-meeting-speakers D1 to D3, D12). The only file that calls
// FluidAudio's offline diarizer. It loads the four models with `MLModel(contentsOf:)` from the verified install and
// builds `OfflineDiarizerModels` with its memberwise initializer, so no FluidAudio download path runs (lint guard 18).
@preconcurrency import CoreML
import FluidAudio
import Foundation
import HaloCore
import os

/// One stretch of one speaker, in milliseconds on the track (add-meeting-speakers D4).
public struct SpeakerTurn: Sendable, Equatable {
    /// Numbered from 0 in order of first speech.
    public var speaker: Int
    public var start: Int
    public var end: Int

    public init(speaker: Int, start: Int, end: Int) {
        self.speaker = speaker
        self.start = start
        self.end = end
    }
}

/// Holds every read of a separation run while a dictation or live meeting is open, and for one second after the last
/// one closed (add-meeting-speakers D3), so the run gives way without losing work. The model load waits the same way
/// first (`clear()`), so no part of a run starts while a session is open. It polls in 50 ms steps. A cancel (or the
/// run's task being cancelled) makes the next read, or the one waiting, throw `CancellationError`.
public final class SeparationGate: Sendable {
    static let step: Duration = .milliseconds(50)
    static let afterLastSession: Duration = .seconds(1)

    private struct State {
        var cancelled = false
        var lastSeenOpen: ContinuousClock.Instant?
        var paused: Duration = .zero
    }

    private let openSessions: @Sendable () -> Int
    private let lastClosed: @Sendable () -> ContinuousClock.Instant?
    private let now: @Sendable () -> ContinuousClock.Instant
    private let sleep: @Sendable (Duration) -> Void
    private let pause: @Sendable (Duration) async throws -> Void
    private let state = OSAllocatedUnfairLock(initialState: State())

    /// `openSessions` counts the open dictation and live meeting sessions; `lastClosed` is when the last of them
    /// closed. Tests inject `now`, `sleep` (the reads' blocking wait) and `pause` (the load's wait).
    init(
        openSessions: @escaping @Sendable () -> Int,
        lastClosed: @escaping @Sendable () -> ContinuousClock.Instant? = { nil },
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
        sleep: @escaping @Sendable (Duration) -> Void = { Thread.sleep(forTimeInterval: $0 / .seconds(1)) },
        pause: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.openSessions = openSessions
        self.lastClosed = lastClosed
        self.now = now
        self.sleep = sleep
        self.pause = pause
    }

    /// Stops the run at its next read, also while a read waits.
    func cancel() {
        state.withLock { $0.cancelled = true }
    }

    var isCancelled: Bool { state.withLock { $0.cancelled } }

    /// How long reads waited in total, for the log line.
    var pausedMilliseconds: Int { state.withLock { Int($0.paused / .milliseconds(1)) } }

    /// Returns once nothing holds the run; blocks the calling thread meanwhile, which is why the run has its own
    /// threads (`SeparationExecutor`).
    func waitUntilClear() throws {
        while let time = try heldSince() {
            sleep(Self.step)
            record(since: time)
        }
    }

    /// The same wait without blocking a thread, for the model load, which runs on the pass's actor before the run's
    /// own threads exist; a cancel during it throws.
    func clear() async throws {
        while let time = try heldSince() {
            try await pause(Self.step)
            record(since: time)
        }
    }

    /// The time of this check when something holds the run, nil when nothing does; throws once cancelled.
    private func heldSince() throws -> ContinuousClock.Instant? {
        if isCancelled || Task.isCancelled { throw CancellationError() }
        let time = now()
        let open = openSessions()
        let lastSeen = state.withLock { state -> ContinuousClock.Instant? in
            if open > 0 { state.lastSeenOpen = time }
            return state.lastSeenOpen
        }
        let last = [lastClosed(), lastSeen].compactMap { $0 }.max()
        let held = open > 0 || last.map { time - $0 < Self.afterLastSession } == true
        return held ? time : nil
    }

    private func record(since time: ContinuousClock.Instant) {
        let waited = now() - time
        state.withLock { $0.paused += waited }
    }
}

/// The run's own threads (add-meeting-speakers D3): a concurrent queue at `.utility`. A read that waits in the gate
/// blocks one of these threads, never one of Swift's shared pool.
final class SeparationExecutor: TaskExecutor {
    static let label = "io.github.camkeith.halo.speakers"
    let queue = DispatchQueue(label: SeparationExecutor.label, qos: .utility, attributes: .concurrent)

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        let executor = asUnownedTaskExecutor()
        queue.async(qos: .utility, flags: .enforceQoS) { job.runSynchronously(on: executor) }
    }
}

/// The track as FluidAudio reads it: 16-bit samples converted to Float on each read, after the gate lets the read
/// through. Reads outside the track copy only what exists, as FluidAudio's own array source does.
final class PausingSampleSource: AudioSampleSource {
    private let samples: [Int16]
    private let gate: SeparationGate

    init(samples: [Int16], gate: SeparationGate) {
        self.samples = samples
        self.gate = gate
    }

    var sampleCount: Int { samples.count }

    func copySamples(into destination: UnsafeMutablePointer<Float>, offset: Int, count: Int) throws {
        guard count > 0 else { return }
        try gate.waitUntilClear()
        let start = max(0, offset)
        guard start < samples.count else { return }
        let available = min(samples.count - start, count)
        let scale = Float(1) / 32_768
        samples.withUnsafeBufferPointer { source in
            for index in 0..<available { destination[index] = Float(source[start + index]) * scale }
        }
    }
}

/// FluidAudio's offline pipeline over one track: segmentation batch size 8 and one speaker at a time, otherwise its
/// defaults (add-meeting-speakers D3, D6). The models stay loaded only as long as this value lives.
public struct SpeakerSeparator: SpeakerSeparation {
    let models: OfflineDiarizerModels

    static let segmentationModel = "Segmentation.mlmodelc"
    static let fbankModel = "FBank.mlmodelc"
    static let embeddingModel = "Embedding.mlmodelc"
    static let pldaRhoModel = "PldaRho.mlmodelc"
    static let pldaParameters = "plda-parameters.json"

    /// Loads from a verified install only: segmentation, fbank and PLDA on the CPU, the embedding model on the CPU
    /// and Neural Engine; never `.all` (D3).
    public static let liveLoader: SpeakerSeparationLoader = { directory in
        let start = ContinuousClock.now
        func load(_ name: String, _ units: MLComputeUnits) throws -> MLModel {
            let configuration = MLModelConfiguration()
            configuration.computeUnits = units
            return try MLModel(contentsOf: directory.appending(path: name), configuration: configuration)
        }
        let psi = try pldaPsi(from: Data(contentsOf: directory.appending(path: pldaParameters)))
        let models = OfflineDiarizerModels(
            segmentationModel: try load(segmentationModel, .cpuOnly),
            fbankModel: try load(fbankModel, .cpuOnly),
            embeddingModel: try load(embeddingModel, .cpuAndNeuralEngine),
            pldaRhoModel: try load(pldaRhoModel, .cpuOnly),
            pldaPsi: psi,
            compilationDuration: Double((ContinuousClock.now - start) / .milliseconds(1)) / 1_000)
        return SpeakerSeparator(models: models)
    }

    static var configuration: OfflineDiarizerConfig {
        var config = OfflineDiarizerConfig.default
        config.segmentation.batchSize = 8
        config.postProcessing.exclusiveSegments = true
        return config
    }

    public func turns(in samples: [Int16], gate: SeparationGate) async throws -> [SpeakerTurn] {
        guard !samples.isEmpty else { return [] }
        let source = PausingSampleSource(samples: samples, gate: gate)
        let models = models
        return try await withTaskExecutorPreference(SeparationExecutor()) {
            let manager = OfflineDiarizerManager(config: Self.configuration)
            manager.initialize(models: models)
            do {
                let result = try await manager.process(audioSource: source, audioLoadingSeconds: 0)
                if gate.isCancelled { throw CancellationError() }
                return Self.turns(
                    from: result.segments.map {
                        (speaker: $0.speakerId, start: $0.startTimeSeconds, end: $0.endTimeSeconds)
                    })
            } catch OfflineDiarizationError.noSpeechDetected {
                return []
            }
        }
    }

    /// FluidAudio's segments as turns: speaker ids become indexes by first speech, times become milliseconds, and a
    /// segment with a time that is not finite, negative or not after its start is dropped. Sorted by start.
    static func turns(from segments: [(speaker: String, start: Float, end: Float)]) -> [SpeakerTurn] {
        let valid = segments.filter { $0.start.isFinite && $0.end.isFinite && $0.start >= 0 && $0.end > $0.start }
            .sorted { $0.start < $1.start }
        var indexes: [String: Int] = [:]
        return valid.compactMap { segment in
            let start = Int((Double(segment.start) * 1_000).rounded())
            let end = Int((Double(segment.end) * 1_000).rounded())
            guard end > start else { return nil }
            let index = indexes[segment.speaker] ?? indexes.count
            indexes[segment.speaker] = index
            return SpeakerTurn(speaker: index, start: start, end: end)
        }
    }

    /// The PLDA `psi` vector from `plda-parameters.json`: `tensors.psi.data_base64`, little-endian Float32.
    static func pldaPsi(from data: Data) throws -> [Double] {
        struct File: Decodable {
            struct Tensors: Decodable { let psi: Tensor }
            struct Tensor: Decodable {
                let dataBase64: String
                enum CodingKeys: String, CodingKey { case dataBase64 = "data_base64" }
            }
            let tensors: Tensors
        }
        let file = try JSONDecoder().decode(File.self, from: data)
        guard let bytes = Data(base64Encoded: file.tensors.psi.dataBase64, options: .ignoreUnknownCharacters),
            !bytes.isEmpty, bytes.count.isMultiple(of: 4)
        else { throw SpeechServiceError.engineFailed(description: "plda parameters") }
        return stride(from: 0, to: bytes.count, by: 4).map { offset in
            let bits = bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) }
            return Double(Float(bitPattern: UInt32(littleEndian: bits)))
        }
    }
}
