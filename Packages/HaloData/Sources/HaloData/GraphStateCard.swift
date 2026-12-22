import Foundation
import GRDB
import HaloCore

/// What Halo can prove about one person or company at one instant: accepted relations that hold one value at a time,
/// each with the evidence that opens it. Mentions, suggestions and invitations are not state and never appear.
public struct GraphStateCard: Equatable, Sendable {
    public let entity: GraphNodeSummary
    public let instant: Date
    /// At most `GraphStateCardPolicy.lineLimit`, and none when nothing is proved. Two lines of one kind mean both hold:
    /// the card never picks the newer one.
    public let lines: [GraphNeighbor]
    /// More relations held at this instant than the card shows.
    public let isCut: Bool
    /// The highest label of the record and every line.
    public let taint: TaintLabel
}

public enum GraphStateCardResult: Equatable, Sendable {
    case found(GraphStateCard)
    case ambiguous
    case unavailable
}

extension LocalStore {
    /// The card of one exact name, or an explicit answer that the name fits several records or none.
    public func graphStateCard(
        named name: String, kind: GraphNodeSummary.Kind, scope: GraphEvidenceScope, at instant: Date
    ) async throws -> GraphStateCardResult {
        switch try await graphEntity(named: name, kind: kind, scope: scope, time: .asOf(instant)) {
        case .ambiguous: return .ambiguous
        case .unavailable: return .unavailable
        case .found(let node): return try await graphStateCard(id: node.id, scope: scope, at: instant)
        }
    }

    public func graphStateCard(id: String, scope: GraphEvidenceScope, at instant: Date) async throws
        -> GraphStateCardResult
    {
        try Task.checkCancellation()
        let generation = try await vaultExportGeneration()
        let card = try await read { db in try GraphStateCard.read(db, id: id, scope: scope, instant: instant) }
        try Task.checkCancellation()
        guard try await vaultExportGeneration() == generation else { throw StoreError.conflict }
        return card.map(GraphStateCardResult.found) ?? .unavailable
    }
}

extension GraphStateCard {
    /// Relations with one value at a time for whoever they start from.
    static let predicates: Set<GraphNeighbor.Predicate> = [
        .worksAt, .memberOf, .hasRole, .reportsTo, .locatedIn, .assignedTo, .dueOn, .status, .scheduledFor,
    ]
    /// Twenty rows a page. A person with more statements than this shows a cut card, not a slow one.
    private static let pageLimit = 16

    fileprivate static func read(_ db: Database, id: String, scope: GraphEvidenceScope, instant: Date) throws -> Self? {
        let query = GraphNeighborQuery(nodeID: id, scope: scope, time: .asOf(instant), predicates: predicates)
        guard let entity = try GraphNeighborReader.node(db, id: id, scope: scope, time: query.time) else { return nil }
        var lines: [GraphNeighbor] = []
        var position: GraphNeighborReader.Position?
        var isCut = false
        for page in 0... {
            let (rows, next) = try GraphNeighborReader.page(db, query: query, after: position, limit: 20)
            // A company is not described by everyone who works there: only what starts from the record is its state.
            lines += rows.filter { $0.source.id == id }
            guard let next else { break }
            guard page < pageLimit else {
                isCut = true
                break
            }
            position = next
        }
        lines.sort {
            ($0.predicate.rawValue, $1.validFrom, $0.id) < ($1.predicate.rawValue, $0.validFrom, $1.id)
        }
        let shown = Array(lines.prefix(GraphStateCardPolicy.lineLimit))
        return Self(
            entity: entity, instant: instant, lines: shown, isCut: isCut || lines.count > shown.count,
            taint: shown.reduce(entity.taint) { TaintRuns.maximum($0, $1.taint) })
    }
}

extension GraphNeighbor {
    fileprivate var validFrom: Date {
        switch time {
        case .point(let point): point
        case .interval(let start, _): start
        }
    }
}
