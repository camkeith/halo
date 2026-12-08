import Foundation
import HaloCore
import HaloData
import Observation

/// The post-meeting batch pass (add-meeting-capture D11), one meeting at a time in the order queued: each track's
/// kept audio goes to a `meetingRepass` session in 1 s pieces (with the Others track as the echo reference for the
/// Me track's speaker spans, and the bleed-gate spans for VAD gating), and the final segments replace the track's
/// live ones. A failure stores `failed` with where the pass stopped and keeps the live segments; Retry and Redo
/// Final Transcript queue the meeting again. A meeting that started recording again (Resume) while its pass ran is
/// left alone, since its own stop queues a new pass.
@MainActor @Observable final class MeetingPostPass {
    /// The meeting whose pass is running.
    private(set) var running: String?
    /// Meetings whose pass asked for echo removal while the canceller was not installed (D10).
    private(set) var echoNotRemoved: Set<String> = []

    /// Called on the main actor after each pass with the meeting id and whether the final transcript was written.
    @ObservationIgnored var onFinished: (@MainActor (String, Bool) -> Void)?
    @ObservationIgnored private let store: any MeetingStore
    @ObservationIgnored private let speech: any MeetingSpeech
    @ObservationIgnored private var queue: [String] = []
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var waiters: [String: [CheckedContinuation<Bool, Never>]] = [:]

    init(store: any MeetingStore, speech: any MeetingSpeech) {
        self.store = store
        self.speech = speech
    }

    /// True when nothing is queued or running.
    var isIdle: Bool { running == nil && queue.isEmpty }

    /// Queues `id` once; the pass starts when the ones before it end.
    func enqueue(_ id: String) {
        guard running != id, !queue.contains(id) else { return }
        queue.append(id)
        pump()
    }

    /// Queues `id` and returns when its pass ends: true when the final transcript was written.
    func finished(_ id: String) async -> Bool {
        enqueue(id)
        return await withCheckedContinuation { waiters[id, default: []].append($0) }
    }

    /// Drops a queued pass and stops a running one (the meeting resumed recording, or was deleted).
    func cancel(_ id: String) {
        if running == id { task?.cancel() }
        guard queue.contains(id) else { return }
        queue.removeAll { $0 == id }
        resumeWaiters(id, written: false)
    }

    private func resumeWaiters(_ id: String, written: Bool) {
        for waiter in waiters.removeValue(forKey: id) ?? [] { waiter.resume(returning: written) }
    }

    private func pump() {
        guard task == nil, !queue.isEmpty else { return }
        let id = queue.removeFirst()
        running = id
        task = Task { [weak self] in
            guard let self else { return }
            let written = await self.run(id)
            self.running = nil
            self.task = nil
            self.onFinished?(id, written)
            self.resumeWaiters(id, written: written)
            self.pump()
        }
    }

    /// Runs the pass for one meeting; true when its final transcript was written and it is `done`.
    private func run(_ id: String) async -> Bool {
        guard let record = try? await store.meeting(id: id), !Self.isJournaling(record.state), record.trashedAt == nil
        else { return false }
        let language = record.language.flatMap(DictationLanguage.init(rawValue:)) ?? .en
        let tracks: [MeetingTrack: [Float]]
        do {
            tracks = try await audio(of: record)
        } catch {
            await fail(id, stoppedMs: 0, code: "audio")
            return false
        }
        let speakers = Self.ranges(record.spans) { $0.reason == .speakers && $0.track != .others }
        let gated = Self.ranges(record.spans) { $0.reason == .bleedGate }
        let started = ContinuousClock.now
        var echoMissing = false
        for track in MeetingTrack.allCases {
            guard let samples = tracks[track] else { continue }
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
                while offset < samples.count {
                    if Task.isCancelled {
                        await speech.cancelSession(sessionID: sessionID)
                        return false
                    }
                    let end = min(samples.count, offset + 16_000)
                    if let reference {
                        await speech.appendMeetingReference(
                            sessionID: sessionID, samples: Array(reference[offset..<min(reference.count, end)]))
                    }
                    await speech.appendAudio(sessionID: sessionID, samples: Array(samples[offset..<end]))
                    offset = end
                }
                transcript = try await speech.finishMeetingSession(sessionID: sessionID, kind: .meetingRepass)
            } catch let failure as MeetingPassFailure {
                await fail(id, stoppedMs: failure.stoppedMilliseconds, code: Self.code(failure.error))
                return false
            } catch let error as SpeechServiceError {
                await fail(id, stoppedMs: 0, code: Self.code(error))
                return false
            } catch {
                await fail(id, stoppedMs: 0, code: "connection")
                return false
            }
            // Resume reopened the meeting while this track decoded (its next stop queues a new pass), or it was
            // deleted.
            guard !Task.isCancelled, let now = try? await store.meeting(id: id), !Self.isJournaling(now.state),
                now.trashedAt == nil
            else { return false }
            let drafts = transcript.segments.map {
                MeetingSegmentDraft(
                    startMs: $0.startMilliseconds, endMs: $0.endMilliseconds, text: $0.text, gated: $0.gated)
            }
            do {
                try await store.replaceSegments(
                    meetingID: id, track: track, with: drafts, engine: transcript.engine.rawValue,
                    ms: transcript.decodeMilliseconds)
            } catch {
                await fail(id, stoppedMs: 0, code: "store")
                return false
            }
            echoMissing = echoMissing || transcript.echoNotRemoved
        }
        if echoMissing { echoNotRemoved.insert(id) } else { echoNotRemoved.remove(id) }
        // The store refuses `done` if Resume reopened the meeting after the last check.
        guard !Task.isCancelled else { return false }
        do {
            try await store.markFinalDone(id: id)
        } catch {
            return false
        }
        let elapsed = started.duration(to: .now).components
        let ms = elapsed.seconds * 1_000 + elapsed.attoseconds / 1_000_000_000_000_000
        let minutes = (record.durationMs ?? 0) / 60_000
        HaloLog.app.notice("meeting repass ms=\(ms, privacy: .public) audioMinutes=\(minutes, privacy: .public)")
        return true
    }

    /// Each track's kept audio on the meeting timeline: recordings at their offsets, zeros between them.
    private func audio(of record: MeetingRecord) async throws -> [MeetingTrack: [Float]] {
        var tracks: [MeetingTrack: [Float]] = [:]
        for recording in record.recordings where recording.frameCount > 0 {
            let samples = try await store.readSamples(recordingID: recording.id)
            let start = recording.startOffsetMs * 16
            var track = tracks[recording.track] ?? []
            if track.count < start { track += repeatElement(0, count: start - track.count) }
            let overlap = track.count - start
            track += samples.dropFirst(overlap)
            tracks[recording.track] = track
        }
        // Both tracks cover the same time, so an Others sample lines up with the Me sample of the same instant.
        let length = tracks.values.map(\.count).max() ?? 0
        for track in tracks.keys where tracks[track]!.count < length {
            tracks[track]! += repeatElement(0, count: length - tracks[track]!.count)
        }
        return tracks
    }

    private func fail(_ id: String, stoppedMs: Int, code: String) async {
        HaloLog.app.notice("meeting repass failed code=\(code, privacy: .public)")
        try? await store.markFinalFailed(id: id, stoppedMs: stoppedMs)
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
