import Foundation
import GRDB
import HaloCore

public struct GraphSourceScope: Sendable {
    public let scope: GraphEvidenceScope
    public let generation: VaultExportGeneration
}

public enum GraphSourceScopeError: Error, Equatable {
    case invalidQuery([String])
}

extension LocalStore {
    /// Resolve Lens search and tag membership before constructing a graph projection of the same generation.
    public func graphSourceScope(
        query: String, tagPaths: Set<String>, includeNotes: Bool, includeMeetings: Bool,
        ownerIdentities: Bool, calendar: Calendar, folderID: String? = nil
    ) async throws -> GraphSourceScope {
        try Task.checkCancellation()
        let generation = try await vaultExportGeneration()
        let hasQuery = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let notes: GraphEvidenceScope.Sources
        let meetings: GraphEvidenceScope.Sources
        if !hasQuery && tagPaths.isEmpty && folderID == nil {
            notes = includeNotes ? .all : .only([])
            meetings = includeMeetings ? .all : .only([])
        } else {
            var kinds = Set<SearchScope>()
            if includeNotes { kinds.insert(.note) }
            if includeMeetings && folderID == nil { kinds.insert(.meeting) }
            let parsed = SearchQuery.parse(query, visibleKinds: kinds)
            guard parsed.problems.isEmpty else { throw GraphSourceScopeError.invalidQuery(parsed.problems) }
            // Search can parse punctuation into an empty expression. Treat it like an empty result, not a wildcard.
            let scoped = tagPaths.sorted().reduce(parsed) { $0.scoped(tag: $1) }
            let emptySearch = hasQuery && parsed.isEmpty
            notes = try await graphSourceIDs(
                kind: .note, plan: includeNotes && !emptySearch ? scoped.plan(for: .note) : nil,
                calendar: calendar, generation: generation, folder: folderID.map { ($0, hasQuery) })
            meetings = try await graphSourceIDs(
                kind: .meeting,
                plan: includeMeetings && folderID == nil && !emptySearch ? scoped.plan(for: .meeting) : nil,
                calendar: calendar, generation: generation)
        }
        guard try await vaultExportGeneration() == generation else { throw StoreError.conflict }
        try Task.checkCancellation()
        return GraphSourceScope(
            scope: GraphEvidenceScope(
                notes: notes, meetings: meetings,
                relationScopes: ownerIdentities && !hasQuery && tagPaths.isEmpty && folderID == nil ? ["owner"] : [],
                ownerIdentities: ownerIdentities),
            generation: generation)
    }

    private func graphSourceIDs(
        kind: SearchScope, plan: SearchQuery.Plan?, calendar: Calendar, generation: VaultExportGeneration,
        folder: (id: String, includeDescendants: Bool)? = nil
    ) async throws -> GraphEvidenceScope.Sources {
        guard let plan else { return .only([]) }
        let pageSize = 128
        var ids = Set<String>()
        var cursor: String?
        repeat {
            try Task.checkCancellation()
            let after = cursor
            let page: [String]
            do {
                page = try await read { db in
                    let statement = LibrarySearch.graphSourceIDs(
                        kind: kind, plan: plan, calendar: calendar, after: after, limit: pageSize, folder: folder)
                    return try String.fetchAll(db, sql: statement.sql, arguments: statement.arguments)
                }
            } catch  where LibrarySearch.isQuerySyntaxError(error) {
                throw GraphSourceScopeError.invalidQuery([SearchResults.unreadableProblem])
            }
            guard try await vaultExportGeneration() == generation else { throw StoreError.conflict }
            ids.formUnion(page)
            cursor = page.count == pageSize ? page.last : nil
        } while cursor != nil
        try Task.checkCancellation()
        return .only(ids)
    }
}
