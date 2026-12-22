import Foundation

extension LocalStore {
    /// One step of the graph's background work: names in notes, then in meetings, then invitations, the owner's
    /// structured items, and last the counts that the others change.
    func advanceGraphBackfill(
        noteIndexer: (any GraphNoteMentionIndexing)?, meetingIndexer: (any GraphMeetingMentionIndexing)?,
        mayProceed: @escaping @Sendable () -> Bool
    ) async throws -> RetrievalBackfillStep {
        if let noteIndexer {
            let note = try await advanceGraphNoteWork(indexer: noteIndexer, mayProceed: mayProceed)
            guard note == .idle else { return note }
        }
        if let meetingIndexer {
            let meeting = try await advanceGraphMeetingWork(indexer: meetingIndexer, mayProceed: mayProceed)
            guard meeting == .idle else { return meeting }
        }
        let calendar = try await advanceGraphCalendarWork(mayProceed: mayProceed)
        guard calendar == .idle else { return calendar }
        let claims = try await advanceGraphClaimWork(mayProceed: mayProceed)
        guard claims == .idle else { return claims }
        return try await advanceGraphActivityWork(mayProceed: mayProceed)
    }

    #if DEBUG
        /// What one step did, for the load `make g0` runs beside dictation.
        public enum BackfillProgress: Sendable {
            case worked
            /// The gate closed, or a newer write made the step start over.
            case waited
            case idle
        }

        /// The graph's own background step, as `RetrievalBackfillRunner` takes it.
        public func advanceGraphForLoad(
            noteIndexer: any GraphNoteMentionIndexing, meetingIndexer: any GraphMeetingMentionIndexing,
            mayProceed: @escaping @Sendable () -> Bool
        ) async throws -> BackfillProgress {
            Self.progress(
                try await advanceGraphBackfill(
                    noteIndexer: noteIndexer, meetingIndexer: meetingIndexer, mayProceed: mayProceed))
        }

        /// The word index's own background step.
        public func advanceRetrievalForLoad(mayProceed: @escaping @Sendable () -> Bool) async throws
            -> BackfillProgress
        {
            Self.progress(try await advanceRetrievalBackfill(mayProceed: mayProceed))
        }

        private static func progress(_ step: RetrievalBackfillStep) -> BackfillProgress {
            switch step {
            case .seeded, .projected: .worked
            case .parked, .stale: .waited
            case .idle: .idle
            }
        }
    #endif
}
