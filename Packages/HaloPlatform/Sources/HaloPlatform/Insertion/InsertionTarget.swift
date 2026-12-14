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
