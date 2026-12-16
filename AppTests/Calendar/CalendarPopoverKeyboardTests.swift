import AppKit
import HaloCore
import Testing

@testable import Halo

@MainActor struct CalendarPopoverKeyboardTests {
    @Test(arguments: [true, false])
    func clusterArrowsAndSpaceFollowTheAvailableTabStop(canOpen: Bool) async throws {
        let ids = ["first", "second", "third", "fourth"]
        let items = ids.enumerated().map { minute, id in
            let start = FakeCalendar.date(9, 2, minute)
            return CalendarHaloItem(id: id, kind: .dictation, start: start, end: start, title: id)
        }
        let model = CalendarModelHarness(haloSources: [CalendarFixtureSource(kind: .dictation, items: items)]).model
        try #require(await eventually { model.haloItems.count == items.count })
        let router = DictationRouter(canOpen: canOpen)
        let rows = CalendarDictationCluster(anchorID: ids[0], model: model, calendar: .current, router: router)
        try #require(rows.items.map(\.id) == ids && rows.selectedID == ids[0] && rows.stop == .list)

        let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let shiftTab = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .shift, timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: "\t", charactersIgnoringModifiers: "\t",
                isARepeat: false, keyCode: 48))
        var requested: [String] = []
        func handle(_ event: NSEvent) -> Bool {
            rows.handle(event, keyboardNavigation: true) { requested.append($0) }
        }

        try #require(handle(Key.down.event(in: window)) && rows.selectedID == ids[1])
        #expect(handle(Key.tab.event(in: window)))
        #expect(rows.stop == (canOpen ? .open : .list))
        #expect(handle(shiftTab))
        #expect(rows.stop == .list)
        #expect(handle(Key.tab.event(in: window)))
        #expect(rows.stop == (canOpen ? .open : .list))
        #expect(handle(Key.down.event(in: window)))
        #expect(rows.selectedID == (canOpen ? ids[1] : ids[2]))
        #expect(handle(Key.up.event(in: window)))
        #expect(rows.selectedID == ids[1] && requested.isEmpty)

        #expect(handle(Key.space.event(in: window)) == canOpen)
        #expect(requested == (canOpen ? [ids[1]] : []))
        for id in requested { #expect(await rows.open(id)) }
        #expect(router.performed == (canOpen ? [.openDictation(ids[1])] : []))
    }

    private final class DictationRouter: CalendarLinkRouter {
        let canOpen: Bool
        private(set) var performed: [CalendarAction] = []

        init(canOpen: Bool) { self.canOpen = canOpen }

        func availability(_ action: CalendarAction) -> CalendarActionAvailability {
            if case .openDictation = action, canOpen { return .shown(help: "Opens in Dictations") }
            return .hidden
        }

        func isRecordIntentOn(_ key: OccurrenceKey) -> Bool { false }

        func perform(_ action: CalendarAction) async -> Bool {
            performed.append(action)
            return true
        }
    }
}
