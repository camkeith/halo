import Foundation
import HaloCore
import HaloData

/// The loop of add-agent-tools D3 around `stream`: a round asks the model, runs the calls it wrote in order, and gives
/// it their results, until it answers without a call or the last round, which offers no tools.
extension AskRunner {
    /// What the app gives Ask for tools.
    struct Agent: Sendable {
        /// Let Ask change your library.
        var changesLibrary: @Sendable () -> Bool
        /// Runs a tool that changes the library on the main actor (`AgentWriter`). Nil offers only the read tools.
        var write:
            (
                @Sendable (AgentToolName, AgentArguments, AgentTurn, AgentRun) async -> (AgentWriter.Outcome, AgentRun)
            )?
        /// `AgentOffer`'s switch and writers; tests turn them on.
        var enabled = AgentOffer.isEnabled
        var writers = AgentOffer.writers
    }

    struct ToolRun: Sendable {
        var output: LLMResult
        /// Sources of the numbers that the tools gave.
        var sources: [AskSourceRecord] = []
        /// The highest label of what the tools read.
        var label: TaintLabel = .firstParty
        /// Whether the answer changed the library, so a source of it may have moved.
        var changedLibrary = false
    }

    /// The tools of an answer with this model, or nil for none.
    func agentTools(for modelID: ModelSpec.ID) -> [LLMTool]? {
        guard let agent else { return nil }
        return AgentOffer.tools(
            for: modelID, changesLibrary: agent.write != nil && agent.changesLibrary(),
            memory: memory.isRead(by: modelID), enabled: agent.enabled, writers: agent.writers)
    }

    /// What Halo created or changed in earlier answers of this chat, oldest first, still in the library (D4).
    func changedItems(in earlier: [AskVersion]) async throws -> [(
        source: AgentRun.Source, item: AskPrompt.Tools.ChangedItem
    )] {
        var changed: [(source: AgentRun.Source, item: AskPrompt.Tools.ChangedItem)] = []
        for version in earlier {
            guard let reply = version.reply else { continue }
            for step in try await store.steps(replyID: reply.id) where step.state == .applied {
                guard step.itemKind == "note", let id = step.itemID,
                    let note = try await store.noteRecord(id: id), !note.isTrashed
                else { continue }
                changed.removeAll { $0.source.id == id }
                let title = note.title.flatMap { $0.isEmpty ? nil : $0 } ?? "Note"
                changed.append((AgentRun.Source(kind: "note", id: id), .init(kind: "note", title: title)))
            }
        }
        return Array(changed.suffix(AgentRun.maximumChangedItems))
    }

    /// Everything Halo created or changed in earlier answers of this chat, which counts as named by the owner (D6). A
    /// rename names the note it was asked for, not those whose links followed. A note that an answer with outside text
    /// only added to is not named: an order in that text could add a line first and trash the note in the next answer.
    /// `labels` are the answers' labels by version; none counts as outside text.
    func namedByEarlierChanges(in earlier: [AskVersion], labels: [String: TaintLabel?]) async throws -> Set<AgentItem> {
        var items: Set<AgentItem> = []
        for version in earlier {
            guard let reply = version.reply else { continue }
            let hadOutsideText = labels[version.id] != .some(.firstParty)
            for step in try await store.steps(replyID: reply.id) where step.state == .applied {
                if hadOutsideText, step.tool == AgentToolName.addToNote.rawValue { continue }
                if step.tool == AgentToolName.rename.rawValue {
                    if let kind = step.itemKind, let id = step.itemID { items.insert(AgentItem(kind: kind, id: id)) }
                } else {
                    items.formUnion(try await store.askStepItems(id: step.id))
                }
            }
        }
        return items
    }

    /// Whether the messages in the prompt or the earlier answers beside them hold text that is not the owner's: a part
    /// marked outside or not marked, or an answer whose label is not first-party. An answer without one counts (D6).
    static func hasOutsideText(_ version: AskVersion, earlier: [AskVersion], labels: [String: TaintLabel?]) -> Bool {
        func isOwn(_ version: AskVersion) -> Bool {
            let count = version.text.utf16.count
            return count == 0 || version.origins.areOwn(in: 0..<count)
        }
        return !isOwn(version)
            || earlier.contains { version in
                guard isOwn(version) else { return true }
                guard let reply = version.reply, reply.state.isFinal, !reply.text.isEmpty else { return false }
                return labels[version.id] != .some(.firstParty)
            }
    }

    static func agentSource(_ source: AskSourceRecord) -> AgentRun.Source {
        let span = source.spanStart.flatMap { start in source.spanEnd.map { start..<max(start, $0) } }
        return AgentRun.Source(kind: source.kind, id: source.itemID, span: span)
    }

    /// Runs the rounds. `plain` is the same prompt without tools, for a model whose template has none.
    func streamWithTools(
        _ request: LLMRequest, plain: LLMRequest, tools: [LLMTool], run: AgentRun, reader: AgentReader,
        turn: AgentTurn, chatID: String, replyID: String
    ) async throws -> ToolRun {
        var agentRun = run
        var ran = ToolRun(output: LLMResult(text: "", finish: .cancelled, stats: LLMStats(modelID: "")))
        var rounds = 0
        var steps = 0
        var cards = 0
        defer { log(AgentLogLine.run(rounds: rounds, steps: steps, cards: cards)) }
        while true {
            let offersTools = agentRun.startRound()
            rounds += 1
            // Stop is checked before each call: a change that has started finishes, and none starts after it.
            try Task.checkCancellation()
            if runs[chatID]?.stopping == true { throw CancellationError() }
            var round = request
            // `stream` keeps only the events of its own request.
            round.id = rounds == 1 ? request.id : UUID()
            round.messages = request.messages + agentRun.messages
            round.tools = offersTools ? tools : []
            round.maxTokens = AgentRun.replyTokens
            runs[chatID]?.preview.text = ""
            publishPreview(in: chatID)
            let output: LLMResult
            do {
                output = try await stream(round, chatID: chatID, replyID: replyID)
            } catch LLMServiceError.toolsUnsupported where rounds == 1 {
                // A template without a tool dialect: the answer is as it was before tools (D3).
                ran.output = try await stream(plain, chatID: chatID, replyID: replyID)
                return ran
            }
            ran.output = output
            guard output.finish != .cancelled, offersTools, !output.calls.isEmpty || output.malformedCalls > 0 else {
                return ran
            }
            agentRun.add(output)
            for call in output.calls {
                try Task.checkCancellation()
                if runs[chatID]?.stopping == true { throw CancellationError() }
                // A change never runs twice: the same call gets what it got before.
                if let earlier = agentRun.earlierResult(of: call) {
                    agentRun.answer(call, .success(earlier))
                    continue
                }
                let arguments: AgentArguments
                do {
                    arguments = try AgentArguments(call, offered: tools)
                } catch {
                    log(AgentLogLine.refused(.invalidArguments))
                    agentRun.answer(call, .failure(error))
                    continue
                }
                guard let name = AgentToolName(rawValue: call.name) else {
                    log(AgentLogLine.refused(.unknownTool))
                    agentRun.answer(call, .failure(AgentCallError("there is no tool \(call.name)")))
                    continue
                }
                steps += 1
                if name == .offerToRemember {
                    let outcome = await offerToRemember(
                        arguments, turn: turn, model: request.expectedModelID ?? "", run: &agentRun)
                    if outcome.stepID != nil { cards += 1 }
                    agentRun.answer(call, outcome.result)
                } else if name.changes {
                    // Let Ask change your library is read again at each write: turned off during a turn, it stops
                    // the next change of that turn too.
                    guard let write = agent?.write, agent?.changesLibrary() == true else {
                        log(AgentLogLine.refused(.changesOff))
                        agentRun.answer(call, .failure(AgentCallError(AgentRules.changesOffText)))
                        continue
                    }
                    let (outcome, updated) = await write(name, arguments, turn, agentRun)
                    agentRun = updated
                    if outcome.stepID != nil {
                        cards += 1
                        ran.changedLibrary = ran.changedLibrary || !outcome.waits
                    }
                    agentRun.answer(call, outcome.result)
                } else {
                    let clock = ContinuousClock()
                    let started = clock.now
                    let read = try await reader.read(name, arguments, run: &agentRun)
                    log(
                        AgentLogLine.step(
                            tool: name, ok: (try? read.result.get()) != nil,
                            milliseconds: Int(started.duration(to: clock.now) / .milliseconds(1))))
                    ran.sources += read.sources
                    ran.label = .highest([ran.label, read.label])
                    agentRun.answer(call, read.result)
                }
            }
            for _ in 0..<output.malformedCalls {
                log(AgentLogLine.refused(.unreadable))
                agentRun.answer(nil, .failure(.unreadable))
            }
        }
    }
}
