import Foundation
import HaloCore
import HaloData
import Synchronization
import Testing

@testable import Halo

/// Adding, choosing and removing connected tools (add-agent-tools D11, tasks 5.2, 5.4 and 5.7).
/// Every case opens an encrypted library. Side by side they would take the whole Mac from tests that measure time.
@MainActor @Suite(.serialized) struct ConnectedToolsSettingsTests {
    private func with(_ body: @MainActor (MCPFixture) async throws -> Void) async throws {
        let fixture = try await MCPFixture()
        do {
            try await body(fixture)
        } catch {
            await fixture.close()
            throw error
        }
        await fixture.close()
    }

    @Test func openingTheLibraryContactsNoServer() async throws {
        try await with { fixture in
            let id = try await fixture.add()
            let before = fixture.server.methods.count
            await fixture.tools.open(fixture.store)
            #expect(fixture.tools.entries.map(\.id) == [id])
            #expect(fixture.server.methods.count == before)
        }
    }

    @Test func aServerIsSavedOnlyWhenItAnswered() async throws {
        try await with { fixture in
            fixture.server.state.withLock { $0.token = "other" }
            #expect(await fixture.tools.add(MCPFixture.draft) == .failed("This server did not accept the token."))
            #expect(fixture.tools.entries.isEmpty && fixture.secrets.all.isEmpty)
            #expect(try await fixture.store.mcpServers().isEmpty)

            fixture.server.state.withLock { $0.token = "t1" }
            let id = try await fixture.add()
            let entry = try #require(fixture.tools.entry(id))
            #expect(entry.server.name == "Linear" && entry.server.connectedAt != nil)
            // Every tool starts with a question in each chat.
            #expect(entry.tools.map(\.choice) == [.chat])
            #expect(fixture.secrets.all == [id: .token("t1")])
        }
    }

    /// The token is only in the keychain: in no table and in no value of the model.
    @Test func theTokenIsNowhereElse() async throws {
        try await with { fixture in
            var draft = MCPFixture.draft
            draft.token = "tokencanary7"
            guard case .added = await fixture.tools.add(draft) else { return #expect(Bool(false), "not added") }
            let entries = try await fixture.store.mcpServers()
            #expect(!String(describing: entries).contains("tokencanary7"))
            #expect(!String(describing: fixture.tools.entries).contains("tokencanary7"))
        }
    }

    @Test func offlineAddsAndChecksNothing() async throws {
        try await with { fixture in
            let id = try await fixture.add()
            let before = fixture.server.methods.count
            fixture.network.setOffline(true)
            #expect(await fixture.tools.add(MCPFixture.draft) == .failed("Off while Offline is on."))
            await fixture.tools.checkAgain(id)
            #expect(fixture.server.methods.count == before)
            #expect(ConnectedToolsHost.rows(fixture.tools).first?.state(isOffline: true) == "Off while Offline is on.")
        }
    }

    @Test func whatTheOwnerTypedIsCheckedBeforeAnythingIsContacted() async throws {
        try await with { fixture in
            var draft = MCPFixture.draft
            for change in [
                { (draft: inout ConnectedTools.Draft) in draft.name = "  " },
                { $0.address = "http://mcp.example.org" }, { $0.address = "https://me:pw@mcp.example.org" },
                { $0.token = "two words" }, { $0.kind = .program },
            ] {
                draft = MCPFixture.draft
                change(&draft)
                #expect(draft.problem != nil)
                guard case .failed = await fixture.tools.add(draft) else {
                    Issue.record("added \(draft)")
                    continue
                }
            }
            #expect(fixture.server.methods.isEmpty)
        }
    }

    @Test func checkAgainFindsAChangedToolAndTheRowSaysSo() async throws {
        try await with { fixture in
            let id = try await fixture.add(.always)
            fixture.server.state.withLock { $0.tools = [("create_issue", "Other words."), ("new", "n")] }
            await fixture.tools.checkAgain(id)
            let row = try #require(ConnectedToolsHost.rows(fixture.tools).first)
            #expect(row.tools.map(\.changed) == [true, false])
            #expect(row.state(isOffline: false) == "1 changed. Check it again.")
            await fixture.tools.choose(.every, for: row.tools[0])
            #expect(fixture.tools.entry(id)?.tools.map(\.choice) == [.every, .chat])
            #expect(ConnectedToolsHost.rows(fixture.tools).first?.state(isOffline: false) == "2 tools")
        }
    }

    /// Settings still shows an older list when the owner sets all tools at once.
    @Test func setAllReachesOnlyTheToolsThatWereShown() async throws {
        try await with { fixture in
            let id = try await fixture.add()
            let shown = try #require(fixture.tools.entry(id)?.tools)
            fixture.server.state.withLock { $0.tools = [("create_issue", "Makes one."), ("delete_all", "Deletes.")] }
            await fixture.tools.checkAgain(id)
            let notice = await fixture.tools.chooseAll(.always, of: id, seen: shown)
            #expect(notice == "1 tool changed while you were choosing, so its setting stayed. Look at it again.")
            #expect(fixture.tools.entry(id)?.tools.map(\.choice) == [.always, .chat])
            #expect(await fixture.tools.chooseAll(.off, of: id, seen: fixture.tools.entry(id)?.tools ?? []) == nil)
        }
    }

    @Test func removeTakesTheSecretAndTheToolsAndEndsTheSession() async throws {
        try await with { fixture in
            let id = try await fixture.add()
            await fixture.tools.checkAgain(id)
            let closes = fixture.server.closes
            // A keychain that refuses keeps the server, so its token is not left behind without a row.
            fixture.secrets.refuse(true)
            #expect(await fixture.tools.remove(id) == "Halo could not remove the token from the keychain.")
            #expect(fixture.tools.entries.count == 1)
            fixture.secrets.refuse(false)
            #expect(await fixture.tools.remove(id) == nil)
            #expect(fixture.tools.entries.isEmpty && fixture.secrets.all.isEmpty)
            #expect(try await fixture.store.mcpServers().isEmpty)
            try await mcpWait { fixture.server.closes == closes + 1 }
        }
    }

    @Test func resetKeepsServersAndTokensAndAsksAgain() async throws {
        try await with { fixture in
            let id = try await fixture.add(.always)
            await fixture.tools.reset()
            #expect(fixture.tools.entry(id)?.tools.map(\.choice) == [.chat])
            #expect(fixture.secrets.all == [id: .token("t1")])
        }
    }

    @Test func aSessionEndsAfterItsIdleTime() async throws {
        let fixture = try await MCPFixture(idle: .milliseconds(50))
        let id = try await fixture.add()
        let closes = fixture.server.closes
        try await fixture.tools.use(id) { _ in }
        try await mcpWait { fixture.server.closes == closes + 1 }
        await fixture.close()
    }

    /// A program can end between two calls. The next call starts it again and does not fail first.
    @Test func aSessionThatIsOverIsNotUsedAgain() async throws {
        try await with { fixture in
            let id = try await fixture.add()
            let starts = { fixture.server.methods.filter { $0 == .initialize }.count }
            try await fixture.tools.use(id) { _ in }
            try await fixture.tools.use(id) { _ in }
            #expect(starts() == 2)
            fixture.server.state.withLock { $0.isOver = true }
            try await fixture.tools.use(id) { _ in }
            #expect(starts() == 3)
        }
    }

    @Test func signOutForgetsTheSignInAndKeepsTheServer() async throws {
        try await with { fixture in
            let id = try await fixture.add()
            let session = MCPSecret.Session(
                tokens: .init(access: "a"), client: .init(id: "c"), tokenEndpoint: "https://a.example/t",
                resource: "https://mcp.example.org/v1")
            #expect(await fixture.tools.finishSignIn(id, session: session) == nil)
            #expect(fixture.tools.signedIn == [id])
            fixture.tools.signOut(id)
            #expect(fixture.secrets.all.isEmpty && fixture.tools.signedIn.isEmpty)
            #expect(fixture.tools.status(of: id) == .signedOut)
            #expect(fixture.tools.entries.count == 1)
        }
    }

    @Test func thisBuildOffersNoPrograms() {
        #expect(!AddConnectedTool(phase: .form).offersPrograms)
        #expect(!ConnectedToolsOffer.isEnabled)
    }
}
