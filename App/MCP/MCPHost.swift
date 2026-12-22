import Foundation
import HaloCore
import Observation

/// Calls to connected tools (add-agent-tools D11): what a run offers, who allowed what, the card of each call, and the
/// call itself. Permission is in memory only.
///
/// **The seam for Ask.** The runner of add-agent-tools D3 adds connected tools with four calls, and nothing else here
/// knows Ask:
/// 1. `offered(for:)` with the message, once per answer: append `map(\.offered)` to `LLMRequest.tools`, and keep the list.
/// 2. `call(_:offered:chatID:replyID:hasReadOutsideText:slot:)` for a call whose name is in that list. Then
///    `AgentRun.read(outside: true)` when `isOutside`, and `AgentRun.answer(call, result)`.
/// 3. `cards[replyID]` under the answer (`AskSendCardView`), and `answer(_:_:)` for its buttons.
/// 4. `forget(chatID:)` for a retried chat, and `removeCards(of:)` for an answer that is deleted or erased. A branched
///    chat has another id, so it starts without permission.
@MainActor @Observable final class MCPHost {
    /// The place in line for the language model. A run gives it back while it waits for the owner and the server.
    struct Slot {
        var giveBack: () async -> Void = {}
        var takeAgain: () async -> Void = {}
    }

    struct Outcome: Equatable {
        /// What the model reads next.
        var result: Result<String, AgentCallError>
        /// The result holds words of the server, so the run has read outside text and its answer is third-party.
        var isOutside = false
        /// The card as it ended, for the step table. Nil when nothing was shown.
        var card: MCPSendCard?
    }

    let tools: ConnectedTools
    private let records: any MCPCallRecords
    /// The cards of each reply, oldest first.
    private(set) var cards: [String: [MCPSendCard]] = [:]
    @ObservationIgnored private var grants = MCPGrants()
    @ObservationIgnored private var waiting: [String: CheckedContinuation<Answer, Never>] = [:]
    /// Calls that were sent and never answered. The same call again in the same reply is refused; any other call of
    /// that tool asks first (`MCPCallRecords.lastCallIsUnknown`).
    @ObservationIgnored private var unknown: [String: Set<LLMToolCall>] = [:]
    @ObservationIgnored private let waitTime: Duration
    /// Says a line to VoiceOver.
    @ObservationIgnored private let announce: (String) -> Void

    private enum Answer: Equatable {
        case action(MCPSendCard.Action)
        case end(MCPLogLine.CardEnd)
    }

    init(
        tools: ConnectedTools, records: any MCPCallRecords, waitTime: Duration = .seconds(MCPGrants.waitSeconds),
        announce: @escaping (String) -> Void = { _ in }
    ) {
        self.tools = tools
        self.records = records
        self.waitTime = waitTime
        self.announce = announce
        tools.permissionsEnd = { [weak self] server in self?.endPermissions(of: server) }
    }

    /// The connected tools for one answer, best first. None while Offline is on.
    func offered(for message: String) -> [MCPToolRecord] {
        guard !tools.isOffline else { return [] }
        return MCPOffer.choose(
            from: tools.entries.flatMap(\.tools), message: message,
            servers: Dictionary(tools.entries.map { ($0.id, $0.server.name) }) { first, _ in first })
    }

    // MARK: One call

    /// Runs one call: asks the owner when it must, sends it at most once, and says what came of it. Stop ends it, and
    /// the outcome then says how far it came.
    func call(
        _ call: LLMToolCall, offered: [MCPToolRecord], chatID: String, replyID: String, hasReadOutsideText: Bool,
        slot: Slot = Slot()
    ) async -> Outcome {
        guard let seen = offered.first(where: { $0.name == call.name }) else {
            return Outcome(result: .failure(AgentCallError("there is no tool \(call.name)")))
        }
        guard unknown[replyID]?.contains(call) != true else {
            return Outcome(result: .failure(Self.sentWithoutAnswer))
        }
        let arguments: MCPArguments
        let current: (server: MCPServerRecord, tool: MCPToolRecord)
        do {
            arguments = try MCPArguments(call.arguments, schema: seen.schema)
            current = try self.current(seen)
        } catch {
            return Outcome(result: .failure(error))
        }
        var card = MCPSendCard(
            id: UUID().uuidString.lowercased(), server: current.server.name, address: current.server.address,
            kind: current.server.kind, tool: seen.name, arguments: arguments.shown, state: .running)
        let record = MCPCallRecord(
            id: card.id, chatID: chatID, replyID: replyID, serverID: seen.serverID, tool: seen.name,
            destination: .init(name: card.server, address: card.address, kind: card.kind),
            arguments: arguments.json, state: .proposed)
        // A record that cannot be read may hide a call that nobody knows the outcome of.
        let lastCallUnknown =
            (try? await records.lastCallIsUnknown(chatID: chatID, serverID: seen.serverID, tool: seen.name)) ?? true
        let need = grants.need(
            for: current.tool, chatID: chatID, hasReadOutsideText: hasReadOutsideText,
            lastCallUnknown: lastCallUnknown)
        if case .refuse(let reason) = need { return Outcome(result: .failure(AgentCallError(reason))) }

        await slot.giveBack()
        let outcome: Outcome
        if case .ask(let buttons) = need {
            card.state = .waiting
            card.buttons = buttons
            card.problem = lastCallUnknown ? MCPSendCard.earlierUnknown : nil
            outcome = await ask(call, arguments, seen: seen, card: card, record: record)
        } else {
            outcome = await send(call, arguments, seen: seen, card: card, record: record)
        }
        if let card = outcome.card { show(card, in: replyID) }
        await slot.takeAgain()
        return outcome
    }

    /// Shows the card, waits for the owner, and goes on with what they chose.
    private func ask(
        _ call: LLMToolCall, _ arguments: MCPArguments, seen: MCPToolRecord, card: MCPSendCard, record: MCPCallRecord
    ) async -> Outcome {
        var card = card
        do {
            try await records.propose(record)
        } catch {
            // The answer is gone, or the library cannot be written. No card is better than one that will not last.
            return Outcome(result: .failure(Self.notRecorded))
        }
        show(card, in: record.replyID)
        // Here and not in the view, which appears again whenever the thread scrolls.
        announce(MCPSendCard.waitingForYou)
        let answer = await answer(to: card.id)
        card.buttons = []
        card.problem = nil
        let end: MCPLogLine.CardEnd
        switch answer {
        case .action(.allowInThisChat), .action(.allowOnce):
            if answer == .action(.allowInThisChat) { grants.allowInChat(seen, chatID: record.chatID) }
            return await send(call, arguments, seen: seen, card: card, record: record)
        case .action(.dontAllow): end = .declined
        case .end(let reason): end = reason
        }
        await finished { try await $0.decline(id: record.id) }
        log(MCPLogLine.card(end))
        card.state = .declined
        card.problem = Self.problem(end)
        return Outcome(result: .failure(Self.refusal(end)), card: card)
    }

    /// Records the call, sends it once, and records what came of it.
    private func send(
        _ call: LLMToolCall, _ arguments: MCPArguments, seen: MCPToolRecord, card: MCPSendCard, record: MCPCallRecord
    ) async -> Outcome {
        var card = card
        let clock = ContinuousClock()
        let started = clock.now
        // Settings may have changed while the card waited, and connecting compares the tools with what the owner saw.
        // What they allowed must still be what is called.
        func check() throws { do { _ = try self.current(seen) } catch { throw Withdrawn(error: error) } }
        // Offline ends what was allowed before it, also when it is off again by the time the server is connected.
        let permit = tools.egress.permit()
        do {
            try check()
            try Task.checkCancellation()
            // Before the first byte. The request is made only from what the library kept.
            guard try await records.begin(record).arguments == arguments.json else {
                await finished { try await $0.end(id: record.id, .failed) }
                throw Unrecorded()
            }
        } catch {
            await finished { try await $0.decline(id: record.id) }
            card.state = .declined
            card.problem = error is Withdrawn ? Self.withdrawn : error is CancellationError ? nil : Self.unrecorded
            let reason = (error as? Withdrawn)?.error ?? Self.notRecorded
            // A call that needed no card has none now either: it did not happen.
            let wasShown = cards[record.replyID]?.contains { $0.id == card.id } == true
            return Outcome(result: .failure(reason), card: wasShown ? card : nil)
        }
        card.state = .running
        show(card, in: record.replyID)

        var outcome: Outcome
        var reason: String?
        do {
            let result = try await tools.use(seen.serverID) { connection in
                try check()
                guard (try? tools.egress.check(permit)) != nil else { throw MCPFailure.offline }
                return try await connection.call(name: seen.name, arguments: arguments)
            }
            card.state = result.isError ? .refused : .sent
            card.leftOut = result.leftOut
            let text = result.prompt()
            outcome = Outcome(
                result: result.isError ? .failure(AgentCallError("the tool failed: \(text)")) : .success(text),
                isOutside: true)
        } catch let withdrawn as Withdrawn {
            reason = "changed"
            card.state = .failed
            card.problem = Self.withdrawn
            outcome = Outcome(result: .failure(withdrawn.error))
        } catch {
            // An error before the call itself means that none of the arguments left.
            let error = error as? MCPCallError ?? MCPCallError(MCPFailure(error), reach: .notSent)
            reason = error.failure.code
            card.problem = error.failure.sentence
            switch error.reach {
            case .notSent:
                card.state = .failed
                outcome = Outcome(result: .failure(AgentCallError("nothing was sent. \(error.failure.sentence)")))
            case .answered:
                card.state = .refused
                outcome = Outcome(result: .failure(AgentCallError("the server refused it. \(error.failure.sentence)")))
                if case .server(_, let message) = error.failure, !message.isEmpty {
                    let words = MCPCatalog.CallResult(text: message).prompt(tokens: 150)
                    outcome = Outcome(
                        result: .failure(AgentCallError("the server refused it: \(words)")), isOutside: true)
                }
            case .unknown:
                card.state = .unknown
                unknown[record.replyID, default: []].insert(call)
                outcome = Outcome(result: .failure(Self.sentWithoutAnswer))
            }
        }
        let state: MCPCallRecord.State =
            switch card.state {
            case .sent: .sent
            case .refused: .refused
            case .failed: .failed
            case .waiting, .running, .unknown, .declined: .unknown
            }
        await finished { try await $0.end(id: record.id, state) }
        log(
            MCPLogLine.call(
                ok: card.state == .sent, milliseconds: Int(started.duration(to: clock.now) / .milliseconds(1)),
                reason: reason ?? (card.state == .refused ? "tool" : nil)))
        outcome.card = card
        return outcome
    }

    /// Writes how a call ended, in a task that Stop does not cancel. When it cannot be written, the row says `sending`,
    /// which counts as unknown, or `proposed`, which the next launch declines.
    private func finished(_ write: @escaping @Sendable (any MCPCallRecords) async throws -> Void) async {
        await Task { [records] in
            do {
                try await write(records)
            } catch {
                log(MCPLogLine.recordFailed)
            }
        }.value
    }

    private struct Unrecorded: Error {}
    private struct Withdrawn: Error { var error: AgentCallError }

    /// The tool as Settings has it now. It throws when it is gone, off, or not the one that was offered.
    private func current(_ seen: MCPToolRecord) throws(AgentCallError) -> (server: MCPServerRecord, tool: MCPToolRecord)
    {
        guard let entry = tools.entry(seen.serverID), let tool = entry.tools.first(where: { $0.name == seen.name })
        else { throw AgentCallError("the owner removed that tool.") }
        guard tool.choice != .off else { throw AgentCallError("the owner turned that tool off.") }
        guard !tool.changed, tool.digest == seen.digest else {
            throw AgentCallError("that tool changed, so it is off until the owner checks it in Settings.")
        }
        return (entry.server, tool)
    }

    // MARK: The owner's answer

    /// A button of a waiting card. A second press finds no waiting card and does nothing.
    func answer(_ cardID: String, _ action: MCPSendCard.Action) { finish(cardID, .action(action)) }

    private func answer(to cardID: String) async -> Answer {
        let limit = Task { [waitTime] in
            try await Task.sleep(for: waitTime)
            self.finish(cardID, .end(.timedOut))
        }
        defer { limit.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: .end(.stopped))
                } else if tools.isOffline {
                    continuation.resume(returning: .end(.offline))
                } else {
                    waiting[cardID] = continuation
                }
            }
        } onCancel: {
            Task { @MainActor in self.finish(cardID, .end(.stopped)) }
        }
    }

    private func finish(_ cardID: String, _ answer: Answer) {
        waiting.removeValue(forKey: cardID)?.resume(returning: answer)
    }

    // MARK: Permission

    /// A retried chat starts without permission.
    func forget(chatID: String) { grants.forget(chatID: chatID) }

    /// The arguments on a card can hold words of an item, so they go with the answer.
    func removeCards(of replyID: String) {
        for card in cards.removeValue(forKey: replyID) ?? [] { finish(card.id, .end(.stopped)) }
        unknown[replyID] = nil
    }

    private func endPermissions(of server: String?) {
        if let server { return grants.forget(serverID: server) }
        grants.forgetAll()
        if tools.isOffline { for id in Array(waiting.keys) { finish(id, .end(.offline)) } }
    }

    // MARK: Words

    private static let withdrawn = "This tool was turned off, or it changed. Check it in Settings."
    private static let unrecorded = "Halo could not save the call in your library."
    static let notRecorded = AgentCallError("nothing was sent, because Halo could not record the call.")

    static let sentWithoutAnswer = AgentCallError(
        "it was sent and no answer came, so it may have worked. Do not call it again. Tell the owner to check.")

    private static func refusal(_ end: MCPLogLine.CardEnd) -> AgentCallError {
        switch end {
        case .declined: AgentCallError("the owner did not allow it, so nothing was sent. Do not call it again.")
        case .timedOut: AgentCallError("the owner did not answer, so nothing was sent.")
        case .stopped: AgentCallError("the owner stopped the answer, so nothing was sent.")
        case .offline: AgentCallError("nothing was sent, because Offline is on.")
        }
    }

    private static func problem(_ end: MCPLogLine.CardEnd) -> String? {
        switch end {
        case .declined, .stopped: nil
        case .timedOut: "You did not answer within five minutes."
        case .offline: MCPFailure.offline.sentence
        }
    }

    private func show(_ card: MCPSendCard, in replyID: String) {
        var shown = cards[replyID] ?? []
        if let index = shown.firstIndex(where: { $0.id == card.id }) { shown[index] = card } else { shown.append(card) }
        cards[replyID] = shown
    }

    private func log(_ line: String) { HaloLog.llm.notice("\(line, privacy: .public)") }
}

/// The library cannot keep a call yet: its table comes with task 1a of `record-ask-outcomes`. Until then nothing can be
/// sent, whatever `ConnectedToolsOffer` says, because a call that left the Mac must never look unsent.
nonisolated struct MCPNoCallRecords: MCPCallRecords {
    struct Missing: Error {}

    func propose(_ call: MCPCallRecord) async throws { throw Missing() }
    func begin(_ call: MCPCallRecord) async throws -> MCPCallRecord { throw Missing() }
    func end(id: String, _ state: MCPCallRecord.State) async throws { throw Missing() }
    func decline(id: String) async throws { throw Missing() }
    func lastCallIsUnknown(chatID: String, serverID: String, tool: String) async throws -> Bool { throw Missing() }
}
