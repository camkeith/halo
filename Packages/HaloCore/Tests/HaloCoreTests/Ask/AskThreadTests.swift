import Foundation
import HaloCore
import Testing

@Suite struct AskThreadTests {
    let shipped: [AskScope.Kind] = [.dictations, .chats]
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let plan = AskAttachmentRef(blobHash: "a1", name: "Q3 plan.pdf")
    let notes = AskAttachmentRef(blobHash: "b2", name: "notes.txt")
    let chart = AskAttachmentRef(blobHash: "c3", name: "chart.png")

    var everything: AskScope { AskScope(shipped: shipped) }
    var dictationsOnly: AskScope {
        var scope = AskScope(shipped: shipped)
        scope.toggle(kind: .chats)
        return scope
    }

    /// Unwraps a value produced by a mutating call, which `#require` cannot take.
    func unwrap<T>(_ value: T?) throws -> T { try #require(value) }

    func answered(_ thread: inout AskThread, _ version: AskVersion, _ text: String) {
        thread.setReply(AskReply(text: text, state: .done, startedAt: t0), versionID: version.id)
    }

    @Test func editAddsSelectedVersionAndKeepsLaterTurns() throws {
        // Rule 1: the edit is a new selected version; the turn that followed the old version stays with it.
        var thread = AskThread.start(text: "first", lookIn: everything, at: t0)
        let v1 = try #require(thread.selectedPath().first)
        let follow = thread.append(text: "follow-up", lookIn: everything, at: t0 + 10)
        let edited = try unwrap(thread.edit(versionID: v1.id, text: "first, edited", at: t0 + 20))
        #expect(edited.ordinal == 2)
        #expect(edited.turnID == v1.turnID)
        #expect(thread.selectedPath().map(\.id) == [edited.id])
        thread.select(versionID: v1.id)
        #expect(thread.selectedPath().map(\.id) == [v1.id, follow.id])
    }

    @Test func turnHangingOffAnotherVersionDisappears() throws {
        var thread = AskThread.start(text: "a", lookIn: everything, at: t0)
        let a = try #require(thread.selectedPath().first)
        let b = try unwrap(thread.edit(versionID: a.id, text: "b", at: t0 + 1))
        let afterB = thread.append(text: "after b", lookIn: everything, at: t0 + 2)
        #expect(thread.selectedPath().map(\.id) == [b.id, afterB.id])
        thread.select(versionID: a.id)
        #expect(thread.selectedPath().map(\.id) == [a.id])
        #expect(!thread.selectedPath().contains { $0.id == afterB.id })
    }

    @Test func removingAFileInAForkKeepsItOnTheOriginal() throws {
        // Rule 2 and the brief's first case on the pure model.
        var thread = AskThread.start(text: "compare these", attachments: [plan, notes], lookIn: everything, at: t0)
        let original = try #require(thread.selectedPath().first)
        answered(&thread, original, "first answer")
        let fork = try unwrap(
            thread.edit(versionID: original.id, text: "compare these", attachments: [plan], at: t0 + 5))
        #expect(fork.attachments == [plan])
        thread.select(versionID: original.id)
        let back = try #require(thread.selectedPath().first)
        #expect(back.attachments == [plan, notes])
        #expect(back.reply?.text == "first answer")
    }

    @Test func addingAFileInAForkDoesNotReachTheOriginal() throws {
        var thread = AskThread.start(text: "look", attachments: [plan], lookIn: everything, at: t0)
        let original = try #require(thread.selectedPath().first)
        let fork = try unwrap(
            thread.edit(versionID: original.id, text: "look", attachments: [plan, chart], at: t0 + 5))
        #expect(fork.attachments == [plan, chart])
        thread.select(versionID: original.id)
        #expect(thread.selectedPath().first?.attachments == [plan])
    }

    @Test func unchangedEditCreatesNothing() throws {
        // Rule 6.
        var thread = AskThread.start(text: "same", attachments: [plan], lookIn: dictationsOnly, at: t0)
        let v1 = try #require(thread.selectedPath().first)
        #expect(thread.edit(versionID: v1.id, text: "same", at: t0 + 1) == nil)
        #expect(thread.edit(versionID: v1.id, text: "same", attachments: [plan], lookIn: dictationsOnly, at: t0) == nil)
        #expect(thread.turns[0].versions.count == 1)
        #expect(thread.edit(versionID: v1.id, text: "same", lookIn: everything, at: t0 + 2) != nil)
    }

    @Test func editKeepsItsOwnLookInUnlessTheEditorSetsOne() throws {
        var thread = AskThread.start(text: "what did I promise", lookIn: dictationsOnly, at: t0)
        let v1 = try #require(thread.selectedPath().first)
        let kept = try unwrap(thread.edit(versionID: v1.id, text: "what did I promise Dev", at: t0 + 1))
        #expect(kept.lookIn == dictationsOnly)
        let changed = try unwrap(
            thread.edit(versionID: kept.id, text: "what did I promise Dev", lookIn: everything, at: t0 + 2))
        #expect(changed.lookIn == everything)
        #expect(thread.version(id: v1.id)?.lookIn == dictationsOnly)
    }

    @Test func retryAddsAVersionWithTheSameMessage() throws {
        var thread = AskThread.start(text: "hello", attachments: [plan], lookIn: dictationsOnly, at: t0)
        let v1 = try #require(thread.selectedPath().first)
        let retried = try unwrap(thread.retry(versionID: v1.id, at: t0 + 3))
        #expect(retried.text == "hello")
        #expect(retried.attachments == [plan])
        #expect(retried.lookIn == dictationsOnly)
        #expect(retried.reply == nil)
        #expect(thread.versionLabel(turnID: v1.turnID) == "2/2")
        thread.select(versionID: v1.id)
        #expect(thread.versionLabel(turnID: v1.turnID) == "1/2")
    }

    @Test func versionLabelNeedsTwoVersions() throws {
        let thread = AskThread.start(text: "one", lookIn: everything, at: t0)
        #expect(thread.versionLabel(turnID: thread.turns[0].id) == nil)
    }

    @Test func pathIsTheModelContext() throws {
        // Rule 7: each version on the path carries its own attachments.
        var thread = AskThread.start(text: "one", attachments: [plan], lookIn: everything, at: t0)
        let second = thread.append(text: "two", attachments: [chart], lookIn: everything, at: t0 + 1)
        let edited = try unwrap(thread.edit(versionID: second.id, text: "two", attachments: [], at: t0 + 2))
        #expect(thread.selectedPath().map(\.text) == ["one", "two"])
        #expect(thread.selectedPath().map(\.attachments) == [[plan], []])
        #expect(thread.selectedPath().last?.id == edited.id)
    }

    @Test func branchCopiesTheSelectedPathOnly() throws {
        // Rule 8.
        var thread = AskThread.start(text: "first question", attachments: [plan], lookIn: everything, at: t0)
        let v1 = try #require(thread.selectedPath().first)
        answered(&thread, v1, "answer one")
        let second = thread.append(text: "second", attachments: [notes], lookIn: dictationsOnly, at: t0 + 1)
        answered(&thread, second, "answer two")
        let alternative = try unwrap(thread.edit(versionID: second.id, text: "second, again", at: t0 + 2))
        thread.select(versionID: second.id)
        _ = thread.append(text: "third", lookIn: everything, at: t0 + 3)
        let before = thread

        let branch = try #require(thread.branch(throughVersionID: second.id, at: t0 + 9))
        #expect(thread == before)
        #expect(branch.id != thread.id)
        #expect(branch.title == "first question")
        #expect(branch.createdAt == t0 + 9)
        let path = branch.selectedPath()
        #expect(path.map(\.text) == ["first question", "second"])
        #expect(path.map(\.attachments) == [[plan], [notes]])
        #expect(path.map { $0.reply?.text } == ["answer one", "answer two"])
        #expect(path[1].lookIn == dictationsOnly)
        #expect(branch.turns.allSatisfy { $0.versions.count == 1 })
        #expect(!branch.turns.flatMap(\.versions).contains { $0.text == alternative.text || $0.text == "third" })
        let sourceIDs = Set(thread.turns.flatMap { $0.versions.map(\.id) } + thread.turns.map(\.id))
        #expect(branch.turns.allSatisfy { !sourceIDs.contains($0.id) })
        #expect(path.allSatisfy { !sourceIDs.contains($0.id) })
        #expect(path[0].reply?.id != v1.reply?.id)
        #expect(thread.branch(throughVersionID: alternative.id, at: t0) == nil)
    }

    @Test(arguments: [AskReplyState.waiting, .writing])
    func branchingAnActiveReplyTakesAStoppedSnapshot(state: AskReplyState) throws {
        var thread = AskThread.start(text: "first question", lookIn: everything, at: t0)
        let version = try #require(thread.selectedPath().first)
        let text = state == .writing ? "partial answer" : ""
        let reply = AskReply(text: text, state: state, startedAt: t0)
        thread.setReply(reply, versionID: version.id)
        let branchTime = t0 + 9

        let copy = try #require(thread.branch(throughVersionID: version.id, at: branchTime))
        let copied = try #require(copy.selectedPath().first?.reply)
        #expect(copied.id != reply.id)
        #expect(copied.state == .stopped)
        #expect(copied.text == text)
        #expect(copied.finishedAt == branchTime)
        #expect(thread.selectedPath().first?.reply == reply)
    }

    @Test func titleComesFromTheFirstLine() {
        #expect(AskThread.title(from: "Plan the launch\nwith details") == "Plan the launch")
        let long = String(repeating: "pricing review ", count: 8)
        let title = AskThread.title(from: long)
        #expect(title.count <= AskThread.titleLimit + 1)
        #expect(title.hasSuffix("…"))
        #expect(!title.dropLast().hasSuffix(" "))
        #expect(AskThread.title(from: "", attachments: [plan]) == "Q3 plan.pdf")
    }

    @Test func roundTripsThroughJSON() throws {
        var thread = AskThread.start(text: "x", attachments: [plan], lookIn: dictationsOnly, at: t0)
        answered(&thread, thread.selectedPath()[0], "y")
        let data = try JSONEncoder().encode(thread)
        #expect(try JSONDecoder().decode(AskThread.self, from: data) == thread)
    }
}
