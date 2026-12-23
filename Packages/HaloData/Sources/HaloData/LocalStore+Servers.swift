import Foundation
import GRDB
import HaloCore

/// One connected server with the tools it has now, by name.
public struct MCPServerEntry: Equatable, Identifiable, Sendable {
    public var server: MCPServerRecord
    public var tools: [MCPToolRecord]

    public var id: String { server.id }

    public init(server: MCPServerRecord, tools: [MCPToolRecord]) {
        self.server = server
        self.tools = tools
    }
}

/// The owner's connected servers and what each tool may do (add-agent-tools D11). They are settings: no change set, no
/// Undo, and no tool of Ask may write them. Secrets never come here.
extension LocalStore {
    /// Every server, in the order they were added.
    public func mcpServers() async throws -> [MCPServerEntry] {
        try await exclusive {
            try await self.read { db in
                let tools = Dictionary(
                    grouping: try Row.fetchAll(
                        db, sql: "SELECT * FROM mcp_tool WHERE absent = 0 ORDER BY name"
                    ).map(Self.mcpTool),
                    by: \.serverID)
                return try Row.fetchAll(db, sql: "SELECT * FROM mcp_server ORDER BY created_at, rowid").map { row in
                    let server = try Self.mcpServer(row)
                    return MCPServerEntry(server: server, tools: tools[server.id] ?? [])
                }
            }
        }
    }

    /// Adds a server that answered, with the tools it sent.
    public func addMCPServer(_ server: MCPServerRecord, tools: [MCPToolRecord]) async throws {
        let arguments = String(decoding: try JSONEncoder().encode(server.arguments), as: UTF8.self)
        try await exclusive {
            try await self.write { db in
                try db.execute(
                    sql: """
                        INSERT INTO mcp_server (id, name, kind, address, arguments, created_at, connected_at)
                        VALUES (?, ?, ?, ?, ?, ?, ?)
                        """,
                    arguments: [
                        server.id, server.name, server.kind.rawValue, server.address, arguments,
                        StoreTime.string(from: server.createdAt), server.connectedAt.map(StoreTime.string),
                    ])
                try Self.insertMCPTools(db, tools, serverID: server.id)
            }
        }
    }

    /// Stores the tools a server sent again and gives back the list with the owner's choices. A tool that changed is
    /// marked and stays off until `chooseMCPTool`, and one that the server no longer lists stays behind as absent with its
    /// choice and its mark. Nil means the server was removed meanwhile; it is not brought back.
    @discardableResult
    public func updateMCPTools(
        serverID: String, fetched: [MCPToolRecord], connectedAt: Date
    ) async throws -> [MCPToolRecord]? {
        try await exclusive {
            try await self.write { db in
                try db.execute(
                    sql: "UPDATE mcp_server SET connected_at = ? WHERE id = ?",
                    arguments: [StoreTime.string(from: connectedAt), serverID])
                guard db.changesCount == 1 else { return nil }
                let stored = try Row.fetchAll(
                    db, sql: "SELECT * FROM mcp_tool WHERE server_id = ? ORDER BY rowid", arguments: [serverID]
                ).map(Self.mcpTool)
                let merged = MCPCatalog.merged(fetched, over: stored)
                // Only what differs is written. The words of a tool stand in Ask's prompt, and a row that is deleted or
                // rewritten counts as text that was removed (`RemovedText`).
                let old = Dictionary(uniqueKeysWithValues: stored.map { ($0.name, $0) })
                for tool in merged where old[tool.name] != tool {
                    if old[tool.name] == nil {
                        try Self.insertMCPTools(db, [tool], serverID: serverID)
                    } else {
                        try db.execute(
                            sql: """
                                UPDATE mcp_tool SET description = ?, schema = ?, digest = ?, changed = ?, absent = ?
                                WHERE server_id = ? AND name = ?
                                """,
                            arguments: [
                                tool.description, tool.schema, tool.digest, tool.changed, tool.isAbsent, serverID,
                                tool.name,
                            ])
                    }
                }
                for name in Set(old.keys).subtracting(merged.map(\.name)) {
                    try db.execute(
                        sql: "DELETE FROM mcp_tool WHERE server_id = ? AND name = ?", arguments: [serverID, name])
                }
                return merged.filter { !$0.isAbsent }.sorted { $0.name < $1.name }
            }
        }
    }

    /// The owner's choice for one tool, which also says that they looked at it. `digest` is of the words they saw: when
    /// the server changed them since, nothing is written and the answer is false.
    @discardableResult
    public func chooseMCPTool(
        serverID: String, name: String, digest: String, choice: MCPToolChoice
    ) async throws -> Bool {
        try await exclusive {
            try await self.write { db in
                try db.execute(
                    sql: """
                        UPDATE mcp_tool SET choice = ?, changed = 0
                        WHERE server_id = ? AND name = ? AND digest = ? AND absent = 0
                        """, arguments: [choice.rawValue, serverID, name, digest])
                return db.changesCount == 1
            }
        }
    }

    /// Set All To, for the tools that were on the screen. One that the server added or rewrote since keeps its choice, and
    /// a tool that changed keeps its mark, because nobody looked at it. Gives back the names that were left alone.
    @discardableResult
    public func chooseAllMCPTools(
        serverID: String, seen: [MCPToolRecord], choice: MCPToolChoice
    ) async throws -> [String] {
        try await exclusive {
            try await self.write { db in
                var left = Set(
                    try String.fetchAll(
                        db, sql: "SELECT name FROM mcp_tool WHERE server_id = ? AND absent = 0", arguments: [serverID])
                ).union(seen.map(\.name))
                for tool in seen {
                    try db.execute(
                        sql: """
                            UPDATE mcp_tool SET choice = ?
                            WHERE server_id = ? AND name = ? AND digest = ? AND absent = 0
                            """, arguments: [choice.rawValue, serverID, tool.name, tool.digest])
                    if db.changesCount == 1 { left.remove(tool.name) }
                }
                return left.sorted()
            }
        }
    }

    /// Reset Settings: the servers stay, and every tool asks once per chat again.
    public func resetMCPToolChoices() async throws {
        try await exclusive {
            try await self.write { db in
                try db.execute(
                    sql: "UPDATE mcp_tool SET choice = ?", arguments: [MCPToolChoice.chat.rawValue])
            }
        }
    }

    /// Removes a server and its tools. The caller removes its secret.
    public func removeMCPServer(id: String) async throws {
        try await exclusive {
            try await self.write { db in
                try db.execute(sql: "DELETE FROM mcp_server WHERE id = ?", arguments: [id])
            }
        }
    }

    private static func insertMCPTools(_ db: Database, _ tools: [MCPToolRecord], serverID: String) throws {
        for tool in tools {
            try db.execute(
                sql: """
                    INSERT INTO mcp_tool (server_id, name, description, schema, digest, choice, changed, absent)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    serverID, tool.name, tool.description, tool.schema, tool.digest, tool.choice.rawValue, tool.changed,
                    tool.isAbsent,
                ])
        }
    }

    private static func mcpServer(_ row: Row) throws -> MCPServerRecord {
        let arguments: String = row["arguments"]
        guard let kind = MCPServerKind(rawValue: row["kind"]), let createdAt = StoreTime.date(from: row["created_at"])
        else { throw StoreError.invalidQuery }
        return MCPServerRecord(
            id: row["id"], name: row["name"], kind: kind, address: row["address"],
            arguments: try JSONDecoder().decode([String].self, from: Data(arguments.utf8)), createdAt: createdAt,
            connectedAt: (row["connected_at"] as String?).flatMap(StoreTime.date))
    }

    private static func mcpTool(_ row: Row) throws -> MCPToolRecord {
        guard let choice = MCPToolChoice(rawValue: row["choice"]) else { throw StoreError.invalidQuery }
        return MCPToolRecord(
            serverID: row["server_id"], name: row["name"], description: row["description"], schema: row["schema"],
            digest: row["digest"], choice: choice, changed: row["changed"], isAbsent: row["absent"])
    }
}
