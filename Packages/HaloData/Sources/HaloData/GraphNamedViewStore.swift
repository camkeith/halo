import Foundation
import GRDB
import HaloCore
import os

public enum GraphNamedViewRange: Equatable, Sendable {
    case all
    case fixed(start: Date, endExclusive: Date)
    case relative(DateRangePreset)
}

public enum GraphNamedViewLayout: String, Codable, Sendable {
    case web, strata
}

public enum GraphNamedViewMode: String, Codable, Sendable {
    case canvas, list
}

public struct GraphNamedViewSettings: Equatable, Sendable {
    public let name: String
    public let range: GraphNamedViewRange
    public let asOf: Date?
    public let tagPaths: Set<String>
    public let layout: GraphNamedViewLayout
    public let mode: GraphNamedViewMode
    /// The Hide hubs preference (add-graph-view O1). It rides the existing descriptor column, so a view saved
    /// before this change opens with it off.
    public let hideHubs: Bool

    public init(
        name: String, range: GraphNamedViewRange, asOf: Date?, tagPaths: Set<String>,
        layout: GraphNamedViewLayout, mode: GraphNamedViewMode, hideHubs: Bool = false
    ) {
        self.name = name
        self.range = range
        self.asOf = asOf
        self.tagPaths = tagPaths
        self.layout = layout
        self.mode = mode
        self.hideHubs = hideHubs
    }
}

public struct GraphNamedView: Equatable, Sendable, Identifiable {
    public let id: String
    public let revision: String
    public let settings: GraphNamedViewSettings
}

extension LocalStore {
    public func graphNamedViews(generation: VaultExportGeneration) async throws -> [GraphNamedView] {
        try await namedViewTransaction(generation) { db in
            let rows = try Row.fetchAll(db, sql: "SELECT * FROM graph_named_view WHERE descriptor IS NOT NULL")
            return try rows.map { try GraphNamedViewJournal.open(db, row: $0) }.sorted {
                ($0.settings.name, $0.id) < ($1.settings.name, $1.id)
            }
        }.value
    }

    public func openGraphNamedView(
        _ view: GraphNamedView, generation: VaultExportGeneration
    ) async throws -> GraphNamedView {
        try await namedViewTransaction(generation) { db in
            guard
                let row = try Row.fetchOne(
                    db, sql: "SELECT * FROM graph_named_view WHERE id = ? AND revision = ?",
                    arguments: [view.id, view.revision])
            else { throw StoreError.conflict }
            return try GraphNamedViewJournal.open(db, row: row)
        }.value
    }

    public func saveGraphNamedView(
        _ settings: GraphNamedViewSettings, replacing view: GraphNamedView? = nil,
        generation: VaultExportGeneration, at time: Date
    ) async throws -> (view: GraphNamedView, changeSetID: String, generation: VaultExportGeneration) {
        let result = try await namedViewTransaction(generation) { db in
            let descriptor = try GraphNamedViewJournal.Descriptor(db, settings: settings)
            let id = view?.id ?? UUID().uuidString
            let previous = try GraphNamedViewJournal.head(db, id: id)
            guard previous?.revision == view?.revision else { throw StoreError.conflict }
            let next = GraphNamedViewJournal.State(revision: UUID().uuidString, descriptor: descriptor)
            let saved = GraphNamedView(
                id: id, revision: next.revision, settings: try descriptor.settings(db))
            let change = try GraphNamedViewJournal.record(
                db, id: id, before: previous, after: next, stamp: StoreTime.string(from: time))
            return (saved, change)
        }
        return (result.value.0, result.value.1, result.generation)
    }

    public func deleteGraphNamedView(
        _ view: GraphNamedView, generation: VaultExportGeneration, at time: Date
    ) async throws -> (changeSetID: String, generation: VaultExportGeneration) {
        let result = try await namedViewTransaction(generation) { db in
            guard let previous = try GraphNamedViewJournal.head(db, id: view.id),
                previous.revision == view.revision, previous.descriptor != nil
            else { throw StoreError.conflict }
            return try GraphNamedViewJournal.record(
                db, id: view.id, before: previous,
                after: .init(revision: UUID().uuidString, descriptor: nil), stamp: StoreTime.string(from: time))
        }
        return (result.value, result.generation)
    }

    private func namedViewTransaction<T: Sendable>(
        _ generation: VaultExportGeneration, body: @Sendable (Database) throws -> T
    ) async throws -> (value: T, generation: VaultExportGeneration) {
        try await exclusive {
            try Task.checkCancellation()
            let session = vaultExportSession
            let cancelled = OSAllocatedUnfairLock(initialState: false)
            return try await withTaskCancellationHandler {
                try await self.write { db in
                    if cancelled.withLock({ $0 }) { throw CancellationError() }
                    guard try VaultExportGeneration(db, session: session) == generation else {
                        throw StoreError.conflict
                    }
                    let value = try body(db)
                    let current = try VaultExportGeneration(db, session: session)
                    if cancelled.withLock({ $0 }) { throw CancellationError() }
                    return (value, current)
                }
            } onCancel: {
                cancelled.withLock { $0 = true }
            }
        }
    }
}

enum GraphNamedViewJournal {
    static let objectKind = "graphNamedView"

    enum Preset: String, Codable {
        case today, thisWeek, last7Days, thisMonth, last30Days

        init(_ preset: DateRangePreset) {
            switch preset {
            case .today: self = .today
            case .thisWeek: self = .thisWeek
            case .last7Days: self = .last7Days
            case .thisMonth: self = .thisMonth
            case .last30Days: self = .last30Days
            }
        }

        var value: DateRangePreset {
            switch self {
            case .today: .today
            case .thisWeek: .thisWeek
            case .last7Days: .last7Days
            case .thisMonth: .thisMonth
            case .last30Days: .last30Days
            }
        }
    }

    enum Range: Codable, Equatable {
        case all
        case fixed(start: Date, endExclusive: Date)
        case relative(Preset)

        init(_ range: GraphNamedViewRange) {
            switch range {
            case .all: self = .all
            case .fixed(let start, let end): self = .fixed(start: start, endExclusive: end)
            case .relative(let preset): self = .relative(Preset(preset))
            }
        }

        var value: GraphNamedViewRange {
            switch self {
            case .all: .all
            case .fixed(let start, let end): .fixed(start: start, endExclusive: end)
            case .relative(let preset): .relative(preset.value)
            }
        }
    }

    struct Descriptor: Codable, Equatable {
        let version: Int
        let name: String
        let range: Range
        let asOf: Date?
        let tagIDs: [String]
        let layout: GraphNamedViewLayout
        let mode: GraphNamedViewMode
        /// Absent in a descriptor written before add-graph-view, and left absent while Hide hubs is off, so
        /// the stored bytes of an unchanged view do not move. Codable ignores it on an older build's read.
        let hideHubs: Bool?

        init(_ db: Database, settings: GraphNamedViewSettings) throws {
            version = 1
            hideHubs = settings.hideHubs ? true : nil
            name = settings.name.trimmingCharacters(in: .whitespacesAndNewlines)
            range = Range(settings.range)
            asOf = settings.asOf
            layout = settings.layout
            mode = settings.mode
            guard settings.tagPaths.count <= 32 else { throw StoreError.conflict }
            tagIDs = try Set(
                settings.tagPaths.map { path in
                    guard path.utf8.count <= 512,
                        let id = try String.fetchOne(
                            db, sql: "SELECT id FROM tag WHERE path_key = ?",
                            arguments: [Tags.key(Tags.validPath(path))])
                    else { throw StoreError.conflict }
                    return id
                }
            ).sorted()
            try validate()
        }

        func validate() throws {
            guard version == 1, !name.isEmpty, name.utf8.count <= 160,
                !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
                tagIDs.count <= 32, Set(tagIDs).count == tagIDs.count,
                asOf?.timeIntervalSinceReferenceDate.isFinite != false
            else { throw StoreError.conflict }
            if case .fixed(let start, let end) = range {
                guard start.timeIntervalSinceReferenceDate.isFinite,
                    end.timeIntervalSinceReferenceDate.isFinite, start < end
                else { throw StoreError.conflict }
            }
        }

        func settings(_ db: Database) throws -> GraphNamedViewSettings {
            try validate()
            let paths = try tagIDs.map { id in
                guard let path = try String.fetchOne(db, sql: "SELECT path FROM tag WHERE id = ?", arguments: [id])
                else { throw StoreError.conflict }
                return path
            }
            return GraphNamedViewSettings(
                name: name, range: range.value, asOf: asOf, tagPaths: Set(paths), layout: layout, mode: mode,
                hideHubs: hideHubs ?? false)
        }
    }

    struct State: Codable, Equatable {
        let revision: String
        let descriptor: Descriptor?
    }

    static func open(_ db: Database, row: Row) throws -> GraphNamedView {
        let id: String = row["id"]
        let state = try decode(row)
        guard let descriptor = state.descriptor else { throw StoreError.conflict }
        return GraphNamedView(id: id, revision: state.revision, settings: try descriptor.settings(db))
    }

    static func head(_ db: Database, id: String) throws -> State? {
        try Row.fetchOne(db, sql: "SELECT * FROM graph_named_view WHERE id = ?", arguments: [id]).map(decode)
    }

    private static func decode(_ row: Row) throws -> State {
        let json: String? = row["descriptor"]
        return State(
            revision: row["revision"],
            descriptor: try json.map { try JSONDecoder().decode(Descriptor.self, from: Data($0.utf8)) })
    }

    private static func encode<T: Encodable>(_ value: T) throws -> String {
        String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
    }

    static func record(_ db: Database, id: String, before: State?, after: State, stamp: String) throws -> String {
        try db.execute(
            sql: """
                INSERT INTO graph_named_view(id, revision, descriptor) VALUES (?,?,?)
                ON CONFLICT(id) DO UPDATE SET revision = excluded.revision, descriptor = excluded.descriptor
                """, arguments: [id, after.revision, try after.descriptor.map(encode)])
        try db.execute(sql: "DELETE FROM graph_named_view_tag WHERE view_id = ?", arguments: [id])
        for tagID in after.descriptor?.tagIDs ?? [] {
            try db.execute(
                sql: "INSERT INTO graph_named_view_tag(view_id, tag_id) VALUES (?,?)", arguments: [id, tagID])
        }
        let change = try ChangeJournal.insertSet(
            db, refs: "[{\"kind\":\"\(objectKind)\",\"id\":\"\(id)\"}]", author: .owner, turnID: nil,
            messageKey: "graph.namedView", createdAt: stamp,
            fields: [
                ChangeJournal.Field(
                    kind: objectKind, objectID: id, name: "descriptor",
                    beforeValue: try before.map(encode), afterValue: try encode(after))
            ])
        let dependencies = Set(before?.descriptor?.tagIDs ?? []).union(after.descriptor?.tagIDs ?? [])
        for tagID in dependencies {
            try db.execute(
                sql: "INSERT INTO graph_named_view_change_tag(change_id, tag_id) VALUES (?,?)",
                arguments: [change, tagID])
        }
        return change
    }

    static func undo(_ db: Database, set: String, stamp: String) throws -> UndoResult {
        guard
            let row = try Row.fetchOne(
                db,
                sql: """
                    SELECT object_id, before_value, after_value FROM change_field
                    WHERE change_set_id = ? AND object_kind = ? AND field_name = 'descriptor'
                    """, arguments: [set, objectKind]),
            let after: String = row["after_value"]
        else { throw StoreError.invalidJournal }
        let id: String = row["object_id"]
        let before: String? = row["before_value"]
        let expected = try JSONDecoder().decode(State.self, from: Data(after.utf8))
        let previous = try before.map { try JSONDecoder().decode(State.self, from: Data($0.utf8)) }
        var inverse: String?
        if try head(db, id: id) == expected {
            let restored = previous ?? State(revision: UUID().uuidString, descriptor: nil)
            _ = try restored.descriptor?.settings(db)
            inverse = try record(db, id: id, before: expected, after: restored, stamp: stamp)
        }
        try db.execute(sql: "UPDATE change_set SET undo_state = 'undone' WHERE id = ?", arguments: [set])
        return UndoResult(
            changeSetID: set, state: .undone, keptFields: inverse == nil ? ["descriptor"] : [],
            recordedChangeSetID: inverse)
    }
}
