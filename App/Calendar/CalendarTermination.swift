import AppKit

/// Writes what is still waiting before Halo quits (add-calendar-editing D9): deletes inside their Undo wait, a save
/// under way and arrow presses not yet saved. It never blocks the quit: it waits at most two seconds and answers yes,
/// with no alert. A removal that does not finish is not made, which leaves the event in place.
@MainActor final class CalendarTermination {
    private let writer: CalendarWriter
    private let hasPresses: () -> Bool
    private let savePresses: @MainActor () async -> Void
    private let limit: Duration
    private let sleep: @Sendable (Duration) async throws -> Void
    private var replies: [(Bool) -> Void] = []

    init(
        writer: CalendarWriter, hasPresses: @escaping () -> Bool = { false },
        savePresses: @escaping @MainActor () async -> Void = {}, limit: Duration = .seconds(2),
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.writer = writer
        self.hasPresses = hasPresses
        self.savePresses = savePresses
        self.limit = limit
        self.sleep = sleep
    }

    func request(reply: @escaping (Bool) -> Void) -> NSApplication.TerminateReply {
        guard writer.hasUnfinishedWork || hasPresses() else { return .terminateNow }
        replies.append(reply)
        guard replies.count == 1 else { return .terminateLater }
        // Not a task group: a group would wait for the stuck write it is meant to give up on.
        Task { [writer, savePresses] in
            await savePresses()
            await writer.flush()
            finish()
        }
        Task { [sleep, limit] in
            try? await sleep(limit)
            finish()
        }
        return .terminateLater
    }

    private func finish() {
        let waiting = replies
        replies = []
        for reply in waiting { reply(true) }
    }
}
