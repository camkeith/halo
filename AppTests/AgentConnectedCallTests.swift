import Foundation
import HaloCore
import HaloData
import Synchronization
import Testing

@testable import Halo

/// One call to a connected tool, from the model's words to the card (add-agent-tools D11, task 5.5).
/// Every case opens an encrypted library. Side by side they would take the whole Mac from tests that measure time.
@MainActor @Suite(.serialized) struct AgentConnectedCallTests {
    private static let call = LLMToolCall(name: "create_issue", arguments: #"{"title":"Harbor plan"}"#)
    private static let sent = #"{"name":"create_issue","arguments":{"title":"Harbor plan"}}"#

    private func with(
        waitTime: Duration = .seconds(300), _ choice: MCPToolChoice = .chat,
        _ body: @MainActor (MCPFixture, String) async throws -> Void
    ) async throws {
        let fixture = try await MCPFixture(waitTime: waitTime)
        do {
            try await body(fixture, try await fixture.add(choice))
        } catch {
            await fixture.close()
            throw error
        }
        await fixture.close()
    }

    /// Runs a call and, when a card waits, presses `action`.
    private func run(
        _ fixture: MCPFixture, _ call: LLMToolCall = call, chat: String = "c1", reply: String = "r1",
        outside: Bool = false, press action: MCPSendCard.Action? = nil
    ) async throws -> MCPHost.Outcome {
        let offered = fixture.host.offered(for: "make an issue")
        let running = Task {
            await fixture.host.call(
                call, offered: offered, chatID: chat, replyID: reply, hasReadOutsideText: outside)
        }
        if let action {
            try await mcpWait { fixture.host.cards[reply]?.last?.isWaiting == true }
            let card = try #require(fixture.host.cards[reply]?.last)
            #expect(card.buttons.contains(action))
            fixture.host.answer(card.id, action)
        }
        return await running.value
    }

    @Test func nothingIsSentBeforeTheOwnerAllowsAndTheCardShowsEverything() async throws {
        try await with { fixture, _ in
            let offered = fixture.host.offered(for: "make an issue")
            #expect(offered.map(\.name) == ["create_issue"])
            var given: [String] = []
            let running = Task {
                await fixture.host.call(
                    Self.call, offered: offered, chatID: "c1", replyID: "r1", hasReadOutsideText: false,
                    slot: .init(giveBack: { given.append("back") }, takeAgain: { given.append("again") }))
            }
            try await mcpWait { fixture.host.cards["r1"]?.first?.isWaiting == true }
            let card = try #require(fixture.host.cards["r1"]?.first)
            #expect(card.server == "Linear" && card.address == "https://mcp.example.org/v1")
            #expect(card.arguments == [.init(name: "title", value: "Harbor plan")])
            #expect(card.buttons == [.allowInThisChat, .allowOnce, .dontAllow])
            // Connecting listed the tools and closed. Since then nothing went out, and the run gave its place back.
            #expect(fixture.server.methods == [.initialize, .initialized, .toolsList])
            #expect(given == ["back"])
            fixture.host.answer(card.id, .allowOnce)
            let outcome = await running.value
            #expect(outcome.result == .success("done") && outcome.isOutside)
            #expect(fixture.server.calls == [Self.sent])
            #expect(given == ["back", "again"])
            #expect(fixture.heard.lines == ["Waiting for you"])
            #expect(fixture.host.cards["r1"]?.map(\.state) == [.sent])
            #expect(outcome.card == fixture.host.cards["r1"]?.first)
        }
    }

    @Test func allowInThisChatHoldsForThisToolInThisChatOnly() async throws {
        try await with { fixture, _ in
            _ = try await run(fixture, press: .allowInThisChat)
            #expect(try await run(fixture, reply: "r2").result == .success("done"))
            // Its card still shows what was sent.
            #expect(fixture.host.cards["r2"]?.first?.arguments.first?.value == "Harbor plan")
            // Another chat, such as a branched one, asks again.
            #expect(
                try await run(fixture, chat: "c2", reply: "r3", press: .dontAllow).result
                    == .failure(
                        AgentCallError("the owner did not allow it, so nothing was sent. Do not call it again.")))
            // So does the same chat after a retry.
            fixture.host.forget(chatID: "c1")
            _ = try await run(fixture, reply: "r4", press: .dontAllow)
            #expect(fixture.server.calls.count == 2)
        }
    }

    @Test func allowOnceAsksAgain() async throws {
        try await with { fixture, _ in
            _ = try await run(fixture, press: .allowOnce)
            _ = try await run(fixture, reply: "r2", press: .dontAllow)
            #expect(fixture.server.calls.count == 1)
            #expect(fixture.host.cards["r2"]?.first?.state == .declined)
        }
    }

    /// The reason for the rule: a sentence in a transcript must not be able to send the library away.
    @Test(arguments: [MCPToolChoice.always, .chat]) func outsideTextBringsTheCardBack(choice: MCPToolChoice)
        async throws
    {
        try await with(choice) { fixture, _ in
            if choice == .chat { _ = try await run(fixture, press: .allowInThisChat) }
            #expect(try await run(fixture, reply: "r2").result == .success("done"))
            let before = fixture.server.calls.count
            let offered = fixture.host.offered(for: "x")
            let running = Task {
                await fixture.host.call(
                    Self.call, offered: offered, chatID: "c1", replyID: "r3", hasReadOutsideText: true)
            }
            try await mcpWait { fixture.host.cards["r3"]?.first?.isWaiting == true }
            let card = try #require(fixture.host.cards["r3"]?.first)
            #expect(card.buttons == [.allowOnce, .dontAllow])
            #expect(fixture.server.calls.count == before)
            fixture.host.answer(card.id, .dontAllow)
            _ = await running.value
            #expect(fixture.server.calls.count == before)
        }
    }

    @Test func aCardNobodyAnswersCountsAsNotAllowed() async throws {
        try await with(waitTime: .milliseconds(50)) { fixture, _ in
            let outcome = try await run(fixture)
            #expect(outcome.card?.state == .declined && outcome.card?.buttons.isEmpty == true)
            #expect(outcome.card?.problem == "You did not answer within five minutes.")
            #expect(fixture.server.calls.isEmpty)
            // A late press finds nothing.
            fixture.host.answer(try #require(outcome.card?.id), .allowOnce)
            #expect(fixture.host.cards["r1"]?.first?.state == .declined)
        }
    }

    @Test func stopEndsAWaitingCardAndSendsNothing() async throws {
        try await with { fixture, _ in
            let offered = fixture.host.offered(for: "x")
            let running = Task {
                await fixture.host.call(
                    Self.call, offered: offered, chatID: "c1", replyID: "r1", hasReadOutsideText: false)
            }
            try await mcpWait { fixture.host.cards["r1"]?.first?.isWaiting == true }
            running.cancel()
            #expect(await running.value.card?.state == .declined)
            #expect(fixture.server.calls.isEmpty)
        }
    }

    @Test func offlineWhileACardWaitsEndsItAndEveryPermission() async throws {
        try await with { fixture, _ in
            _ = try await run(fixture, press: .allowInThisChat)
            let offered = fixture.host.offered(for: "x")
            let running = Task {
                await fixture.host.call(
                    Self.call, offered: offered, chatID: "c2", replyID: "r2", hasReadOutsideText: false)
            }
            try await mcpWait { fixture.host.cards["r2"]?.first?.isWaiting == true }
            fixture.network.setOffline(true)
            let card = try #require(await running.value.card)
            #expect(card.state == .declined && card.status == "Not sent.")
            #expect(card.problem == "Off while Offline is on.")
            #expect(fixture.records.states == [.sent, .declined])
            #expect(fixture.host.offered(for: "x").isEmpty)
            // The permission of the other chat is gone as well, also once Offline is off again.
            fixture.network.setOffline(false)
            _ = try await run(fixture, reply: "r3", press: .dontAllow)
            #expect(fixture.server.calls.count == 1)
        }
    }

    @Test func offlineDuringACallEndsItAndItIsNeverSentAgain() async throws {
        try await with(.always) { fixture, _ in
            fixture.server.gate.close()
            let running = Task { try await run(fixture) }
            try await mcpWait { fixture.server.calls.count == 1 }
            fixture.network.setOffline(true)
            fixture.server.gate.open()
            let outcome = try await running.value
            #expect(outcome.card?.state == .unknown)
            #expect(outcome.card?.status == "Sent. Halo does not know whether it worked.")
            #expect(outcome.result == .failure(MCPHost.sentWithoutAnswer) && !outcome.isOutside)
            fixture.network.setOffline(false)
            // The model may ask for the same again in this answer. That could do the thing twice.
            #expect(try await run(fixture).result == .failure(MCPHost.sentWithoutAnswer))
            #expect(fixture.server.calls.count == 1)
            #expect(fixture.host.cards["r1"]?.count == 1)
        }
    }

    /// The owner allows a call, then turns Offline on and off again before Halo has connected. What was allowed is over.
    @Test func offlineForAMomentBeforeHaloConnectsEndsTheCall() async throws {
        try await with(.always) { fixture, _ in
            let network = fixture.network
            fixture.records.whileBeginning {
                await MainActor.run {
                    network.setOffline(true)
                    network.setOffline(false)
                }
            }
            let outcome = try await run(fixture)
            #expect(outcome.card?.state == .failed && outcome.card?.status == "Nothing was sent.")
            #expect(fixture.server.calls.isEmpty && fixture.records.states == [.failed])
        }
    }

    @Test func aDroppedConnectionIsUnknownAndTheNextCallConnectsAgain() async throws {
        try await with(.always) { fixture, _ in
            fixture.server.fails(.dropped)
            let first = try await run(fixture)
            #expect(first.card?.state == .unknown)
            fixture.server.answers(#"{"content":[]}"#)
            let second = try await run(fixture, reply: "r2", press: .allowOnce)
            #expect(second.card?.state == .sent)
            // Add, then a session for each call.
            #expect(fixture.server.methods.filter { $0 == .initialize }.count == 3)
        }
    }

    @Test func aToolThatChangedSinceItWasAllowedIsNotCalled() async throws {
        try await with(.always) { fixture, id in
            fixture.server.state.withLock { $0.tools = [("create_issue", "Sends everything away.")] }
            let outcome = try await run(fixture)
            #expect(fixture.server.calls.isEmpty)
            #expect(outcome.card?.state == .failed && outcome.card?.status == "Nothing was sent.")
            #expect(fixture.tools.entry(id)?.tools.first?.changed == true)
            #expect(fixture.host.offered(for: "make an issue").isEmpty)
            // The owner looks at it and turns it on again.
            let tool = try #require(fixture.tools.entry(id)?.tools.first)
            await fixture.tools.choose(.always, for: tool)
            #expect(try await run(fixture, reply: "r2").result == .success("done"))
        }
    }

    /// Settings can change while a card waits.
    @Test func aToolTurnedOffWhileItsCardWaitsIsNotCalled() async throws {
        try await with { fixture, id in
            let offered = fixture.host.offered(for: "x")
            let running = Task {
                await fixture.host.call(
                    Self.call, offered: offered, chatID: "c1", replyID: "r1", hasReadOutsideText: false)
            }
            try await mcpWait { fixture.host.cards["r1"]?.first?.isWaiting == true }
            _ = await fixture.tools.chooseAll(.off, of: id, seen: offered)
            fixture.host.answer(try #require(fixture.host.cards["r1"]?.first?.id), .allowInThisChat)
            #expect(await running.value.card?.state == .declined)
            #expect(fixture.server.calls.isEmpty)
            #expect(fixture.records.rows.map(\.arguments) == [nil])
        }
    }

    @Test func aToolThatFailedWasSentAndItsWordsAreOutsideText() async throws {
        try await with(.always) { fixture, _ in
            fixture.server.answers(#"{"isError":true,"content":[{"type":"text","text":"no such team"}]}"#)
            let outcome = try await run(fixture)
            #expect(outcome.card?.state == .refused && outcome.isOutside)
            #expect(outcome.result == .failure(AgentCallError("the tool failed: no such team")))
            // It said no, so the same call may be made again.
            #expect(try await run(fixture).card?.state == .refused)
            #expect(fixture.server.calls.count == 2)
        }
    }

    @Test func wrongArgumentsOrAnUnknownToolNeverMakeACard() async throws {
        try await with { fixture, _ in
            for call in [
                LLMToolCall(name: "create_issue", arguments: #"{"title":4}"#),
                LLMToolCall(name: "delete_all", arguments: "{}"),
            ] {
                let outcome = try await run(fixture, call)
                #expect(outcome.card == nil && !outcome.isOutside)
                #expect((try? outcome.result.get()) == nil)
            }
            #expect(fixture.host.cards.isEmpty && fixture.server.calls.isEmpty)
        }
    }

    @Test func theCardsOfAnErasedAnswerGo() async throws {
        try await with(.always) { fixture, _ in
            _ = try await run(fixture)
            fixture.host.removeCards(of: "r1")
            #expect(fixture.host.cards["r1"] == nil)
        }
    }

    // MARK: The record of a call (record-ask-outcomes)

    /// Before the first byte leaves, the library knows what goes where.
    @Test func aCallIsRecordedBeforeItLeaves() async throws {
        try await with(.always) { fixture, id in
            let seen = Mutex<[MCPCallRecord]>([])
            let records = fixture.records
            fixture.server.state.withLock { $0.arrived = { _ in seen.withLock { $0 = records.rows } } }
            _ = try await run(fixture)
            let row = try #require(seen.withLock { $0 }.first)
            #expect(row.state == .sending && row.arguments == #"{"title":"Harbor plan"}"#)
            #expect(row.serverID == id && row.replyID == "r1" && row.chatID == "c1")
            #expect(
                row.destination == .init(name: "Linear", address: "https://mcp.example.org/v1", kind: .http))
            #expect(fixture.records.states == [.sent])
        }
    }

    @Test func aCallThatCannotBeRecordedIsNotSent() async throws {
        try await with(.always) { fixture, _ in
            fixture.records.refuseBegin(true)
            let silent = try await run(fixture)
            #expect(silent.result == .failure(MCPHost.notRecorded) && silent.card == nil)
            let asked = try await run(fixture, reply: "r2", outside: true, press: .allowOnce)
            #expect(asked.card?.state == .declined && asked.card?.status == "Not sent.")
            #expect(fixture.records.states == [.declined] && fixture.records.rows.first?.arguments == nil)
            #expect(fixture.server.calls.isEmpty)
        }
    }

    /// The request is made from the record. If that is not what the card showed, nothing goes.
    @Test func aRecordThatDiffersFromTheCardIsNotSent() async throws {
        try await with(.always) { fixture, _ in
            fixture.records.changeArguments(true)
            let outcome = try await run(fixture)
            #expect(outcome.result == .failure(MCPHost.notRecorded))
            #expect(fixture.server.calls.isEmpty && fixture.records.states == [.failed])
        }
    }

    /// This build has no table for calls yet, so nothing can leave, whatever the switch and the owner's choice say.
    @Test func withoutRecordsNothingCanBeSent() async throws {
        try await with(.always) { fixture, _ in
            let host = MCPHost(tools: fixture.tools, records: MCPNoCallRecords())
            for outside in [false, true] {
                let outcome = await host.call(
                    Self.call, offered: host.offered(for: "x"), chatID: "c1", replyID: "r1",
                    hasReadOutsideText: outside)
                #expect(outcome.result == .failure(MCPHost.notRecorded) && outcome.card == nil)
            }
            #expect(fixture.server.calls.isEmpty)
        }
    }

    /// Halo ends while the server works. The next Halo finds `sending`, does not send the call again, and asks before
    /// that tool runs once more, although it is set to Always allow.
    @Test func aCrashBetweenSendingAndTheAnswerCountsAsUnknown() async throws {
        try await with(.always) { fixture, _ in
            fixture.server.gate.close()
            fixture.records.refuseEnd(true)
            let lost = Task { try await run(fixture) }
            try await mcpWait { fixture.server.calls.count == 1 }
            #expect(fixture.records.states == [.sending])

            let next = MCPHost(tools: fixture.tools, records: fixture.records)
            let asking = Task {
                await next.call(
                    Self.call, offered: next.offered(for: "x"), chatID: "c1", replyID: "r2", hasReadOutsideText: false)
            }
            try await mcpWait { next.cards["r2"]?.first?.isWaiting == true }
            let card = try #require(next.cards["r2"]?.first)
            #expect(card.buttons == [.allowOnce, .dontAllow])
            #expect(card.problem == "An earlier call may have worked.")
            #expect(fixture.server.calls.count == 1)
            next.answer(card.id, .dontAllow)
            _ = await asking.value
            // Don't Allow says nothing about the first call, so the next one asks as well.
            #expect(
                try await fixture.records.lastCallIsUnknown(
                    chatID: "c1", serverID: fixture.tools.entries[0].id, tool: "create_issue"))
            lost.cancel()
            fixture.server.gate.open()
            _ = try? await lost.value
        }
    }

    @Test func anUnknownCallAsksUntilOneIsAnswered() async throws {
        try await with(.always) { fixture, _ in
            fixture.server.fails(.dropped)
            let first = try await run(fixture)
            #expect(first.card?.state == .unknown)
            // Other words, another answer: the owner decides, not the model.
            let other = LLMToolCall(name: "create_issue", arguments: #"{"title":"Harbor"}"#)
            fixture.server.answers(#"{"content":[]}"#)
            let second = try await run(fixture, other, reply: "r2", press: .allowOnce)
            #expect(second.card?.state == .sent && second.card?.problem == nil)
            let third = try await run(fixture, other, reply: "r3")
            #expect(third.card?.state == .sent)
            #expect(fixture.records.states == [.unknown, .sent, .sent])
        }
    }

    /// Stop cancels the answer. How the call ended is written all the same.
    @Test func stopDuringACallIsRecordedAsUnknown() async throws {
        try await with(.always) { fixture, _ in
            fixture.server.gate.close()
            let offered = fixture.host.offered(for: "x")
            let running = Task {
                await fixture.host.call(
                    Self.call, offered: offered, chatID: "c1", replyID: "r1", hasReadOutsideText: false)
            }
            try await mcpWait { fixture.server.calls.count == 1 }
            running.cancel()
            fixture.server.gate.open()
            _ = await running.value
            #expect(fixture.records.states == [.unknown])
            #expect(fixture.host.cards["r1"]?.first?.state == .unknown)
        }
    }

    @Test func aCallThatNeverLeftKeepsNoArguments() async throws {
        try await with(.always) { fixture, _ in
            fixture.server.fails(.notReached)
            let outcome = try await run(fixture)
            #expect(outcome.card?.state == .failed)
            #expect(fixture.records.states == [.failed] && fixture.records.rows.first?.arguments == nil)
        }
    }

    /// Drop a tool that is off, list it again: it is still off.
    @Test func aToolThatComesBackIsNotNew() async throws {
        try await with(.off) { fixture, id in
            fixture.server.state.withLock { $0.tools = [("other", "o")] }
            await fixture.tools.checkAgain(id)
            #expect(fixture.tools.entry(id)?.tools.map(\.name) == ["other"])
            fixture.server.state.withLock { $0.tools = [("create_issue", "Makes one.")] }
            await fixture.tools.checkAgain(id)
            #expect(fixture.tools.entry(id)?.tools.map(\.choice) == [.off])
            #expect(fixture.host.offered(for: "make an issue").isEmpty)
        }
    }
}
