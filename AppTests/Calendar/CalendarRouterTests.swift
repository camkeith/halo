import AppKit
import Foundation
import HaloCore
import HaloUI
import Testing

@testable import Halo

/// A workspace whose handlers the test sets; it opens nothing and makes no network request.
@MainActor final class FakeCalendarWorkspace: CalendarWorkspace {
    static let browser = URL(fileURLWithPath: "/Applications/Example Browser.app")
    static let calendarApp = URL(fileURLWithPath: "/System/Applications/Calendar.app")

    var handlers: [String: URL] = ["https": browser, "http": browser]
    var webHandlers: [URL: URL] = [:]
    var apps: [String: URL] = [CalendarDefaultRouter.calendarBundleID: calendarApp]
    private(set) var opened: [URL] = []
    private(set) var launched: [URL] = []
    private(set) var browserOpens: [(url: URL, application: URL)] = []

    func applicationURL(toOpen url: URL) -> URL? { webHandlers[url] ?? url.scheme.flatMap { handlers[$0] } }
    func applicationURL(bundleIdentifier: String) -> URL? { apps[bundleIdentifier] }
    func open(_ url: URL) { opened.append(url) }
    func open(_ url: URL, withApplicationAt app: URL) { browserOpens.append((url, app)) }
    func openApplication(at url: URL) { launched.append(url) }
}

/// The router seam (add-calendar-views D19): the default router's served and hidden actions, and the Debug fixture
/// router that serves everything and records calls.
@MainActor @Suite struct CalendarRouterTests {
    let workspace = FakeCalendarWorkspace()
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("io.github.camkeith.halo.tests.\(UUID().uuidString)"))
    let library = LibraryWindowModel(store: nil, defaults: LibraryTestStore.defaults())
    let key = OccurrenceKey(itemID: "event", instance: .occurrence(Date(timeIntervalSince1970: 1_800_000_000)))
    let zoom = URL(string: "https://zoom.us/j/123")!

    private var router: CalendarDefaultRouter {
        CalendarDefaultRouter(workspace: workspace, pasteboard: pasteboard, library: library)
    }

    @Test func defaultRouterHidesWhatHaloCannotServe() {
        let router = router
        for action in [
            CalendarAction.openRecording("r"), .recordIntent(key), .setRecordIntent(key, true),
            .forgetRecordIntent(key),
        ] {
            #expect(router.availability(action) == .hidden, "\(action)")
        }
        #expect(!router.isRecordIntentOn(key))
    }

    @Test func defaultRouterServesTheCalendarAppLinksAndDictations() {
        let router = router
        #expect(router.availability(.openInCalendar) == .shown(help: "Opens the Calendar app"))
        #expect(router.availability(.join(zoom)) == .shown(help: "Opens the call in your browser"))
        #expect(router.availability(.openURL(zoom)) == .shown(help: "Opens in your browser"))
        #expect(router.availability(.copyLink(zoom)) == .shown(help: "Copies the link"))
        #expect(router.availability(.openDictation("d")) == .shown(help: "Opens in Dictations"))
    }

    @Test func deleteIsOfferedOnlyWhenWiredAndOnlyForChangeableEvents() async {
        let router = router
        #expect(router.availability(.deleteEvent(key)) == .hidden)
        var deleted: [OccurrenceKey] = []
        router.deleteEvent = { deleted.append($0) }
        var event = CalendarEventMapper.occurrence(
            FakeCalendar.fields("a", start: FakeCalendar.date(8, 9)), calendar: nil, participants: nil, notes: nil,
            fetchZone: .current)
        func offersDelete() -> Bool {
            CalendarEventActions.items(for: event, now: FakeCalendar.date(8), router: router)
                .contains { $0.command == .deleteEvent }
        }
        #expect(offersDelete())
        for reason in [CalendarReadOnlyReason.subscribed, .holidays, .birthdays, .suggestions, .invitation, .calendar] {
            event.readOnlyReason = reason
            #expect(!offersDelete(), "\(reason)")
        }
        await router.perform(.deleteEvent(event.key))
        #expect(deleted == [event.key])
    }

    @Test func joinNamesTheHandlerNeverTheHost() {
        workspace.handlers["http"] = URL(fileURLWithPath: "/Applications/Example Call Handler.app")
        let router = router
        let appLink = URL(string: "http://zoom.us/j/123")!
        #expect(router.availability(.join(appLink)) == .shown(help: "Opens the call in Example Call Handler"))
        // A zoom.us https link opens in the browser, so its tooltip says so.
        #expect(router.availability(.join(zoom)) == .shown(help: "Opens the call in your browser"))
        // Nothing opens it: no button.
        #expect(router.availability(.join(URL(string: "unknownscheme://x")!)) == .hidden)
    }

    @Test func joinDoesNotOpenUntrustedDestinations() async throws {
        workspace.handlers["zoommtg"] = FakeCalendarWorkspace.browser
        let router = router
        let lookalike = try #require(URL(string: "https://notzoom.us/j/123"))
        let native = try #require(URL(string: "zoommtg://zoom.us/join?confno=1"))
        let userInfo = try #require(URL(string: "https://alice:secret@zoom.us/j/123"))
        for url in [lookalike, native, userInfo] {
            #expect(router.availability(.join(url)) == .hidden)
            await router.perform(.join(url))
        }
        #expect(workspace.opened.isEmpty)
    }

    @Test func performHandsLinksToTheWorkspace() async {
        let router = router
        await router.perform(.join(zoom))
        await router.perform(.openURL(URL(string: "https://example.com/agenda")!))
        await router.perform(.openInCalendar)
        #expect(workspace.opened == [zoom])
        #expect(workspace.browserOpens.map(\.url) == [URL(string: "https://example.com/agenda")!])
        #expect(workspace.launched == [FakeCalendarWorkspace.calendarApp])
        // A hidden action does nothing.
        await router.perform(.openRecording("r"))
        await router.perform(.join(URL(string: "unknownscheme://x")!))
        #expect(workspace.opened == [zoom])
    }

    @Test func genericLinksRefuseNonWebSchemesCredentialsAndMissingBrowser() async throws {
        workspace.handlers["example-app"] = FakeCalendarWorkspace.browser
        workspace.handlers["file"] = FakeCalendarWorkspace.browser
        workspace.handlers["mailto"] = FakeCalendarWorkspace.browser
        let router = router
        for spelling in [
            "example-app://open/agenda", "file:///tmp/agenda", "mailto:team@example.net",
            "https://alice:secret@example.com/agenda", "https:/agenda",
        ] {
            let action = CalendarAction.openURL(try #require(URL(string: spelling)))
            #expect(router.availability(action) == .hidden)
            #expect(await !router.perform(action))
        }
        let web = try #require(URL(string: "https://example.com/agenda"))
        workspace.webHandlers[web] = FakeCalendarWorkspace.browser
        workspace.handlers["https"] = nil
        #expect(router.availability(.openURL(web)) == .hidden)
        #expect(await !router.perform(.openURL(web)))
        #expect(workspace.opened.isEmpty)
        #expect(workspace.browserOpens.isEmpty)
    }

    @Test func calendarAppMissingHidesOpenInCalendar() {
        workspace.apps = [:]
        #expect(router.availability(.openInCalendar) == .hidden)
    }

    @Test func copyLinkWritesOnlyTheLink() async {
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("earlier", forType: .rtf)
        #expect(await router.perform(.copyLink(zoom)))
        #expect(pasteboard.string(forType: .URL) == zoom.absoluteString)
        #expect(pasteboard.string(forType: .string) == zoom.absoluteString)
        // One item, the link alone: what was there before is gone.
        #expect(pasteboard.pasteboardItems?.count == 1)
        #expect(pasteboard.data(forType: .rtf) == nil)
    }

    @Test func copyLinkRefusesCredentialsWithoutReplacingTheClipboard() async {
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("earlier", forType: .string)
        let action = CalendarAction.copyLink(URL(string: "https://alice:secret@zoom.us/j/123")!)
        #expect(router.availability(action) == .hidden)
        #expect(await !router.perform(action))
        #expect(pasteboard.string(forType: .string) == "earlier")
    }

    @Test func openInDictationsSelectsDictationsAndPushesTheItem() async {
        library.state.select(.section(.home))
        await router.perform(.openDictation("d42"))
        #expect(library.state.destination == .section(.dictations))
        #expect(library.state.path == [.item(.dictation, "d42")])
    }

    @Test func openMeetingAndOpenNotePushTheItemInItsSection() async {
        let router = router
        #expect(router.availability(.openMeeting("m1")) == .shown(help: "Opens in Meetings"))
        #expect(router.availability(.openNote("n1")) == .shown(help: "Opens in Notes"))
        await router.perform(.openMeeting("m1"))
        #expect(library.state.destination == .section(.meetings))
        #expect(library.state.path == [.item(.meeting, "m1")])
        await router.perform(.openNote("n1"))
        #expect(library.state.destination == .section(.notes))
        #expect(library.state.path == [.item(.note, "n1")])
    }

    @Test func fixtureRouterServesEverythingAndRecordsCalls() async {
        let router = CalendarFixtureRouter()
        for action in [
            CalendarAction.openInCalendar, .join(zoom), .openURL(zoom), .copyLink(zoom), .openDictation("d"),
            .openMeeting("m"), .openRecording("r"), .openNote("n"), .recordIntent(key), .setRecordIntent(key, true),
        ] {
            #expect(router.availability(action).isShown, "\(action)")
        }
        #expect(!router.isRecordIntentOn(key))
        await router.perform(.setRecordIntent(key, true))
        #expect(router.isRecordIntentOn(key))
        await router.perform(.openMeeting("m"))
        await router.perform(.forgetRecordIntent(key))
        #expect(!router.isRecordIntentOn(key))
        #expect(router.performed == [.setRecordIntent(key, true), .openMeeting("m"), .forgetRecordIntent(key)])
    }
}
