import AppKit
import HaloCore

/// Every action a calendar surface can offer (add-calendar-views D19). Actions carry identifiers and links only,
/// never an event's title.
nonisolated enum CalendarAction: Hashable, Sendable {
    /// Opens the Calendar app (reply, invite, attachments and anything else EventKit cannot do).
    case openInCalendar
    /// Opens the Calendars permissions pane in System Settings.
    case openCalendarAccessSettings
    /// Opens the call link with its registered app or the browser.
    case join(URL)
    /// Opens an HTTP(S) event link in the default browser.
    case openURL(URL)
    /// Writes the link alone to the general pasteboard.
    case copyLink(URL)
    case openDictation(String)
    case copyDictation(String)
    case openMeeting(String)
    case openRecording(String)
    case openNote(String)
    /// Reads whether "Record When It Starts" is on for one occurrence (D8).
    case recordIntent(OccurrenceKey)
    case setRecordIntent(OccurrenceKey, Bool)
    /// The occurrence was deleted (D14); identifiers only.
    case forgetRecordIntent(OccurrenceKey)
    /// Delete the event through `CalendarWriter` (add-calendar-editing 1.13).
    case deleteEvent(OccurrenceKey)
    /// Open the editor on the event, or on a copy of it (2.2, 5.3).
    case editEvent(OccurrenceKey)
    case duplicateEvent(OccurrenceKey)
}

/// Whether a surface draws an action. A hidden action is absent everywhere at once, never disabled (D19).
nonisolated enum CalendarActionAvailability: Equatable, Sendable {
    case hidden
    /// Drawn, with its tooltip and VoiceOver hint.
    case shown(help: String)

    var isShown: Bool { self != .hidden }
}

/// The one router every calendar surface asks before it draws an action and performs through (D19, D29).
/// add-calendar-links supplies the production router for meetings, recordings, notes and the Record intent.
protocol CalendarLinkRouter: AnyObject {
    func availability(_ action: CalendarAction) -> CalendarActionAvailability
    /// Whether the Record intent is on for `key`; asked only when `.recordIntent(key)` is shown.
    func isRecordIntentOn(_ key: OccurrenceKey) -> Bool
    /// Whether the action was dispatched. For Copy Link, true means the pasteboard accepted the item.
    @discardableResult func perform(_ action: CalendarAction) async -> Bool
}

/// Shared by the Event menu and Calendar context menus.
enum CalendarEventActions {
    /// Local navigation belongs only to the empty-grid context menu.
    enum GridCommand: Int, CaseIterable {
        case newEvent, today, date

        var title: String {
            switch self {
            case .newEvent: "New Event"
            case .today: "Go to Today"
            case .date: "Go to Date…"
            }
        }
    }

    enum Command: Int {
        case join, copyLink, openInCalendar, openDictation, copyDictation, deleteEvent, editEvent, duplicateEvent

        var title: String {
            switch self {
            case .join: "Join Call"
            case .copyLink: "Copy Link"
            case .openInCalendar: "Open in Calendar"
            case .openDictation: "Open in Dictations"
            case .copyDictation: "Copy"
            case .deleteEvent: "Delete Event"
            case .editEvent: "Edit Event"
            case .duplicateEvent: "Duplicate"
            }
        }
    }

    struct Item {
        let command: Command
        let action: CalendarAction
        let help: String
    }

    static func activeCallLink(for event: CalendarOccurrence, now: Date) -> URL? {
        guard !event.isAllDay, event.status != .canceled, now < event.end else { return nil }
        return event.callLinkURL
    }

    static func items(for event: CalendarOccurrence?, now: Date, router: any CalendarLinkRouter) -> [Item] {
        guard let event else { return [] }
        let callLink = activeCallLink(for: event, now: now)
        let eventURL = event.url == event.callLinkURL ? nil : event.url
        return visibleItems(
            [
                (.join, callLink.map(CalendarAction.join)),
                (.copyLink, (callLink ?? eventURL).map(CalendarAction.copyLink)),
                (.openInCalendar, .openInCalendar),
                // Read-only calendars, birthdays, holidays, suggestions and invitations offer no change (D11).
                (.editEvent, event.readOnlyReason == nil ? .editEvent(event.key) : nil),
                (.duplicateEvent, event.readOnlyReason == nil ? .duplicateEvent(event.key) : nil),
                (.deleteEvent, event.readOnlyReason == nil ? .deleteEvent(event.key) : nil),
            ], router: router)
    }

    static func items(forDictation item: CalendarHaloItem?, router: any CalendarLinkRouter) -> [Item] {
        guard let item, item.kind == .dictation else { return [] }
        return visibleItems(
            [
                (.openDictation, .openDictation(item.id)),
                (.copyDictation, item.canCopyDictation ? .copyDictation(item.id) : nil),
            ], router: router)
    }

    private static func visibleItems(
        _ candidates: [(Command, CalendarAction?)], router: any CalendarLinkRouter
    ) -> [Item] {
        candidates.compactMap { command, action in
            guard let action, case .shown(let help) = router.availability(action) else { return nil }
            return Item(command: command, action: action, help: help)
        }
    }
}

/// What the default router needs from `NSWorkspace`; tests pass a fake.
protocol CalendarWorkspace: AnyObject {
    /// The app LaunchServices opens `url` with, nil when none.
    func applicationURL(toOpen url: URL) -> URL?
    /// The installed app with this bundle identifier, nil when none.
    func applicationURL(bundleIdentifier: String) -> URL?
    func open(_ url: URL)
    func open(_ url: URL, withApplicationAt app: URL)
    func openApplication(at url: URL)
}

/// The system workspace.
final class SystemCalendarWorkspace: CalendarWorkspace {
    func applicationURL(toOpen url: URL) -> URL? { NSWorkspace.shared.urlForApplication(toOpen: url) }

    func applicationURL(bundleIdentifier: String) -> URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)
    }

    func open(_ url: URL) { NSWorkspace.shared.open(url) }

    func open(_ url: URL, withApplicationAt app: URL) {
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }

    func openApplication(at url: URL) {
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }
}

/// The production router (D19): Open in Calendar, Join, links, Copy Link, Open in Dictations, Open Meeting and Open Note
/// (add-small-requests D1). Open Recording and the Record intent are hidden until add-calendar-links serves them. Nothing
/// here makes a network call: links are handed to LaunchServices, and the tooltip names the app that will open them,
/// never guessed from the link's host (review E13, M13).
final class CalendarDefaultRouter: CalendarLinkRouter {
    static let calendarBundleID = "com.apple.iCal"

    private let workspace: any CalendarWorkspace
    private let pasteboard: NSPasteboard
    private let library: LibraryWindowModel
    /// Set only in a build that may change calendars; without it Delete Event is not offered anywhere.
    var deleteEvent: ((OccurrenceKey) -> Void)?
    var editEvent: ((OccurrenceKey) -> Void)?
    var duplicateEvent: ((OccurrenceKey) -> Void)?

    init(workspace: any CalendarWorkspace, pasteboard: NSPasteboard = .general, library: LibraryWindowModel) {
        self.workspace = workspace
        self.pasteboard = pasteboard
        self.library = library
    }

    func availability(_ action: CalendarAction) -> CalendarActionAvailability {
        switch action {
        case .openInCalendar:
            workspace.applicationURL(bundleIdentifier: Self.calendarBundleID) == nil
                ? .hidden : .shown(help: "Opens the Calendar app")
        case .openCalendarAccessSettings:
            .shown(help: "Opens Privacy & Security › Calendars")
        case .join(let url):
            if CallLinkHost.provider(for: url) != nil, Self.isWebLink(url), let destination = opener(for: url) {
                .shown(help: "Opens the call \(destination)")
            } else {
                .hidden
            }
        case .openURL(let url):
            browser(for: url) == nil ? .hidden : .shown(help: "Opens in your browser")
        case .copyLink(let url):
            Self.isWebLink(url) ? .shown(help: "Copies the link") : .hidden
        case .openDictation:
            .shown(help: "Opens in Dictations")
        case .copyDictation:
            .shown(help: "Copies the dictation")
        case .openMeeting:
            library.state.registry.shipped.contains(.meetings) ? .shown(help: "Opens in Meetings") : .hidden
        case .openNote:
            library.state.registry.shipped.contains(.notes) ? .shown(help: "Opens in Notes") : .hidden
        case .openRecording, .recordIntent, .setRecordIntent, .forgetRecordIntent:
            .hidden
        case .deleteEvent:
            deleteEvent == nil ? .hidden : .shown(help: "Deletes the event, with Undo")
        case .editEvent:
            editEvent == nil ? .hidden : .shown(help: "Opens the event editor")
        case .duplicateEvent:
            duplicateEvent == nil ? .hidden : .shown(help: "Starts a new event from this one")
        }
    }

    func isRecordIntentOn(_ key: OccurrenceKey) -> Bool { false }

    @discardableResult func perform(_ action: CalendarAction) async -> Bool {
        guard availability(action).isShown else { return false }
        switch action {
        case .openInCalendar:
            guard let app = workspace.applicationURL(bundleIdentifier: Self.calendarBundleID) else { return false }
            workspace.openApplication(at: app)
        case .openCalendarAccessSettings:
            workspace.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")!)
        case .join(let url):
            workspace.open(url)
        case .openURL(let url):
            guard let browser = browser(for: url) else { return false }
            workspace.open(url, withApplicationAt: browser)
        case .copyLink(let url):
            let item = NSPasteboardItem()
            guard item.setString(url.absoluteString, forType: .URL),
                item.setString(url.absoluteString, forType: .string)
            else { return false }
            pasteboard.clearContents()
            return pasteboard.writeObjects([item])
        case .openDictation(let id):
            library.showDictations(selecting: id)
        case .copyDictation(let id):
            return await library.copyDictations([id])
        case .openMeeting(let id):
            library.showMeeting(id)
        case .openNote(let id):
            library.showNote(id)
        case .openRecording, .recordIntent, .setRecordIntent, .forgetRecordIntent:
            return false
        case .deleteEvent(let key):
            deleteEvent?(key)
        case .editEvent(let key):
            editEvent?(key)
        case .duplicateEvent(let key):
            duplicateEvent?(key)
        }
        return true
    }

    private static func isWebLink(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
            let host = url.host(percentEncoded: true), !host.isEmpty
        else { return false }
        return url.user(percentEncoded: true) == nil && url.password(percentEncoded: true) == nil
    }

    private var defaultBrowser: URL? { workspace.applicationURL(toOpen: URL(string: "https:")!) }

    private func browser(for url: URL) -> URL? { Self.isWebLink(url) ? defaultBrowser : nil }

    /// "in your browser" when the link's handler is the default browser (the handler of a plain https URL), else "in"
    /// and the handler's name; nil when nothing opens it.
    private func opener(for url: URL) -> String? {
        guard let handler = workspace.applicationURL(toOpen: url) else { return nil }
        if defaultBrowser == handler {
            return "in your browser"
        }
        return "in \(Self.displayName(of: handler))"
    }

    /// The app's display name from its bundle, else its file name without ".app".
    static func displayName(of app: URL) -> String {
        let bundle = Bundle(url: app)
        let name =
            bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String
        return name ?? app.deletingPathExtension().lastPathComponent
    }
}
