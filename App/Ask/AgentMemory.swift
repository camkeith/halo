import Foundation
import HaloCore
import HaloData

/// Memory's two tools (add-agent-tools D10). They exist only for a model that reads Memory (`MemorySwitch.isRead(by:)`),
/// which this build has none of.
nonisolated extension AgentReader {
    static let memoryLimit = 10
    static let memoryTokens = 400

    /// `find_memories`: the facts that match, with their dates and labels, as an answer's own facts are written. Each is
    /// recorded with the reply before the model reads it, so Forget finds the answer.
    func findMemories(_ arguments: AgentArguments, run: inout AgentRun) async throws -> Outcome {
        let words = (arguments.text("words") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return Self.error("words is empty") }
        guard readsMemory() else { return Self.error("Memory is off, so nothing was looked up") }
        let found = try await AskMemory.recall(
            for: words, asked: now, store: store, tier: retriever.tier, calendar: calendar, locale: locale,
            limit: Self.memoryLimit, tokens: Self.memoryTokens)
        guard !found.sources.isEmpty else { return Outcome(result: .success(AgentResults.nothing)) }
        try await store.registerAskMeetingInputs(
            replyID: replyID, sources: [], previousReplies: [], memories: found.sources.map(\.itemID))
        var lines: [String] = []
        var new: [AskSourceRecord] = []
        for (fact, source) in zip(found.memory.facts, found.sources) {
            let (number, isNew) = run.number(for: .init(kind: source.kind, id: source.itemID))
            if isNew {
                var source = source
                source.number = number
                new.append(source)
            }
            lines.append(AgentResults.passage(number: number, source: fact.source, text: fact.text))
        }
        return Outcome(result: .success(lines.joined(separator: "\n")), sources: new, label: found.factTaint)
    }
}

extension AskRunner {
    /// `offer_to_remember`: a card under the answer with the owner's own words. Nothing is saved before they press Save.
    func offerToRemember(
        _ arguments: AgentArguments, turn: AgentTurn, model: ModelSpec.ID, run: inout AgentRun
    ) async -> AgentWriter.Outcome {
        func refused(_ reason: AgentLogLine.Refusal, _ error: AgentCallError) -> AgentWriter.Outcome {
            log(AgentLogLine.refused(reason))
            return AgentWriter.Outcome(result: .failure(error), refusal: reason)
        }
        guard memory.isRead(by: model) else {
            return refused(.memoryOff, AgentCallError("Memory is off, so no card was made"))
        }
        if case .refuse(let error, let reason) = AgentGate.decide(
            call: .offerToRemember, run: run, ownWords: turn.ownWords)
        {
            return refused(reason, error)
        }
        do {
            let offer = try AgentRememberOffer.read(arguments.text("words") ?? "", in: turn.message)
            let words = (turn.message.text as NSString).substring(with: NSRange(offer.range))
            guard try await !store.holdsMemory(of: words) else {
                return refused(.other, AgentCallError("that is in Memory already, so no card was made"))
            }
            let step = AskStepWrite(replyID: turn.replyID, tool: AgentToolName.offerToRemember.rawValue)
            try await store.saveStep(step, state: .proposed, arguments: try offer.encoded(), at: .now)
            run.opened(card: .offerToRemember)
            return AgentWriter.Outcome(
                result: .success("a card under the answer offers it. Nothing is saved until the owner chooses Save"),
                stepID: step.id, waits: true)
        } catch let error as AgentCallError {
            return refused(.invalidArguments, error)
        } catch {
            return refused(.other, AgentCallError("the card could not be made"))
        }
    }
}
