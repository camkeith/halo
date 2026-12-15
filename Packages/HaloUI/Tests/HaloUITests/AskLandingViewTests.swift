import Foundation
import HaloUI
import Testing

@Suite struct AskLandingViewTests {
    @Test func introductionNamesOnlyShippedKinds() {
        #expect(landing().introduction == "Ask reads your dictations on this Mac.")
        #expect(
            landing(kinds: [.dictations, .notes]).introduction == "Ask reads your notes and dictations on this Mac.")
        #expect(
            landing(kinds: [.dictations, .meetings, .notes]).introduction
                == "Ask reads your meetings, notes and dictations on this Mac.")
    }

    @Test func emptyLibraryNamesTheCurrentKeyAndHidesStarters() {
        let state = landing(hasLibraryItems: false)
        #expect(
            state.introduction
                == "Ask answers from what Halo keeps. Dictate anywhere by holding Right Option, and it shows up here.")
        #expect(state.visibleStarters.isEmpty)
    }

    @Test func landingFadesInPlaceUnlessReduceMotionIsOn() {
        #expect(AskLandingState.fadeDuration(appearance: AskAppearance()) == 0.12)
        #expect(AskLandingState.fadeDuration(appearance: AskAppearance(reduceMotion: true)) == 0)
        #expect(abs(AskLandingState.greetingTop(detailHeight: 700) - 196) < 0.01)
        #expect(AskLandingState.greetingTop(detailHeight: 200) == 72)
    }

    @Test func startersAndRecentRespectTheirCaps() {
        let state = landing()
        #expect(state.visibleStarters == ["One", "Two", "Three"])
        #expect(state.recent.map(\.id) == ["6", "5", "4", "3", "2"])
    }

    @Test func dayGroupsSortNewestFirstUsingTheViewingCalendar() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: -8 * 3600)!
        let chats = [chat(0, at: 25200), chat(1, at: 32400), chat(2, at: 28800)]
        let groups = AskChatListView.days(for: chats, calendar: calendar)
        #expect(groups.map { $0.chats.map(\.id) } == [["1", "2"], ["0"]])
    }

    @Test func writingShowsAnElapsedTimerAndWaitingAndUnreadAreDistinct() {
        let now = Date(timeIntervalSince1970: 90)
        let writing = AskChatRowInput.State.writing(since: Date(timeIntervalSince1970: 15))
        #expect(writing.status(at: now) == "Writing · 1:15")
        #expect(AskChatRowInput.State.waiting.status(at: now) == "Waiting")
        #expect(AskChatRowInput.State.unread.status(at: now) == "Unread")
    }

    private func landing(
        kinds: Set<AskLandingState.Kind> = [.dictations], hasLibraryItems: Bool = true
    ) -> AskLandingState {
        AskLandingState(
            kinds: kinds, hasLibraryItems: hasLibraryItems, dictationKey: "Right Option",
            starters: ["One", "Two", "Three", "Four"],
            chats: (1...6).map { chat($0, at: Double($0)) }
        )
    }

    private func chat(_ id: Int, at time: TimeInterval) -> AskChatRowInput {
        AskChatRowInput(id: String(id), title: "Chat \(id)", updatedAt: Date(timeIntervalSince1970: time))
    }
}
