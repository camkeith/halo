import Foundation

/// Writes the transcripts of finished conversations (add-always-on D7, D17, task 5.2), one at a time and oldest
/// first, over a `MeetingPostPass` of its own.
///
/// A meeting always goes first: a conversation's pass starts only while no meeting's pass runs or waits, and one
/// that is running when a meeting's pass starts is stopped and starts again after it. In Low Power Mode a
/// conversation waits until 30 minutes before its audio expires. One whose transcript has no words is deleted with
/// its audio. Nothing here starts a summary, and a conversation is never compared by voice.
///
/// The library holds the queue (`waitingHeard()`), so conversations that a quit or a crash left behind are
/// taken up at the next launch.
@MainActor final class AlwaysOnTranscripts {
    struct Dependencies {
        var library: any AlwaysOnLibrary
        /// Runs one conversation's final pass; true when its transcript was written.
        var transcribe: @MainActor (String) async -> Bool
        /// Stops a running pass; `transcribe` then answers false.
        var cancel: @MainActor (String) -> Void
        /// A meeting's pass runs or waits.
        var meetingWaits: @MainActor () -> Bool
        var lowPower: @MainActor () -> Bool
        var now: @MainActor () -> Date = { Date() }
        /// Waits this many seconds; tests pass one that never returns.
        var wait: @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
        var log: @MainActor (String) -> Void
    }

    /// How long before its audio expires a conversation stops waiting for Low Power Mode to end.
    static let lowPowerLastCall: TimeInterval = 30 * 60
    /// A conversation's pass fails at most this often in one run of Halo.
    static let attemptLimit = 2

    /// The conversation whose pass runs.
    private(set) var running: String?
    private let deps: Dependencies
    private var attempts: [String: Int] = [:]
    /// A meeting's pass took this conversation's turn, so its stop is not a failed try.
    private var yielded = false
    private var pumping = false
    private var pumpAgain = false
    private var wake: Task<Void, Never>?

    init(_ dependencies: Dependencies) { deps = dependencies }

    isolated deinit { wake?.cancel() }

    /// A conversation ended, the library opened, a meeting's pass started or ended, or Low Power Mode changed.
    func update() {
        if let running, deps.meetingWaits(), !yielded {
            yielded = true
            deps.cancel(running)
        }
        guard !pumping else {
            pumpAgain = true
            return
        }
        pumping = true
        Task {
            repeat {
                pumpAgain = false
                while let next = await next() { await transcribe(next.id) }
            } while pumpAgain
            pumping = false
        }
    }

    /// The conversation to transcribe now, or nil while none waits or all must wait longer.
    private func next() async -> AlwaysOnWaitingConversation? {
        wake?.cancel()
        wake = nil
        guard !deps.meetingWaits() else { return nil }
        let waiting: [AlwaysOnWaitingConversation]
        do {
            waiting = try await deps.library.waitingHeard()
        } catch {
            deps.log(AlwaysOnLogLine.failed(.transcript))
            return nil
        }
        let left = waiting.filter { attempts[$0.id, default: 0] < Self.attemptLimit }
        // A meeting's pass may have started while the library answered.
        guard !deps.meetingWaits(), !left.isEmpty else { return nil }
        guard deps.lowPower() else { return left.first }
        let now = deps.now()
        if let urgent = left.first(where: { $0.audioExpiresAt.timeIntervalSince(now) <= Self.lowPowerLastCall }) {
            return urgent
        }
        let first = left.map(\.audioExpiresAt).min() ?? now
        wakeUp(after: first.timeIntervalSince(now) - Self.lowPowerLastCall)
        return nil
    }

    private func transcribe(_ id: String) async {
        running = id
        yielded = false
        let written = await deps.transcribe(id)
        running = nil
        if written { attempts[id] = nil } else if !yielded { attempts[id, default: 0] += 1 }
        guard written else { return }
        do {
            // The library erases it only when it has no words, so nothing said in between is lost. It also keeps one
            // with audio no pass has read, which waits for its next pass: that one has no line yet.
            if try await deps.library.discardHeard(id: id) {
                deps.log(AlwaysOnLogLine.transcript(words: false))
            } else if try await deps.library.heardHasWords(id: id) {
                deps.log(AlwaysOnLogLine.transcript(words: true))
            }
        } catch {
            // It keeps its transcript, and its audio goes with its window at the latest.
            deps.log(AlwaysOnLogLine.failed(.transcript))
        }
    }

    private func wakeUp(after seconds: TimeInterval) {
        let wait = deps.wait
        wake = Task { [weak self] in
            do { try await wait(max(0, seconds)) } catch { return }
            self?.update()
        }
    }
}
