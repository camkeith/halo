import Foundation
import HaloCore
import Testing

@Suite struct AskHistoryTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func entry(_ text: String, _ chat: String, _ offset: TimeInterval) -> AskHistory.Entry {
        AskHistory.Entry(text: text, chatID: chat, sentAt: t0 + offset)
    }

    @Test func orderIsThisChatThenSessionThenLibrary() {
        let history = AskHistory(
            chatID: "b",
            session: [entry("a1", "a", 1), entry("b1", "b", 2), entry("a2", "a", 3), entry("b2", "b", 4)],
            library: [entry("old2", "z", -5), entry("old1", "y", -10), entry("a1", "a", -20)])
        #expect(history.entries.map(\.text) == ["b2", "b1", "a2", "a1", "old2", "old1"])
    }

    @Test func capsAtOneHundred() {
        let library = (0..<150).map { entry("m\($0)", "z", -Double($0)) }
        #expect(AskHistory(chatID: "c", library: library).entries.count == 100)
    }

    @Test func draftRestoredByEscape() {
        var history = AskHistory(chatID: "c", session: [entry("one", "c", 1), entry("two", "c", 2)])
        #expect(history.up(from: "my draft") == "two")
        #expect(history.up(from: "two") == "one")
        #expect(history.up(from: "one") == nil)
        #expect(history.escape() == "my draft")
        #expect(history.escape() == nil)
    }

    @Test func downPastTheNewestRestoresTheDraft() {
        var history = AskHistory(chatID: "c", session: [entry("one", "c", 1), entry("two", "c", 2)])
        #expect(history.down(from: "draft") == nil)
        _ = history.up(from: "draft")
        _ = history.up(from: "two")
        #expect(history.down(from: "one") == "two")
        #expect(history.down(from: "two") == "draft")
        #expect(history.down(from: "draft") == nil)
    }

    @Test func otherChatAfterNewChat() {
        var history = AskHistory(chatID: "previous", session: [entry("last of previous", "previous", 1)])
        history.chatID = "new"
        #expect(history.up(from: "") == "last of previous")
        #expect(history.hint == "1 of 1 · other chat · Esc for draft")
    }

    @Test func hintNamesPositionAndSource() {
        var history = AskHistory(
            chatID: "c", session: [entry("x", "other", 1), entry("y", "c", 2)],
            library: (0..<7).map { entry("l\($0)", "z", -Double($0)) })
        #expect(history.hint == nil)
        _ = history.up(from: "")
        _ = history.up(from: "y")
        #expect(history.hint == "2 of 9 · other chat · Esc for draft")
        _ = history.down(from: "x")
        #expect(history.hint == "1 of 9 · this chat · Esc for draft")
    }

    @Test func typingIntoARecalledEntryMakesItTheDraft() {
        var history = AskHistory(chatID: "c", session: [entry("one", "c", 1), entry("two", "c", 2)])
        _ = history.up(from: "start")
        #expect(history.down(from: "two plus") == nil)
        #expect(history.index == nil)
        #expect(history.up(from: "two plus") == "two")
        #expect(history.escape() == "two plus")
    }

    @Test func recordEndsTheWalk() {
        var history = AskHistory(chatID: "c", session: [entry("one", "c", 1)])
        _ = history.up(from: "")
        history.record(entry("new", "c", 5))
        #expect(history.index == nil)
        #expect(history.entries.first?.text == "new")
    }

    @Test func emptyHistoryDoesNothing() {
        var history = AskHistory(chatID: "c")
        #expect(history.up(from: "draft") == nil)
        #expect(history.escape() == nil)
    }
}
