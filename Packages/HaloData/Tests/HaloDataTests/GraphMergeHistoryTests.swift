import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

/// Seeded histories of merges, names, workplaces and Inbox answers. The seeds are fixed, so a failure repeats. After
/// every step each person is in People, in Trash, or merged into one that is. The one-window mix
/// found an answer that ending a merge erased, which histories of names and merges alone did not.
@Suite struct GraphMergeHistoryTests {
    private struct Step {
        let set: String
        /// What the people looked like before the step.
        let before: [String]
        let label: String
    }

    /// Each Undo and Redo is exactly one step back or forward, and a merge that is separated at once changes nothing.
    @Test(arguments: 0..<40) func everyStepGoesBackExactly(seed: Int) async throws {
        let f = try await GraphNameFixture()
        defer { f.files.remove() }
        let store = f.store
        var random = SeededGenerator(seed: UInt64(seed))
        var clock = f.start
        func tick() -> Date {
            clock += 1
            return clock
        }
        let everyone = ["Alex Kim", "Alex Jones", "Alex Lane", "Jon Rivera"]
        for name in everyone {
            let person = try await store.createGraphIdentity(kind: .person, displayName: name, at: tick()).identity
            if name.hasPrefix("Alex") { _ = try await store.confirmGraphAlias("Alex", for: person, at: tick()) }
        }
        var companies: [GraphOwnerIdentity] = []
        for name in ["Acme", "Fir"] {
            companies.append(
                try await store.createGraphIdentity(kind: .company, displayName: name, at: tick()).identity)
        }
        _ = try await store.createNote(title: "One", body: "Alex sent it.", at: tick())
        _ = try await store.createNote(title: "Two", body: "Ask Alex.", at: tick())
        try await f.index()

        var done: [Step] = []
        var undone: [Step] = []
        var log: [String] = []
        for _ in 0..<26 {
            let now = try await state(store, scope: f.scope)
            let people = try await store.ownerGraphDirectory(kind: .person).entries
                .sorted { $0.displayName < $1.displayName }
            let person = try #require(people.randomElement(using: &random))
            let other = people.filter { $0.id != person.id }.randomElement(using: &random)
            var edit: (set: String, label: String)?
            switch Int.random(in: 0..<16, using: &random) {
            case 0..<3:
                guard let other else { continue }
                edit = (
                    try await store.mergeGraphIdentity(person, into: other, at: tick()),
                    "merge \(person.displayName) into \(other.displayName)"
                )
            case 3:
                guard let other else { continue }
                _ = try await store.mergeGraphIdentity(person, into: other, at: tick())
                _ = try await store.separateGraphIdentity(person.id, from: other, at: tick())
                log.append("merge \(person.displayName) into \(other.displayName) and separate")
                try #require(try await state(store, scope: f.scope) == now, "seed \(seed): \(log)")
            case 4:
                let merged = try await store.mergedGraphIdentities(into: person.id)
                    .sorted { $0.displayName < $1.displayName }
                guard let one = merged.randomElement(using: &random) else { continue }
                edit = (
                    try await store.separateGraphIdentity(one.id, from: person, at: tick()),
                    "separate \(one.displayName) from \(person.displayName)"
                )
            case 5..<8:
                try await f.index()
                guard let item = try await store.graphInbox(scope: f.scope).first,
                    let choice = item.candidates.sorted(by: { $0.displayName < $1.displayName })
                        .randomElement(using: &random)
                else { continue }
                edit = (
                    try await store.answerGraphInboxItem(item, with: choice, scope: f.scope, at: tick()),
                    "answer \(choice.displayName)"
                )
            case 8:
                let names = try await store.graphAliases(for: [person.id], scope: f.scope, time: .during(nil))
                    .sorted { $0.spelling < $1.spelling }
                guard let name = names.randomElement(using: &random) else { continue }
                edit = (
                    try await store.removeGraphAlias(name, from: person, at: tick()),
                    "remove name \(name.spelling) of \(person.displayName)"
                )
            case 9:
                guard let company = companies.randomElement(using: &random) else { continue }
                let start = GraphRelationshipBound(
                    instant: Date(timeIntervalSince1970: 1_700_006_400), zone: "UTC", precision: .day)
                do {
                    edit = (
                        try await store.createWorksAt(person: person, company: company, start: start, at: tick())
                            .changeSetID, "\(person.displayName) works at \(company.displayName)"
                    )
                } catch StoreError.conflict { continue }  // Already works there.
            case 10:
                let jobs = try await store.graphNeighbors(
                    .init(nodeID: person.id, scope: f.scope, time: .during(nil), includeMentions: false)
                ).neighbors.filter { $0.predicate == .worksAt }
                guard jobs.count == 1, let proof = jobs.first?.evidenceID,
                    let job = try await store.workplaceTarget(
                        evidenceID: proof, scope: f.scope, time: .during(nil), action: .remove)
                else { continue }
                edit = (
                    try await store.removeWorksAt(job, at: tick()).changeSetID,
                    "remove workplace of \(person.displayName)"
                )
            default:
                let undoing = Int.random(in: 0..<5, using: &random) < 3
                guard let step = undoing ? done.popLast() : undone.popLast() else { continue }
                log.append("\(undoing ? "undo" : "redo") \(step.label)")
                let result = try await store.undoChangeSet(id: step.set, at: tick())
                try #require(try await state(store, scope: f.scope) == step.before, "seed \(seed): \(log)")
                let inverse = Step(
                    set: try #require(result.recordedChangeSetID), before: now, label: step.label)
                if undoing { undone.append(inverse) } else { done.append(inverse) }
            }
            if let edit {
                done.append(Step(set: edit.set, before: now, label: edit.label))
                undone = []
                log.append(edit.label)
            }
            try #require(try await lost(store, of: everyone).isEmpty, "seed \(seed): \(log)")
        }
        while let step = done.popLast() {
            log.append("undo \(step.label)")
            _ = try await store.undoChangeSet(id: step.set, at: tick())
            try #require(try await state(store, scope: f.scope) == step.before, "seed \(seed): \(log)")
        }
    }

    /// Two windows on one library, each with its own Undo and Redo, so either can take back a step after the other has
    /// changed the same people. Whatever the order, nobody may disappear.
    @Test(arguments: 0..<40) func twoWindowsNeverLoseAPerson(seed: Int) async throws {
        let f = try await GraphNameFixture()
        defer { f.files.remove() }
        let store = f.store
        var random = SeededGenerator(seed: UInt64(seed))
        var clock = f.start
        func tick() -> Date {
            clock += 1
            return clock
        }
        let everyone = ["Ann Reed", "Bob Stone", "Cat Rivera", "Dan Park"]
        for name in everyone {
            _ = try await store.createGraphIdentity(kind: .person, displayName: name, at: tick())
        }
        var done: [[String]] = [[], []]
        var undone: [[String]] = [[], []]
        var log: [String] = []
        for _ in 0..<16 {
            let window = Int.random(in: 0...1, using: &random)
            let people = try await store.ownerGraphDirectory(kind: .person).entries
                .sorted { $0.displayName < $1.displayName }
            var edit: (set: String, label: String)?
            switch Int.random(in: 0..<11, using: &random) {
            case 0..<3:
                let pair = people.shuffled(using: &random).prefix(2)
                guard pair.count == 2 else { continue }
                edit = (
                    try await store.mergeGraphIdentity(pair[0], into: pair[1], at: tick()),
                    "merge \(pair[0].displayName) into \(pair[1].displayName)"
                )
            case 3..<5:
                var merged: [(one: GraphMergedIdentity, person: GraphOwnerIdentity)] = []
                for person in people {
                    merged += try await store.mergedGraphIdentities(into: person.id).map { ($0, person) }
                }
                merged.sort { $0.one.displayName < $1.one.displayName }
                guard let (one, person) = merged.randomElement(using: &random) else { continue }
                edit = (
                    try await store.separateGraphIdentity(one.id, from: person, at: tick()),
                    "separate \(one.displayName) from \(person.displayName)"
                )
            case 5:
                guard people.count > 1, let person = people.randomElement(using: &random) else { continue }
                edit = (
                    try await store.trashGraphIdentity(
                        id: person.id, expectedRevision: person.revision, at: tick()
                    ).changeSetID, "trash \(person.displayName)"
                )
            case 6..<9:
                guard let set = done[window].popLast() else { continue }
                if let next = try await store.undoChangeSet(id: set, at: tick()).recordedChangeSetID {
                    undone[window].append(next)
                }
                log.append("window \(window) undo")
            default:
                guard let set = undone[window].popLast() else { continue }
                if let next = try await store.undoChangeSet(id: set, at: tick()).recordedChangeSetID {
                    done[window].append(next)
                }
                log.append("window \(window) redo")
            }
            if let edit {
                done[window].append(edit.set)
                undone[window] = []
                log.append("window \(window) \(edit.label)")
            }
            let lost = try await lost(store, of: everyone)
            try #require(lost.isEmpty, "seed \(seed): \(lost) after \(log)")
        }
    }

    /// Those who are not in People, not in Trash, and not merged into someone who is.
    private func lost(_ store: LocalStore, of everyone: [String]) async throws -> Set<String> {
        var found = Set<String>()
        var next =
            try await store.ownerGraphDirectory(kind: .person).entries.map { ($0.id, $0.displayName) }
            + (try await store.trashedGraphIdentities()).map { ($0.identity.id, $0.identity.displayName) }
        while let (id, name) = next.popLast() {
            guard found.insert(name).inserted else { continue }
            next += try await store.mergedGraphIdentities(into: id).map { ($0.id, $0.displayName) }
        }
        return Set(everyone).subtracting(found)
    }

    /// Each visible person with their names, merged records, workplaces and answers.
    private func state(_ store: LocalStore, scope: GraphEvidenceScope) async throws -> [String] {
        var result: [String] = []
        for person in try await store.ownerGraphDirectory(kind: .person).entries {
            let names = try await store.graphAliases(for: [person.id], scope: scope, time: .during(nil))
                .map(\.spelling).sorted()
            let merged = try await store.mergedGraphIdentities(into: person.id).map(\.displayName).sorted()
            let (jobs, answers) = try await store.withDatabase { db in
                (
                    try String.fetchAll(
                        db,
                        sql: """
                            SELECT dst_key||valid_from FROM edge
                            WHERE layer='E' AND expired_at IS NULL AND src_key=? ORDER BY 1
                            """, arguments: [person.id]),
                    try String.fetchAll(
                        db,
                        sql: """
                            SELECT source_key||decision FROM graph_name_choice
                            WHERE decision<3 AND 'entity:'||entity_id=? ORDER BY 1
                            """, arguments: [person.id])
                )
            }
            result.append("\(person.displayName) names=\(names) merged=\(merged) jobs=\(jobs) answers=\(answers)")
        }
        return result.sorted()
    }
}
