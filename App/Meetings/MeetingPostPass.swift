import Foundation
import HaloCore
import HaloData
import Observation

/// The post-meeting batch pass (add-meeting-capture D11), one meeting at a time in the order queued: each track's
/// kept audio goes to a `meetingRepass` session in 1 s pieces (with the Others track as the echo reference for the
/// Me track's speaker spans, and the bleed-gate spans for VAD gating). The audio is read from the store as it is
/// sent (`MeetingTrackTimeline`), so memory stays flat however long the meeting is. Final segments replace live ones
/// only after all tracks finish. A failure stores `failed` with where the pass stopped and keeps the live segments;
/// Retry and Redo Final Transcript queue the meeting again. A meeting that started recording again (Resume) while its
/// pass ran is left alone, since its own stop queues a new pass.
@MainActor @Observable final class MeetingPostPass {
    /// The meeting whose pass is running.
    private(set) var running: String?
    /// Meetings whose pass asked for echo removal while the canceller was not installed (D10).
    private(set) var echoNotRemoved: Set<String> = []

    /// Reports the result when a meeting has no replacement pass waiting.
    @ObservationIgnored var onFinished: (@MainActor (String, Bool) -> Void)?
    @ObservationIgnored private let store: any MeetingStore
    @ObservationIgnored private let speech: any MeetingSpeech
    @ObservationIgnored private var queue: [String] = []
    @ObservationIgnored private var task: Task<Bool, Never>?
    @ObservationIgnored private var queuedWaiters: [String: [CheckedContinuation<Bool, Never>]] = [:]

    init(store: any MeetingStore, speech: any MeetingSpeech) {
        self.store = store
        self.speech = speech
    }

    /// True when nothing is queued or running.
    var isIdle: Bool { running == nil && queue.isEmpty }

    /// Queues `id` once; the pass starts when the ones before it end.
    func enqueue(_ id: String) {
        if running == id, task?.isCancelled == false { return }
        guard !queue.contains(id) else { return }
        queue.append(id)
        pump()
    }

    /// Queues `id` and returns when its pass ends: true when the final transcript was written.
    func finished(_ id: String) async -> Bool {
        enqueue(id)
        if running == id, let task, !task.isCancelled { return await task.value }
        return await withCheckedContinuation { queuedWaiters[id, default: []].append($0) }
    }

    /// Drops a queued pass and stops a running one (the meeting resumed recording, or was deleted).
    func cancel(_ id: String) {
        if running == id { task?.cancel() }
        guard queue.contains(id) else { return }
        queue.removeAll { $0 == id }
        for waiter in queuedWaiters.removeValue(forKey: id) ?? [] { waiter.resume(returning: false) }
    }

    private func pump() {
        guard task == nil, !queue.isEmpty else { return }
        let id = queue.removeFirst()
        let waiters = queuedWaiters.removeValue(forKey: id) ?? []
        running = id
        task = Task { [weak self] in
            guard let self else {
                for waiter in waiters { waiter.resume(returning: false) }
                return false
            }
            let written = await self.run(id)
            self.running = nil
            self.task = nil
            if !self.queue.contains(id) { self.onFinished?(id, written) }
            for waiter in waiters { waiter.resume(returning: written) }
            self.pump()
            return written
        }
    }

    /// Runs the pass for one meeting; true when its final transcript was written and it is `done`.
    private func run(_ id: String) async -> Bool {
        guard let record = try? await store.meeting(id: id), !Self.isJournaling(record.state), record.trashedAt == nil
        else { return false }
        let language = record.language.flatMap(DictationLanguage.init(rawValue:)) ?? .en
        let tracks: [MeetingTrack: MeetingTrackTimeline]
        do {
            tracks = try await MeetingTrackTimeline.tracks(of: record, store: store)
        } catch {
            await fail(record, stoppedMs: 0, code: "audio")
            return false
        }
        // Both tracks cover the same time, so an Others sample lines up with the Me sample of the same instant.
        let length = tracks.values.map(\.length).max() ?? 0
        let speakers = Self.ranges(record.spans) { $0.reason == .speakers && $0.track != .others }
        let gated = Self.ranges(record.spans) { $0.reason == .bleedGate }
        let started = ContinuousClock.now
        var results: [MeetingTrack: MeetingTranscript] = [:]
        for track in MeetingTrack.allCases {
            guard let timeline = tracks[track] else { continue }
            let reference = track == .me && !speakers.isEmpty ? tracks[.others] : nil
            let sessionID = UUID()
            let request = SpeechSessionRequest(
                sessionID: sessionID, language: language, kind: .meetingRepass, track: track,
                echoReference: reference == nil ? nil : true, speakerRanges: track == .me ? speakers : nil,
                gatedRanges: track == .me && !gated.isEmpty ? gated : nil)
            let transcript: MeetingTranscript
            do {
                _ = try await speech.beginSession(request)
                var offset = 0
                while offset < length {
                    if Task.isCancelled {
                        await speech.cancelSession(sessionID: sessionID)
                        return false
                    }
                    let end = min(length, offset + 16_000)
                    let piece: [Float]
                    let referencePiece: [Float]?
                    do {
                        referencePiece = try await reference?.samples(offset..<end)
                        piece = try await timeline.samples(offset..<end)
                    } catch {
                        await speech.cancelSession(sessionID: sessionID)
                        await fail(record, stoppedMs: offset / 16, code: "audio")
                        return false
                    }
                    if let referencePiece {
                        await speech.appendMeetingReference(sessionID: sessionID, samples: referencePiece)
                    }
                    await speech.appendAudio(sessionID: sessionID, samples: piece)
                    offset = end
                }
                transcript = try await speech.finishMeetingSession(sessionID: sessionID, kind: .meetingRepass)
            } catch let failure as MeetingPassFailure {
                await fail(record, stoppedMs: failure.stoppedMilliseconds, code: Self.code(failure.error))
                return false
            } catch let error as SpeechServiceError {
                await fail(record, stoppedMs: 0, code: Self.code(error))
                return false
            } catch {
                await fail(record, stoppedMs: 0, code: "connection")
                return false
            }
            // A recording, deletion or redaction can supersede the audio this pass read.
            guard !Task.isCancelled, let now = try? await store.meeting(id: id), !Self.isJournaling(now.state),
                now.trashedAt == nil, now.redactionGeneration == record.redactionGeneration
            else { return false }
            results[track] = transcript
        }
        guard !Task.isCancelled else { return false }
        do {
            try await store.commitFinalTranscript(
                id: id, tracks: results, redactionGeneration: record.redactionGeneration)
        } catch StoreError.conflict {
            return false
        } catch {
            await fail(record, stoppedMs: 0, code: "store")
            return false
        }
        if results.values.contains(where: \.echoNotRemoved) {
            echoNotRemoved.insert(id)
        } else {
            echoNotRemoved.remove(id)
        }
        let elapsed = started.duration(to: .now).components
        let ms = elapsed.seconds * 1_000 + elapsed.attoseconds / 1_000_000_000_000_000
        let minutes = (record.durationMs ?? 0) / 60_000
        HaloLog.app.notice("meeting repass ms=\(ms, privacy: .public) audioMinutes=\(minutes, privacy: .public)")
        return true
    }

    private func fail(_ record: MeetingRecord, stoppedMs: Int, code: String) async {
        guard !Task.isCancelled else { return }
        HaloLog.app.notice("meeting repass failed code=\(code, privacy: .public)")
        try? await store.markFinalFailed(
            id: record.id, stoppedMs: stoppedMs, redactionGeneration: record.redactionGeneration)
    }

    private static func isJournaling(_ state: MeetingState) -> Bool {
        state == .recording || state == .paused
    }

    private static func ranges(_ spans: [MeetingSpan], where include: (MeetingSpan) -> Bool) -> [MeetingTimeRange] {
        spans.filter(include).map { MeetingTimeRange(startMilliseconds: $0.startMs, endMilliseconds: $0.endMs) }
    }

    /// The error's case name, never its description (which can carry text).
    static func code(_ error: SpeechServiceError) -> String {
        switch error {
        case .noEngine: "noEngine"
        case .sessionNotFound: "sessionNotFound"
        case .invalidAudio: "invalidAudio"
        case .engineFailed: "engineFailed"
        }
    }
}

/// One track's kept audio on the meeting timeline: recordings at their offsets (a later recording that overlaps an
/// earlier one starts where it ends), zeros between them and after the last. Samples are read from the store a block
/// of frames at a time as the pass asks for them in order, so at most one block (30 s) of a track is in memory.
@MainActor final class MeetingTrackTimeline {
    /// Timeline samples `start..<end` are the recording's samples from `skip` on.
    private struct Piece {
        let recordingID: String
        let start: Int
        let end: Int
        let skip: Int
    }

    private struct Block {
        let recordingID: String
        let first: Int
        let samples: [Float]
    }

    private static let blockFrames = 30
    private static let samplesPerFrame = 16_000

    /// The end of this track's last recording on the meeting timeline, in samples.
    let length: Int
    private let pieces: [Piece]
    private let store: any MeetingStore
    private var block: Block?

    private init(pieces: [Piece], store: any MeetingStore) {
        self.pieces = pieces
        self.store = store
        length = pieces.last?.end ?? 0
    }

    /// Each track that has kept audio, placed as the recordings say. Reads only each recording's last frame, for its
    /// exact length.
    static func tracks(of record: MeetingRecord, store: any MeetingStore) async throws
        -> [MeetingTrack: MeetingTrackTimeline]
    {
        var pieces: [MeetingTrack: [Piece]] = [:]
        for recording in record.recordings where recording.frameCount > 0 {
            let last = try await store.readFrames(
                recordingID: recording.id, first: recording.frameCount - 1, count: 1)
            let count = (recording.frameCount - 1) * samplesPerFrame + last.count
            let start = recording.startOffsetMs * 16
            let cursor = pieces[recording.track]?.last?.end ?? 0
            let begin = max(start, cursor)
            var track = pieces[recording.track] ?? []
            if count > begin - start {
                track.append(
                    Piece(
                        recordingID: recording.id, start: begin, end: begin + count - (begin - start),
                        skip: begin - start))
            }
            pieces[recording.track] = track
        }
        return pieces.mapValues { MeetingTrackTimeline(pieces: $0, store: store) }
    }

    /// The track's samples over `range` of the meeting timeline, zeros where it has no audio.
    func samples(_ range: Range<Int>) async throws -> [Float] {
        var samples = [Float](repeating: 0, count: range.count)
        for piece in pieces where piece.start < range.upperBound && range.lowerBound < piece.end {
            let lower = max(range.lowerBound, piece.start)
            let upper = min(range.upperBound, piece.end)
            let source = (lower - piece.start + piece.skip)..<(upper - piece.start + piece.skip)
            let read = try await recordingSamples(piece, source)
            samples.replaceSubrange((lower - range.lowerBound)..<(upper - range.lowerBound), with: read)
        }
        return samples
    }

    /// The recording's samples over `source`, from the held block or a new one read from its first frame.
    private func recordingSamples(_ piece: Piece, _ source: Range<Int>) async throws -> ArraySlice<Float> {
        let first = source.lowerBound / Self.samplesPerFrame
        if let block, block.recordingID == piece.recordingID, block.first <= first,
            source.upperBound <= (block.first * Self.samplesPerFrame + block.samples.count)
        {
            let base = block.first * Self.samplesPerFrame
            return block.samples[(source.lowerBound - base)..<(source.upperBound - base)]
        }
        let needed = (source.upperBound - 1) / Self.samplesPerFrame + 1 - first
        let read = try await store.readFrames(
            recordingID: piece.recordingID, first: first, count: max(needed, Self.blockFrames))
        let base = first * Self.samplesPerFrame
        guard source.upperBound - base <= read.count else { throw StoreError.invalidAudio }
        block = Block(recordingID: piece.recordingID, first: first, samples: read)
        return read[(source.lowerBound - base)..<(source.upperBound - base)]
    }
}
