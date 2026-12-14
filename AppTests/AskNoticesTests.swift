import Foundation
import Testing

@testable import Halo

/// Where an unseen answer's notice goes (add-ask D7, D22, D24, task 9.3): the main window only while it is active
/// and key, else the island or the floating bar as Show Halo in chooses; opening the notice clears unread.
@Suite @MainActor struct AskNoticesTests {
    @MainActor final class Fixture {
        var visibility = AskNotices.Visibility()
        var opened: [(String, Bool)] = []
        lazy var notices = AskNotices(
            visibility: { [unowned self] in visibility },
            openChat: { [unowned self] chatID, quick in
                opened.append((chatID, quick))
                return true
            })
    }

    @Test func unseenFinishSetsUnreadAndNoticeAndOpeningClearsIt() throws {
        let fixture = Fixture()
        fixture.notices.completed(chatID: "a", title: "Release planning")
        #expect(fixture.notices.unread == ["a"])
        let notice = try #require(fixture.notices.notice)
        #expect(notice.message == "Answer ready in Release planning")
        fixture.notices.open(notice)
        #expect(fixture.opened.map(\.0) == ["a"])
        #expect(fixture.notices.unread.isEmpty)
        #expect(fixture.notices.notice == nil)
    }

    @Test func noticeRoutesToMainWindowOnlyWhenKey() {
        let fixture = Fixture()
        fixture.visibility.mainIsActiveAndKey = true
        fixture.visibility.mainChat = "b"
        fixture.notices.completed(chatID: "a", title: "Release planning")
        #expect(fixture.notices.notice?.destination == .mainWindow)
        // The chat already on screen in the key window is seen: no unread, no notice.
        fixture.notices.completed(chatID: "b", title: "Shown")
        #expect(fixture.notices.unread == ["a"])
        #expect(fixture.notices.notice?.chatID == "a")
    }

    @Test func noticeRoutesToIslandWhenInactiveWithWindowOpen() {
        let fixture = Fixture()
        fixture.visibility.mainChat = "a"
        fixture.visibility.usesIsland = true
        fixture.notices.completed(chatID: "a", title: "Release planning")
        #expect(fixture.notices.notice?.destination == .island)
        #expect(fixture.notices.unread == ["a"])
    }

    @Test func noticeRoutesToBarWhenFloatingBarChosen() {
        let fixture = Fixture()
        fixture.visibility.usesIsland = false
        fixture.notices.completed(chatID: "a", title: "Release planning")
        #expect(fixture.notices.notice?.destination == .floatingBar)
    }

    @Test func noticeOpenReopensQuickAskChat() throws {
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
    }
}
