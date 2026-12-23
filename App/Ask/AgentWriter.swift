import Foundation
import HaloCore
import HaloData

/// Runs Ask's write tools (add-agent-tools D5, D7): `create_note` and `add_to_note` here, and those that edit, organize,
/// trash and save in `AgentChanges.swift`. What touches a note goes through `NotesCoordinator`.
/// Each write is one step: `beginStep` first, in its own transaction, so that saving the owner's typing in an open
/// editor does not end the answer; then the coordinator saves that typing as the owner's and writes Halo's text inside
/// the step. A write that has started finishes: it runs in its own task, which Stop does not cancel (D3).
@MainActor struct AgentWriter {
    let store: LocalStore
    let notes: NotesCoordinator
    var host = AgentHost()
    var now: @MainActor () -> Date = Date.init

    /// What a write gave: the sentence for the model, and the step for the card when one was saved.
    nonisolated struct Outcome: Sendable {
        var result: Result<String, AgentCallError>
        var stepID: String?
        var refusal: AgentLogLine.Refusal?
        /// The step is a card that waits for the owner; nothing changed yet.
        var waits = false
    }

    /// Runs one write call. `run` gives the numbers and says whether the run has read outside text.
    func write(
        _ tool: AgentToolName, _ arguments: AgentArguments, turn: AgentTurn, run: inout AgentRun
    ) async -> Outcome {
        switch tool {
        case .createNote, .addToNote: await add(tool, arguments, replyID: turn.replyID, run: &run)
        default: await change(tool, arguments, turn: turn, run: &run)
        }
    }

    private func add(
        _ tool: AgentToolName, _ arguments: AgentArguments, replyID: String, run: inout AgentRun
    ) async -> Outcome {
        let label: TaintLabel = run.hasReadOutsideText ? .thirdParty : .mixed
        let change: NotesCoordinator.AgentNoteChange
        var target: String?
        switch tool {
        case .createNote:
            let title = (arguments.text("title") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { return Self.refused(.invalidArguments, "the title is empty") }
            var folderID: String?
            if let name = arguments.text("folder")?.trimmingCharacters(in: .whitespaces), !name.isEmpty {
                guard let folder = try? await Self.folder(named: name, in: store) else {
                    return Self.refused(
                        .unknownItem, "there is no folder \(name). Leave folder out, or use one that exists")
                }
                folderID = folder
            }
            change = .create(title: title, text: arguments.text("text") ?? "", folderID: folderID)
        case .addToNote:
            let item = (arguments.text("item") ?? "").trimmingCharacters(in: .whitespaces)
            var noteID: String?
            if item.lowercased() != "today" {
                guard let number = Int(item), let source = run.source(number) else {
                    return Self.refused(
                        .unknownItem, "there is no item \(item). Use a number from the passages or a result, or today")
                }
                guard source.kind == "note" else {
                    return Self.refused(.unknownItem, "item \(number) is not a note, so nothing can be added to it")
                }
                noteID = source.id
                target = source.id
            }
            change = .add(noteID: noteID, text: arguments.text("text") ?? "", heading: arguments.text("heading"))
        default: return Self.refused(.unknownTool, "\(tool.rawValue) does not add to a note")
        }
        let step = AskStepWrite(replyID: replyID, tool: tool.rawValue)
        let (store, notes, now, item) = (store, notes, now, target)
        let clock = ContinuousClock()
        let started = clock.now
        // Stop cancels the answer's task; a cancelled task would make GRDB throw in the middle of a save (D3).
        let written: Result<String, Error> = await Task { @MainActor in
            do {
                try await store.beginStep(step, itemKind: item == nil ? nil : "note", itemID: item, at: now())
            } catch {
                return .failure(error)
            }
            let result: Result<String, Error>
            do {
                result = .success(try await notes.agentWrite(change, label: label, step: step))
            } catch {
                result = .failure(error)
            }
            _ = try? await store.endStep(id: step.id)
            return result
        }.value
        let milliseconds = Int(started.duration(to: clock.now) / .milliseconds(1))
        HaloLog.llm.notice(
            "\(AgentLogLine.step(tool: tool, ok: (try? written.get()) != nil, milliseconds: milliseconds), privacy: .public)"
        )
        switch written {
        case .success(let noteID):
            let title = (try? await store.noteRecord(id: noteID))?.title ?? ""
            let number = run.number(for: AgentRun.Source(kind: "note", id: noteID)).number
            if tool == .createNote { run.didCreate(AgentItem(kind: "note", id: noteID)) }
            await host.changed(tool, [AgentItem(kind: "note", id: noteID)])
            let done =
                tool == .createNote
                ? "done: created the note \(title) as item \(number)" : "done: added to \(title) (item \(number))"
            return Outcome(result: .success(done), stepID: step.id)
        case .failure(let error):
            return await outcome(of: error, tool: tool, arguments: arguments, run: &run)
        }
    }

    private func outcome(
        of error: Error, tool: AgentToolName, arguments: AgentArguments, run: inout AgentRun
    ) async -> Outcome {
        switch error {
        case let error as AgentCallError:
            return Outcome(result: .failure(error), refusal: .invalidArguments)
        case StoreError.titleTaken:
            let title = arguments.text("title") ?? ""
            if let id = try? await store.noteID(forTitleKey: TitleKey.make(title)) {
                let number = run.number(for: AgentRun.Source(kind: "note", id: id)).number
                return Self.refused(
                    .titleTaken,
                    "a note called \(title) exists already: item \(number). Add to it, or choose another title")
            }
            return Self.refused(.titleTaken, "a note called \(title) exists already. Choose another title")
        case StoreError.recoveryRequired:
            return Self.refused(.recovery, "the library cannot be written until the owner confirms its recovery key")
        case StoreError.invalidChat:
            return Self.refused(.erased, "this answer was erased, so nothing was written")
        case StoreError.invalidJournal:
            return Self.refused(.unknownItem, "the note is gone or in Trash, so nothing was written")
        default:
            return Self.refused(.other, "the note could not be written")
        }
    }

    static func refused(_ reason: AgentLogLine.Refusal, _ message: String) -> Outcome {
        HaloLog.llm.notice("\(AgentLogLine.refused(reason), privacy: .public)")
        return Outcome(result: .failure(AgentCallError(message)), refusal: reason)
    }

    /// The folder with this name, compared without case, accents and characters nobody sees; the first of several.
    static func folder(named name: String, in store: LocalStore) async throws -> String? {
        func key(_ name: String) -> String {
            InvisibleText.visible(name).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        }
        let wanted = key(name)
        return try await store.folders().first { key($0.name) == wanted }?.id
    }
}

extension AskRunner.Agent {
    /// The app's agent (add-agent-tools D7): writes go through the notes on the main actor. Let Ask change your library
    /// is read again at the moment of each write, so turning it off during a turn refuses the turn's next change, and
    /// a closed library refuses with nothing written.
    nonisolated static func app(
        changes: ChangesSwitch, notes: @escaping @MainActor @Sendable () -> NotesCoordinator?,
        host: @escaping @MainActor @Sendable () -> AgentHost = { AgentHost() }
    ) -> Self {
        Self(
            changesLibrary: { changes.isOn },
            write: { tool, arguments, turn, run in
                await Task { @MainActor in
                    var run = run
                    guard changes.isOn else {
                        return (
                            AgentWriter.Outcome(
                                result: .failure(AgentCallError(AgentRules.changesOffText)), refusal: .changesOff),
                            run
                        )
                    }
                    guard let coordinator = notes() else {
                        return (
                            AgentWriter.Outcome(
                                result: .failure(AgentCallError("the library is not open, so nothing was written")),
                                refusal: .other), run
                        )
                    }
                    let outcome = await AgentWriter(store: coordinator.store, notes: coordinator, host: host())
                        .write(tool, arguments, turn: turn, run: &run)
                    return (outcome, run)
                }.value
            })
    }
}
