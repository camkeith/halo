import Foundation
import Testing

@testable import Halo

/// An unseen reply's toast (add-ask D25, task 9.3): a reply that finishes out of sight marks its chat unread and
/// posts one app toast with fixed words and Open; seeing, opening or deleting the chat retires it.
@Suite @MainActor struct AskNoticesTests {
    @MainActor final class Fixture {
        var visibility = AskNotices.Visibility()
        var opened: [(String, Bool)] = []
        var toasts: [NoticeCenter.FeatureToast] = []
        var retired: [String] = []
        lazy var notices = AskNotices(
            visibility: { [unowned self] in visibility },
            openChat: { [unowned self] chatID, quick in
                opened.append((chatID, quick))
                return true
            },
            post: { [unowned self] toast in
                toasts.append(toast)
                return true
            },
            retire: { [unowned self] key in retired.append(key) })
    }

    @Test func unseenFinishPostsAFixedToastAndOpeningClearsIt() throws {
        let fixture = Fixture()
        fixture.notices.completed(chatID: "a", title: "Release planning")
        #expect(fixture.notices.unread == ["a"])
        let toast = try #require(fixture.toasts.last)
        #expect(toast.key == "ask.answer.a")
        #expect(toast.title == "Answer ready")
        // The chat's title never reaches the toast.
        #expect(!toast.title.contains("Release") && toast.detail == nil)
        #expect(toast.primary?.title == "Open")
        #expect(toast.primary?.perform() == true)
        #expect(fixture.opened.map(\.0) == ["a"])
        #expect(fixture.notices.unread.isEmpty)
        #expect(fixture.notices.notice == nil)
        #expect(fixture.retired == ["ask.answer.a"])
    }

    @Test func aFailedReplyPostsAWarningWithoutTheChatsWords() throws {
        let fixture = Fixture()
        fixture.notices.failed(chatID: "a")
        let toast = try #require(fixture.toasts.last)
        #expect(toast.key == "ask.answer.a")
        #expect(toast.title == "Ask could not finish a reply")
        #expect(toast.role == .warning)
        #expect(fixture.notices.unread == ["a"])
    }

    @Test func theChatOnScreenInTheKeyWindowIsSeen() {
        let fixture = Fixture()
        fixture.visibility.mainIsActiveAndKey = true
        fixture.visibility.mainChat = "b"
        // Another chat still toasts; it shows in the key window.
        fixture.notices.completed(chatID: "a", title: "Release planning")
        #expect(fixture.toasts.map(\.key) == ["ask.answer.a"])
        fixture.notices.completed(chatID: "b", title: "Shown")
        #expect(fixture.toasts.count == 1)
        #expect(fixture.notices.unread == ["a"])
        #expect(fixture.notices.notice?.chatID == "a")
    }

    @Test func anInactiveWindowStillToasts() {
        let fixture = Fixture()
        fixture.visibility.mainChat = "a"
        fixture.notices.completed(chatID: "a", title: "Release planning")
        #expect(fixture.toasts.map(\.key) == ["ask.answer.a"])
        #expect(fixture.notices.unread == ["a"])
        // Returning to that chat in the key window retires the toast.
        fixture.visibility.mainIsActiveAndKey = true
        fixture.notices.refreshVisibility()
        #expect(fixture.notices.unread.isEmpty)
        #expect(fixture.retired == ["ask.answer.a"])
    }

    @Test func deletingTheChatRetiresItsToast() {
        let fixture = Fixture()
        fixture.notices.completed(chatID: "a", title: "Release planning")
        fixture.notices.chatDeleted("a")
        #expect(fixture.retired == ["ask.answer.a"])
        #expect(fixture.notices.notice == nil)
    }

    @Test func movingTheChatToTrashRetiresItsToastAndKeepsTheDot() {
        let fixture = Fixture()
        fixture.notices.completed(chatID: "a", title: "Release planning")
        fixture.notices.chatTrashed("a")
        #expect(fixture.retired == ["ask.answer.a"])
        #expect(fixture.notices.notice == nil)
        #expect(fixture.notices.unread == ["a"])
    }

    @Test func openReopensQuickAskChat() throws {
        let fixture = Fixture()
        fixture.notices.quickOpened("a")
        fixture.notices.completed(chatID: "a", title: "Release planning")
        fixture.notices.open(try #require(fixture.notices.notice))
        #expect(fixture.opened.first?.0 == "a")
        #expect(fixture.opened.first?.1 == true)
        // A chat moved to the main window reopens there.
        fixture.notices.movedToMain("a")
        fixture.notices.completed(chatID: "a", title: "Release planning")
        fixture.notices.open(try #require(fixture.notices.notice))
        #expect(fixture.opened.last?.1 == false)
    }

    @Test func quickAskChatOnScreenIsSeen() {
        let fixture = Fixture()
        fixture.visibility.quickChat = "a"
        fixture.notices.completed(chatID: "a", title: "Release planning")
        #expect(fixture.notices.unread.isEmpty)
        #expect(fixture.notices.notice == nil)
        #expect(fixture.toasts.isEmpty)
    }
}
