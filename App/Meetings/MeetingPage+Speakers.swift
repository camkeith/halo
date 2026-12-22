import Foundation
import HaloCore
import HaloData
import HaloUI

/// Who said what on the meeting page (add-meeting-speakers slice 2): links to People, Me, joins and moved lines, each
/// one step on the window's undo stack.
extension MeetingPageModel {
    /// The person menu shows this many matches; typing narrows them.
    private static let shownPeople = 50

    var speakerActions: MeetingSpeakerActions {
        MeetingSpeakerActions(
            people: { [weak self] query in await self?.people(matching: query) },
            correct: { [weak self] correction in await self?.correct(correction) ?? false },
            openPerson: context.openPerson)
    }

    /// The people whose name holds `query`, by name; two with one name each say what sets them apart, as in People.
    /// A person called like one of the transcript's own labels is left out: no line could show that name.
    func people(matching query: String) async -> [MeetingSpeakersSheetState.Person]? {
        guard let store = context.store as? LocalStore else { return nil }
        for attempt in 0..<3 {
            do {
                var found: [MeetingSpeakersSheetState.Person] = []
                var cursor: GraphOwnerDirectoryCursor?
                repeat {
                    let page = try await store.ownerGraphDirectory(kind: .person, matching: query, after: cursor)
                    found += page.entries.compactMap { entry in
                        MeetingSpeakerNames.storedName(entry.displayName).map {
                            MeetingSpeakersSheetState.Person(id: entry.id, name: $0)
                        }
                    }
                    cursor = page.next
                } while cursor != nil && found.count < Self.shownPeople
                let names = Dictionary(grouping: found, by: { $0.name.lowercased() })
                for index in found.indices where (names[found[index].name.lowercased()]?.count ?? 0) > 1 {
                    found[index].hint = try? await GraphReviewModel.hint(
                        for: found[index].id, scope: GraphOwnerTimelineModel.scope, in: store, admission: nil)
                }
                return found
            } catch StoreError.conflict where attempt < 2 {
                // People changed while it was read.
                continue
            } catch {
                break
            }
        }
        if !Task.isCancelled { HaloLog.app.notice("meeting speakers failed reason=people") }
        return nil
    }

    /// Writes one correction and reads the page again. False when it was refused.
    func correct(_ correction: MeetingSpeakerCorrection) async -> Bool {
        guard let store = context.store as? LocalStore else { return false }
        let sets: [String]
        do {
            sets = try await write(correction, to: store)
        } catch {
            HaloLog.app.notice("meeting journal failed reason=speaker")
            await refresh()
            return false
        }
        await refresh()
        guard !sets.isEmpty else { return true }
        context.onChanged()
        if case .add = correction { context.onPersonAdded() }
        registerSpeakerUndo(correction.undoName) { sets }
        return true
    }

    /// The change sets of one correction, oldest first; none when nothing changed.
    private func write(_ correction: MeetingSpeakerCorrection, to store: LocalStore) async throws -> [String] {
        let now = context.now()
        switch correction {
        case .link(let speaker, let person):
            return [try await store.linkMeetingSpeaker(meetingID: id, speakerID: speaker, person: person, at: now)]
                .compactMap { $0 }
        case .add(let speaker, let name):
            let added = try await store.createGraphIdentity(kind: .person, displayName: name, at: now)
            do {
                let link = try await store.linkMeetingSpeaker(
                    meetingID: id, speakerID: speaker, person: added.identity.id, at: now)
                return [added.changeSetID] + [link].compactMap { $0 }
            } catch {
                // Nobody asked for a person without the link.
                _ = try? await store.undoChangeSet(id: added.changeSetID, at: now)
                throw error
            }
        case .unlink(let speaker):
            return [try await store.linkMeetingSpeaker(meetingID: id, speakerID: speaker, person: nil, at: now)]
                .compactMap { $0 }
        case .isMe(let speaker, let isMe):
            return [try await store.setMeetingSpeakerIsMe(meetingID: id, speakerID: speaker, isMe, at: now)]
                .compactMap { $0 }
        case .join(let speaker, let target):
            return [try await store.mergeMeetingSpeaker(meetingID: id, speakerID: speaker, into: target, at: now)]
                .compactMap { $0 }
        case .separate(let speaker):
            return [try await store.mergeMeetingSpeaker(meetingID: id, speakerID: speaker, into: nil, at: now)]
                .compactMap { $0 }
        case .move(let lines, let target):
            let destination: MeetingSpeakerTarget =
                switch target {
                case .speaker(let speaker): .speaker(speaker)
                case .newSpeaker: .newSpeaker
                }
            let moved = try await store.moveMeetingLines(
                meetingID: id, segmentIDs: lines, to: destination, at: now)
            return [moved?.changeSet].compactMap { $0 }
        }
    }

    /// Undo reverts the sets, and Redo reverts what that Undo recorded, so a Redo of New Speaker brings the same
    /// speaker back. The inverse is registered at once, while the manager still knows it is undoing.
    private func registerSpeakerUndo(_ name: String, _ sets: @escaping @MainActor () async -> [String]) {
        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated {
                let isRedo = model.undoManager?.isRedoing == true
                let reverted = Task { await model.revert(await sets(), isRedo: isRedo) }
                model.registerSpeakerUndo(name) { await reverted.value }
            }
        }
        undoManager.setActionName(name)
    }

    private func revert(_ sets: [String], isRedo: Bool) async -> [String] {
        var recorded: [String] = []
        var problem: MeetingSpeakerUndoProblem?
        for set in sets.reversed() {
            guard let result = try? await context.store.undoChangeSet(id: set, at: context.now()) else {
                HaloLog.app.notice("meeting journal failed reason=speaker-undo")
                problem = .gone
                break
            }
            if let next = result.recordedChangeSetID { recorded.append(next) }
            if result.state != .undone {
                problem = .gone
            } else if !result.keptFields.isEmpty {
                problem = .changedSince
            }
        }
        await refresh()
        context.onChanged()
        if let problem { context.onUndoProblem(problem, isRedo) }
        return recorded
    }
}

/// Why an Undo of a speaker change did not put everything back.
enum MeetingSpeakerUndoProblem: Equatable, Sendable {
    /// Redo Final Transcript, a redaction or a forgotten person took the line, the speaker or the name.
    case gone
    /// The speaker was changed again since.
    case changedSince
}
