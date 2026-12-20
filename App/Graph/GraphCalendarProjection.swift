import CryptoKit
import HaloCore
import HaloData
import HaloUI
import SwiftUI

nonisolated struct GraphCalendarSourceAccess: Sendable, Equatable {
    let grant: CalendarGraphGrant
    let mayProceed: @Sendable () -> Bool
    let generation: UUID?
    let id = UUID()

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
}

extension GraphInvitationProof {
    nonisolated var evidenceTime: GraphEvidenceTime {
        let interval = event.interval
        return interval.duration == 0 ? .point(interval.start) : .interval(start: interval.start, end: interval.end)
    }
}

nonisolated enum GraphCalendarProjection {
    struct Overflow: Error {}

    struct Budget {
        var remaining = GraphPlay.proofLimit

        mutating func admit(_ proof: GraphInvitationProof) throws {
            // Even an occurrence without invitees occupies a slot while sampling Play instants.
            try consume(max(1, proof.event.inviteeNames.count))
        }

        mutating func consume(_ count: Int) throws {
            guard count <= remaining else { throw Overflow() }
            remaining -= count
        }
    }

    static func seriesID(_ citation: GraphInvitationCitation) -> String {
        let fields = [citation.scope.sourceID, citation.scope.calendarID, citation.itemID]
        let key = fields.map { "\($0.utf8.count):\($0)" }.joined()
        let digest = SHA256.hash(data: Data(key.utf8))
        return "calendar:series:" + Data(digest).base64EncodedString()
    }

    static func read(
        store: LocalStore, access: GraphCalendarSourceAccess, time: GraphTimeFilter,
        wait: @Sendable () async throws -> Void
    ) async throws -> [GraphInvitationProof] {
        guard let generation = access.generation else { return [] }
        var budget = Budget()
        var invitations = [GraphInvitationProof]()
        for scope in access.grant.scopes.sorted(by: {
            ($0.sourceID, $0.calendarID) < ($1.sourceID, $1.calendarID)
        }) {
            var after: Int64? = 0
            while let cursor = after {
                try Task.checkCancellation()
                try await wait()
                let page = try await store.graphCalendarPage(
                    generation: generation, scope: scope, afterID: cursor, time: time,
                    mayProceed: access.mayProceed)
                for proof in page.proofs {
                    try budget.admit(proof)
                    invitations.append(proof)
                }
                after = page.nextAfterID
            }
        }
        return invitations
    }

    static func recordings(
        for invitations: [GraphInvitationProof], store: LocalStore, access: GraphCalendarSourceAccess,
        scope: GraphEvidenceScope, time: GraphTimeFilter, budget: inout Budget,
        wait: @Sendable () async throws -> Void
    ) async throws -> [GraphInvitationCitation: [GraphNodeSummary]] {
        var matches = [GraphInvitationCitation: [GraphNodeSummary]]()
        for invitation in invitations {
            try Task.checkCancellation()
            try await wait()
            try budget.consume(invitation.event.inviteeNames.count)
            let citation = invitation.citation
            guard citation.generation == access.generation, access.grant.scopes.contains(citation.scope)
            else { throw StoreError.conflict }
            let ids = try await store.recordedMeetingIDs(
                generation: citation.generation, occurrenceID: citation.rowID, scope: scope,
                limit: budget.remaining + 1, mayProceed: access.mayProceed)
            guard ids.count <= budget.remaining else { throw Overflow() }
            for id in ids {
                try await wait()
                guard access.mayProceed() else { throw CancellationError() }
                if let node = try await store.graphNode(id: "meeting:\(id)", scope: scope, time: time),
                    node.kind == .meeting
                {
                    try budget.consume(1)
                    matches[citation, default: []].append(node)
                }
            }
        }
        return matches
    }
}

struct GraphInvitationConnections: View {
    let snapshot: GraphSnapshot
    let selectedID: String

    var body: some View {
        let edges = snapshot.nodes.firstIndex { $0.id == selectedID }.map { Set(snapshot.incidentEdges(at: $0)) } ?? []
        LazyVStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
            if !snapshot.hasRecordingLink(selectedID) {
                Text("Connections").haloTextStyle(HaloTokens.Typography.headline)
                Text("Calendar invitations · Identity unconfirmed · Attendance unknown")
            }
            ForEach(snapshot.proofs.reversed().filter { edges.contains($0.edge) }, id: \.id) { proof in
                if let invitation = proof.invitation {
                    let edge = snapshot.edges[proof.edge]
                    let source = snapshot.nodes[edge.source]
                    let event = invitation.event
                    VStack(alignment: .leading) {
                        if edge.predicate == .occurrenceOf {
                            Text("\(source.title) · Recording of · \(event.title)")
                        } else {
                            Text("\(source.title) · Invited · \(event.title)")
                        }
                        Text("\(event.interval.start.ISO8601Format()) to \(event.interval.end.ISO8601Format())")
                        if let original = invitation.citation.original {
                            Text("Original occurrence \(original.ISO8601Format())")
                        }
                    }
                    .accessibilityElement(children: .combine)
                    Divider()
                }
            }
        }
    }
}
