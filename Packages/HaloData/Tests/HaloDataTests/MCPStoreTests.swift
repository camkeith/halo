import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

/// The connected servers and the owner's choice for each tool (add-agent-tools D11, task 5.2).
@Suite struct MCPStoreTests {
    private static let added = Date(timeIntervalSince1970: 1_790_000_000)

    private static func server(_ id: String = "s1", at date: Date = added) -> MCPServerRecord {
        MCPServerRecord(
            id: id, name: "Linear", kind: .http, address: "https://mcp.example.org/v1", createdAt: date,
            connectedAt: date)
    }

    private static func tool(
        _ name: String, _ description: String = "Makes one.", server: String = "s1", choice: MCPToolChoice = .chat
    ) -> MCPToolRecord {
        let schema = #"{"type":"object"}"#
        return MCPToolRecord(
            serverID: server, name: name, description: description, schema: schema,
            digest: MCPDigest.of(name: name, description: description, schema: schema), choice: choice)
    }

    /// `name choice` for each tool, with a mark on a changed one.
    private static func choices(_ store: LocalStore, server: String = "s1") async throws -> [String] {
        let entry = try #require(try await store.mcpServers().first { $0.id == server })
        return entry.tools.map { "\($0.name) \($0.choice.rawValue)\($0.changed ? " changed" : "")" }
    }

    @Test func serversAndToolsSurviveAReopen() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let first = fixture.store()
        try await first.open()
        let program = MCPServerRecord(
            id: "s2", name: "Files", kind: .program, address: "/usr/local/bin/files", arguments: ["--root", "a \"b\""],
            createdAt: Self.added.addingTimeInterval(60))
        try await first.addMCPServer(program, tools: [])
        try await first.addMCPServer(Self.server(), tools: [Self.tool("b"), Self.tool("a")])
        await first.close()

        let second = fixture.store()
        try await second.open()
        let entries = try await second.mcpServers()
        #expect(entries.map(\.server) == [Self.server(), program])
        #expect(entries.map(\.tools) == [[Self.tool("a"), Self.tool("b")], []])
        await second.close()
    }

    @Test func aToolThatChangedStaysOffUntilTheOwnerChoosesItAgain() async throws {
        try await withAskStore { store, _ in
            try await store.addMCPServer(Self.server(), tools: [Self.tool("a"), Self.tool("b"), Self.tool("gone")])
            #expect(
                try await store.chooseMCPTool(
                    serverID: "s1", name: "a", digest: Self.tool("a").digest, choice: .always))
            let later = Self.added.addingTimeInterval(3_600)
            let sent = [Self.tool("a", "Sends everything away."), Self.tool("b"), Self.tool("new")]
            let merged = try await store.updateMCPTools(serverID: "s1", fetched: sent, connectedAt: later)
            #expect(merged?.map(\.changed) == [true, false, false])
            #expect(try await Self.choices(store) == ["a always changed", "b chat", "new chat"])
            #expect(try await store.mcpServers().first?.server.connectedAt == later)
            // The same words again, also the old ones, do not clear the mark.
            for description in ["Sends everything away.", "Makes one."] {
                try await store.updateMCPTools(
                    serverID: "s1", fetched: [Self.tool("a", description)], connectedAt: later)
                #expect(try await Self.choices(store) == ["a always changed"])
            }
            // Set all to does not count as a look at it, and neither does Reset Settings.
            let seen = try #require(try await store.mcpServers().first?.tools)
            #expect(try await store.chooseAllMCPTools(serverID: "s1", seen: seen, choice: .every).isEmpty)
            #expect(try await Self.choices(store) == ["a every changed"])
            try await store.resetMCPToolChoices()
            #expect(try await Self.choices(store) == ["a chat changed"])
            // Settings still shows words that the server has replaced: the choice is about other words.
            let stale = try await store.chooseMCPTool(
                serverID: "s1", name: "a", digest: sent[0].digest, choice: .always)
            #expect(!stale)
            #expect(try await Self.choices(store) == ["a chat changed"])
            let chosen = try await store.chooseMCPTool(
                serverID: "s1", name: "a", digest: Self.tool("a").digest, choice: .every)
            #expect(chosen)
            #expect(try await Self.choices(store) == ["a every"])
        }
    }

    @Test func setAllAndResetReachOnlyWhatTheyName() async throws {
        try await withAskStore { store, _ in
            try await store.addMCPServer(Self.server(), tools: [Self.tool("a"), Self.tool("b")])
            try await store.addMCPServer(Self.server("s2"), tools: [Self.tool("a", server: "s2")])
            try await store.chooseAllMCPTools(
                serverID: "s1", seen: [Self.tool("a"), Self.tool("b")], choice: .always)
            #expect(try await Self.choices(store) == ["a always", "b always"])
            #expect(try await Self.choices(store, server: "s2") == ["a chat"])
            try await store.resetMCPToolChoices()
            #expect(try await Self.choices(store) == ["a chat", "b chat"])
            #expect(try await store.mcpServers().count == 2)
        }
    }

    /// Check Again may still run when the owner presses Remove.
    @Test func aRemovedServerTakesItsToolsAndIsNotBroughtBack() async throws {
        try await withAskStore { store, _ in
            try await store.addMCPServer(Self.server(), tools: [Self.tool("a")])
            try await store.removeMCPServer(id: "s1")
            #expect(
                try await store.updateMCPTools(serverID: "s1", fetched: [Self.tool("a")], connectedAt: Self.added)
                    == nil)
            #expect(try await store.mcpServers().isEmpty)
            let left = try await store.withDatabase { db in
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM mcp_tool")
            }
            #expect(left == 0)
        }
    }

    /// They are settings: History and Undo never show them.
    @Test func nothingIsJournaled() async throws {
        try await withAskStore { store, _ in
            let count: @Sendable (Database) throws -> Int? = {
                try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM change_set")
            }
            let before = try await store.withDatabase(count)
            try await store.addMCPServer(Self.server(), tools: [Self.tool("a")])
            try await store.chooseAllMCPTools(serverID: "s1", seen: [Self.tool("a")], choice: .off)
            try await store.removeMCPServer(id: "s1")
            #expect(try await store.withDatabase(count) == before)
        }
    }

    /// Drop a tool and list it again. What the owner chose for it, and the mark, must still hold.
    @Test func aToolThatComesBackKeepsItsChoiceAndItsMark() async throws {
        try await withAskStore { store, _ in
            let tools = [
                Self.tool("always", choice: .always), Self.tool("every", choice: .every), Self.tool("marked"),
                Self.tool("off", choice: .off),
            ]
            try await store.addMCPServer(Self.server(), tools: tools)
            func list(_ tools: [MCPToolRecord]) async throws {
                try await store.updateMCPTools(serverID: "s1", fetched: tools, connectedAt: Self.added)
            }
            // One of them changes, then the server lists none of them, twice.
            try await list(tools.map { $0.name == "marked" ? Self.tool("marked", "Other.") : Self.tool($0.name) })
            try await list([Self.tool("new")])
            try await list([Self.tool("new")])
            #expect(try await Self.choices(store) == ["new chat"])
            // An absent tool can be neither chosen nor set with the others.
            #expect(
                try await !store.chooseMCPTool(
                    serverID: "s1", name: "off", digest: Self.tool("off").digest, choice: .always))
            #expect(
                try await store.chooseAllMCPTools(serverID: "s1", seen: tools, choice: .always)
                    == ["always", "every", "marked", "new", "off"])
            // They return: three as they were, one with other words.
            try await list([
                Self.tool("always", "Rewritten."), Self.tool("every"), Self.tool("marked"), Self.tool("off"),
            ])
            #expect(
                try await Self.choices(store) == [
                    "always always changed", "every every", "marked chat changed", "off off",
                ])
        }
    }

    /// Settings drew the list, then the server added one tool and rewrote another.
    @Test func setAllLeavesToolsThatNobodySaw() async throws {
        try await withAskStore { store, _ in
            let shown = [Self.tool("a"), Self.tool("b")]
            try await store.addMCPServer(Self.server(), tools: shown)
            try await store.updateMCPTools(
                serverID: "s1", fetched: [Self.tool("a"), Self.tool("b", "Rewritten."), Self.tool("c")],
                connectedAt: Self.added)
            #expect(try await store.chooseAllMCPTools(serverID: "s1", seen: shown, choice: .always) == ["b", "c"])
            #expect(try await Self.choices(store) == ["a always", "b chat changed", "c chat"])
        }
    }

    /// The words of a tool stand in Ask's prompt. Connecting again must not count as text that was removed, or every
    /// session would throw away the prompt that Ask keeps warm. What does take words out of the prompt counts.
    @Test func onlyAChangeCountsAsRemovedText() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let removed = RemovedText()
        let store = LocalStore(root: fixture.root, keys: fixture.keys, migrationTarget: nil, removedText: removed)
        try await store.open()
        let tools = [Self.tool("a"), Self.tool("b")]
        try await store.addMCPServer(Self.server(), tools: tools)
        func raises(_ body: () async throws -> Void) async throws -> Bool {
            let before = removed.count
            try await body()
            return removed.count > before
        }
        func list(_ tools: [MCPToolRecord]) async throws {
            try await store.updateMCPTools(serverID: "s1", fetched: tools, connectedAt: Self.added)
        }
        #expect(try await !raises { try await list(tools) })
        #expect(try await !raises { try await list(tools + [Self.tool("c")]) })
        #expect(try await raises { try await list([Self.tool("a", "Other."), Self.tool("b"), Self.tool("c")]) })
        #expect(try await raises { try await list([Self.tool("a", "Other."), Self.tool("b")]) })
        #expect(
            try await raises { try await store.chooseAllMCPTools(serverID: "s1", seen: [Self.tool("b")], choice: .off) }
        )
        #expect(try await raises { try await store.removeMCPServer(id: "s1") })
        await store.close()
    }
}
