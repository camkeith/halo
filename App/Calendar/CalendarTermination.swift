import AppKit

/// Writes the deletes still inside their Undo wait before Halo quits (add-calendar-editing D9). It never blocks the
/// quit: it waits at most two seconds and answers yes, with no alert. A removal that does not finish is not made,
/// which leaves the event in place.
@MainActor final class CalendarTermination {
    private let writer: CalendarWriter
    private let limit: Duration
    private let sleep: @Sendable (Duration) async throws -> Void
    private var replies: [(Bool) -> Void] = []

    init(
        writer: CalendarWriter, limit: Duration = .seconds(2),
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.writer = writer
        self.limit = limit
        self.sleep = sleep
    }

    func request(reply: @escaping (Bool) -> Void) -> NSApplication.TerminateReply {
        guard writer.hasWaitingDeletes else { return .terminateNow }
        replies.append(reply)
        guard replies.count == 1 else { return .terminateLater }
        // Not a task group: a group would wait for the stuck write it is meant to give up on.
        Task { [writer] in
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
