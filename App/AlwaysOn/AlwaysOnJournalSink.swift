import Darwin
import Foundation
import HaloPlatform
import Synchronization

/// What a conversation is created with: the language it is transcribed in and the two keep windows (D7, D9). Read
/// at each conversation, so a changed setting takes effect at the next one.
nonisolated struct AlwaysOnConversationOptions: Sendable, Equatable {
    var language: String?
    /// Nil keeps the words forever.
    var textSeconds: TimeInterval?
    var audioSeconds: TimeInterval
}

/// The recorder's sink over the library (add-always-on D6): one conversation at a time, and the recorder's
/// conversation numbers kept so a late zero finds a conversation that ended (D6.8). One sink per recorder.
nonisolated final class AlwaysOnJournalSink: AlwaysOnSink {
    private struct Open {
        var id: String
        var startedAt: Date
        /// Where the open piece writes next, in samples from the conversation's first; nil between pieces.
        var next: Int?
        /// One past the last sample written.
        var end = 0
    }

    private struct State {
        var begun = 0
        var ids: [Int: String] = [:]
        var open: Open?
    }

    private static let samplesPerMillisecond = 16

    private let library: any AlwaysOnLibrary
    private let options: @Sendable () async -> AlwaysOnConversationOptions
    private let ended: @Sendable (String) -> Void
    private let timebase: MachTimebase
    private let hostNow: @Sendable () -> UInt64
    private let now: @Sendable () -> Date
    private let state = Mutex(State())

    /// `ended` hears of each conversation that stopped with audio in it, so its transcript can be written, and again
    /// after a late zero in one.
    init(
        library: any AlwaysOnLibrary, options: @escaping @Sendable () async -> AlwaysOnConversationOptions,
        ended: @escaping @Sendable (String) -> Void, timebase: MachTimebase = .live,
        hostNow: @escaping @Sendable () -> UInt64 = { mach_absolute_time() },
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.library = library
        self.options = options
        self.ended = ended
        self.timebase = timebase
        self.hostNow = hostNow
        self.now = now
    }

    func beginConversation(at hostTime: UInt64) async throws {
        // The recorder counts every conversation it begins, also one the library then refuses.
        let number = state.withLock { state in
            defer { state.begun += 1 }
            return state.begun
        }
        let options = await options()
        // The first sample was heard a few seconds ago: the pre-roll and the holdback (D6.3, D6.8).
        let age = Double(timebase.milliseconds(from: hostTime, to: hostNow())) / 1_000
        let started = now().addingTimeInterval(-age)
        let id = try await library.createHeard(
            id: UUID(), startedAt: started, language: options.language,
            textExpiresAt: options.textSeconds.map(started.addingTimeInterval))
        state.withLock { state in
            state.ids[number] = id
            state.open = Open(id: id, startedAt: started)
        }
    }

    func beginPiece(at offset: Int) async throws {
        guard let open = state.withLock({ $0.open }) else { return }
        let milliseconds = offset / Self.samplesPerMillisecond
        let created = open.startedAt.addingTimeInterval(Double(milliseconds) / 1_000)
        let audioSeconds = await options().audioSeconds
        // Before the call, so `endPiece()` also closes a journal the library opened and then failed.
        state.withLock { $0.open?.next = offset }
        try await library.beginHeardPiece(
            id: open.id, startOffsetMs: milliseconds, createdAt: created,
            audioExpiresAt: created.addingTimeInterval(audioSeconds))
    }

    func append(_ samples: [Float]) async throws {
        guard let open = state.withLock({ $0.open }), let next = open.next else { return }
        try await library.appendHeardAudio(id: open.id, samples: samples)
        state.withLock { state in
            state.open?.next = next + samples.count
            state.open?.end = next + samples.count
        }
    }

    func dictation(from start: Int, to end: Int) async throws {
        guard let id = state.withLock({ $0.open?.id }) else { return }
        try await library.addHeardDictation(id: id, samples: start..<end)
    }

    func zero(conversation number: Int, from start: Int, to end: Int) async throws {
        guard let id = state.withLock({ $0.ids[number] }) else { return }
        try await library.zeroHeard(id: id, samples: start..<end)
        guard state.withLock({ $0.open?.id != id }) else { return }
        // It ended, so its transcript may be written or running: a pass hears it again without the range (D6.8). The
        // range is silent by now, so a library that cannot say so has not failed the zero.
        try? await library.transcribeHeardAgain(id: id)
        ended(id)
    }

    func dictation(conversation number: Int, from start: Int, to end: Int) async throws {
        guard let id = state.withLock({ $0.ids[number] }) else { return }
        try await library.addHeardDictation(id: id, samples: start..<end)
    }

    func endPiece() async throws {
        let id = state.withLock { state -> String? in
            guard let open = state.open, open.next != nil else { return nil }
            state.open?.next = nil
            return open.id
        }
        if let id { try await library.finishHeardPiece(id: id) }
    }

    func endConversation() async throws {
        guard
            let open = state.withLock({ state -> Open? in
                defer { state.open = nil }
                return state.open
            })
        else { return }
        let milliseconds = open.end / Self.samplesPerMillisecond
        try await library.finishHeard(
            id: open.id, endedAt: open.startedAt.addingTimeInterval(Double(milliseconds) / 1_000))
        if open.end > 0 {
            ended(open.id)
        } else {
            // The library failed before the first second, so there is nothing to transcribe or keep.
            _ = try await library.discardHeard(id: open.id)
        }
    }
}
