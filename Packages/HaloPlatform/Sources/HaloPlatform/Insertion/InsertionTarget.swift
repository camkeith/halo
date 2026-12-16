import AppKit

/// The frontmost app, read on the main actor and handed to the AX queue (add-dictation
/// design.md D8 "Target at key-down"). The name is for the UI only and never logged.
public struct FrontmostApp: Sendable, Equatable {
    public var pid: pid_t
    public var bundleID: String?
    public var name: String?
    public var bundleURL: URL?

    public init(pid: pid_t, bundleID: String?, name: String?, bundleURL: URL?) {
        self.pid = pid
        self.bundleID = bundleID
        self.name = name
        self.bundleURL = bundleURL
    }

    /// `NSWorkspace.frontmostApplication`, nil when there is none.
    @MainActor public static func current() -> FrontmostApp? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        return FrontmostApp(
            pid: app.processIdentifier, bundleID: app.bundleIdentifier, name: app.localizedName,
            bundleURL: app.bundleURL)
    }
}

/// Where a transcript goes: the app, its class and its focused element (D8). Captured at
/// key-down for the focus-change rule (D7) and again at insertion for the route.
public struct InsertionTarget: Sendable, Equatable {
    /// The roles D7 counts as a text element.
    public static let textRoles: Set<String> = ["AXTextArea", "AXTextField", "AXComboBox", "AXSearchField"]

    public var app: FrontmostApp
    public var appClass: AppClass
    public var focus: FocusRead

    public init(app: FrontmostApp, appClass: AppClass, focus: FocusRead) {
        self.app = app
        self.appClass = appClass
        self.focus = focus
    }

    /// Reads the app's focused element on the AX queue when `readFocus` (typing is allowed for
    /// this target) and classifies it; without `readFocus` the focus is `unreadable` and no AX
    /// call is made. Halo's own focus is read on the main actor and never through AX (`OwnWindowText`).
    public static func capture(
        app: FrontmostApp, readFocus: Bool, accessibility: any AccessibilityClient, ownWindow: OwnWindowText = .live
    ) async -> InsertionTarget {
        let focus: FocusRead
        if app.pid == ownWindow.pid {
            focus = await ownWindow.focus()
        } else {
            focus = readFocus ? await accessibility.focusedTarget(pid: app.pid) : .unreadable
        }
        let element: FocusedElement? = if case .focused(let element) = focus { element } else { nil }
        let appClass = AppClass.classify(
            bundleID: app.bundleID,
            frameworks: frameworks(of: app.bundleURL),
            role: element?.role,
            subrole: element?.subrole,
            selectedTextSettable: element?.selectedTextSettable ?? false,
            hasWebAreaAncestor: element?.hasWebAreaAncestor ?? false)
        return InsertionTarget(app: app, appClass: appClass, focus: focus)
    }

    /// The focused element, when one was read.
    public var element: FocusedElement? {
        if case .focused(let element) = focus { element } else { nil }
    }

    /// A focused password field.
    public var isSecure: Bool { element?.isSecure ?? false }

    /// The focused element is a text element (D7): a text role or web content.
    public var hasTextField: Bool {
        guard let element else { return false }
        return element.hasWebAreaAncestor || element.role.map(Self.textRoles.contains) ?? false
    }

    /// What the planner needs. An unreadable focus counts as a focused element of the app's
    /// class, so a slow or closed AX tree still gets the keyed routes.
    public var plannerTarget: InsertionPlanner.Target {
        switch focus {
        case .apiDisabled: .apiDisabled
        case .noFocusedElement: .noFocusedElement
        case .unreadable: .focused(appClass, secure: false)
        case .focused(let element): .focused(appClass, secure: element.isSecure)
        }
    }

    /// The names in the app's `Contents/Frameworks`, empty when unreadable.
    private static func frameworks(of bundleURL: URL?) -> [String] {
        guard let bundleURL else { return [] }
        let path = bundleURL.appendingPathComponent("Contents/Frameworks").path
        return (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
    }
}

/// Process-local proof from the same element read back by the insertion route.
struct DictationField: Equatable, Sendable {
    private let pid: pid_t
    private let token: ElementToken

    init?(target: InsertionTarget, before: TextState, after: TextState, inserted: String) {
        guard target.appClass != .terminal, let element = target.element, !element.isSecure,
            element.selectedTextSettable, let role = element.role, InsertionTarget.textRoles.contains(role),
            let start = before.caret, let end = after.caret, !inserted.isEmpty
        else { return nil }
        // Key events target a process. A matching suffix or a length change alone cannot identify the field.
        let old = before.value.utf16
        let new = after.value.utf16
        let count = inserted.utf16.count
        guard start >= 0, start <= old.count, end == start + count, new.count == old.count + count,
            new.prefix(start).elementsEqual(old.prefix(start)),
            new.dropFirst(start).prefix(count).elementsEqual(inserted.utf16),
            new.dropFirst(end).elementsEqual(old.dropFirst(start))
        else { return nil }
        pid = target.app.pid
        token = element.token
    }
}

/// Tracks only the previous delivery. An unknown destination, including a delivery without an insert, breaks the run.
struct DictationFieldGroups {
    private var previous: (field: DictationField, id: UUID)?

    private var latestSession: SessionNumber?

    mutating func record(_ field: DictationField?, session: SessionNumber) -> UUID? {
        if let latestSession {
            // Cancellation can finish outside the ordered insertion queue. A late record stands alone.
            guard session > latestSession else { return field.map { _ in UUID() } }
            if session - latestSession != 1 { previous = nil }
        }
        latestSession = session
        guard let field else {
            previous = nil
            return nil
        }
        if let previous, previous.field == field { return previous.id }
        let id = UUID()
        previous = (field, id)
        return id
    }
}
