import AppKit
import ApplicationServices
import HaloUI
import Testing

@testable import Halo

/// VoiceOver in the main window (add-library-views D21): with fixture data in Home Timeline, List and Calendar
/// Month, every item row is one element labeled "<time>, <title or preview>, <kind>", every day cell one element
/// labeled "<weekday>, <month> <day>, <counts>" (en_US), and every button has a title.
///
/// The tree is read as VoiceOver reads it, through the AX API on this process: AppKit fills table rows and SwiftUI
/// fills scroll view contents only for a connected assistive client. That needs the Accessibility grant the
/// development host already holds for dictation; without it (a CI runner) the suite is skipped, never requested.
@Suite(.enabled(if: AXIsProcessTrusted()), .serialized) @MainActor struct LibraryAccessibilityTests {
    /// "03:42 PM, Send the pricing deck to Ana, dictation".
    private static let rowLabel = /^\d{1,2}:\d{2}\s?[AP]M, .+, (dictation|note|meeting)$/
    /// "Friday, December 4, 3 dictations" or "Sunday, December 6, nothing".
    private static let dayLabel =
        /^(Monday|Tuesday|Wednesday|Thursday|Friday|Saturday|Sunday), [A-Z][a-z]+ \d{1,2}, (nothing|\d+ (dictation|note|meeting)s?(, \d+ (dictation|note|meeting)s?)*)$/

    @Test(arguments: [LibraryViewMode.timeline, .list])
    func rowsAreOneLabeledElement(_ mode: LibraryViewMode) async throws {
        let state = LibraryFixtures.state(mode: mode)
        let (window, elements) = try await shownTree(state, name: "rows-\(mode.rawValue)")
        defer { window.close() }

        withOffSpaceKnownIssue(window) {
            // Rows the collection has drawn; a row scrolled out of view has no cells yet. The sidebar is not checked.
            let rows = elements.filter { $0.role == "AXRow" && !$0.inner.isEmpty && !$0.path.contains("(Sidebar)") }
            let itemRows = rows.filter { !$0.isHeader }
            #expect(!itemRows.isEmpty, "no item rows; \(summary(elements))")
            for row in itemRows {
                let labels = row.inner.filter { $0.wholeMatch(of: Self.rowLabel) != nil }
                #expect(labels.count == 1, "row has \(labels.count) item labels: \(row.inner)")
                if mode == .timeline {
                    // The Timeline row is one element: nothing else in it speaks.
                    #expect(row.inner.count == 1, "row speaks more than one element: \(row.inner)")
                }
            }
            // Every spoken label is one the state draws.
            let expected = Set(
                mode == .list
                    ? state.listRows.map(\.accessibilityLabel)
                    : state.timelineDays.flatMap { $0.rows.map(\.accessibilityLabel) })
            let spoken = Set(itemRows.flatMap(\.inner).filter { $0.wholeMatch(of: Self.rowLabel) != nil })
            #expect(spoken.isSubset(of: expected), "labels the state does not draw: \(spoken.subtracting(expected))")
            assertButtonsHaveTitles(elements)
        }
    }

    @Test func dayCellsAreOneLabeledElement() async throws {
        let state = LibraryFixtures.state(mode: .calendar, period: .month)
        let (window, elements) = try await shownTree(state, name: "calendar-month")
        defer { window.close() }

        withOffSpaceKnownIssue(window) {
            let days = elements.filter { $0.label.wholeMatch(of: Self.dayLabel) != nil }
            #expect(days.count == 42, "\(days.count) day cells; \(summary(elements))")
            for day in days {
                #expect(day.role == "AXButton", "\(day.label) has role \(day.role)")
                #expect(day.inner.isEmpty, "\(day.label) has inner elements \(day.inner)")
            }
            let friday = days.first { $0.label.hasPrefix("Friday, December 4") }
            #expect(friday?.label == "Friday, December 4, 1 note, 2 dictations", "\(friday?.label ?? "none")")
            assertButtonsHaveTitles(elements)
        }
    }

    // MARK: Helpers

    /// AppKit lists only the windows on the active Space in the AX tree. When another app is in full screen on the
    /// development Mac, the test window opens on a different Space and the tree is empty; the expectations then
    /// record a known issue instead of failing, and run in full whenever the window is on the active Space.
    private func withOffSpaceKnownIssue(_ window: NSWindow, _ body: () -> Void) {
        let offSpace = !window.isOnActiveSpace
        withKnownIssue("the window is not on the active Space", isIntermittent: true) {
            body()
        } when: {
            offSpace
        }
    }

    /// Shows `state` in a window and reads its accessibility tree through the AX API.
    private func shownTree(_ state: LibraryWindowState, name: String) async throws -> (NSWindow, [AXNode]) {
        let window = MainWindowController.makeWindow(state: state)
        let identifier = "library-accessibility-\(name)-\(UUID().uuidString)"
        window.setAccessibilityIdentifier(identifier)
        window.orderFront(nil)
        try await Task.sleep(for: .milliseconds(800))
        // The first read connects the client and builds the tree; the second reads it filled in.
        _ = AXTree.read(windowIdentifier: identifier)
        try await Task.sleep(for: .milliseconds(500))
        let elements = AXTree.read(windowIdentifier: identifier)
        if elements.count <= 1 { AXTree.reportEmptyTree(for: window, identifier: identifier) }
        return (window, elements)
    }

    private func assertButtonsHaveTitles(_ elements: [AXNode]) {
        // The window's close, minimize and zoom buttons and the scroll bars' arrows are AppKit's own, named by
        // their subrole.
        let system: Set<String> = ["AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton"]
        let untitled = elements.filter { node in
            node.role == "AXButton" && node.label.isEmpty && !system.contains(node.subrole)
                && !node.path.contains("AXScrollBar")
        }
        #expect(untitled.isEmpty, "buttons without a title: \(untitled.map(\.path))")
    }

    private func summary(_ elements: [AXNode]) -> String {
        "\(elements.count) elements: " + elements.prefix(120).map(\.path).joined(separator: "; ")
    }
}

/// One accessibility element as VoiceOver reaches it, with the labels of the elements inside it.
struct AXNode: Sendable {
    let role: String
    /// AXCloseButton and the like for the window's own buttons.
    let subrole: String
    let label: String
    /// All textual AX descriptions, titles and values, including those masked by the preferred label.
    let textValues: [String]
    let path: String
    /// A heading inside (a Timeline day header row).
    let isHeader: Bool
    /// Labels of the elements inside a row or button that VoiceOver would stop on.
    let inner: [String]
}

/// Reads a window's accessibility tree through the AX API on this process. The calls run on the main thread: AppKit
/// answers a request from its own process on the calling thread, and SwiftUI's tree must be read on the main actor
/// (from another thread the read does not return).
@MainActor enum AXTree {
    /// Diagnose the hosted window and AX transport without dumping any window titles or content.
    static func reportEmptyTree(for window: NSWindow, identifier: String) {
        let app = AXUIElementCreateApplication(getpid())
        AXUIElementSetMessagingTimeout(app, 2)
        let enumerations = [kAXChildrenAttribute, kAXWindowsAttribute].map { attribute in
            var value: CFTypeRef?
            let error = AXUIElementCopyAttributeValue(app, attribute as CFString, &value)
            let elements = (value as? [AnyObject]) ?? []
            var idStatuses: [Int32] = []
            var matchingChildren = "missing"
            for object in elements {
                let element = object as! AXUIElement
                var id: CFTypeRef?
                let status = AXUIElementCopyAttributeValue(element, kAXIdentifierAttribute as CFString, &id)
                idStatuses.append(status.rawValue)
                if id as? String == identifier {
                    var children: CFTypeRef?
                    let childStatus =
                        AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &children)
                    matchingChildren = "status=\(childStatus.rawValue) count=\((children as? [AnyObject])?.count ?? 0)"
                }
            }
            return "\(attribute) status=\(error.rawValue) count=\(elements.count) idStatuses=\(idStatuses) "
                + "fixtureChildren=\(matchingChildren)"
        }
        print(
            "Hosted AX: trusted=\(AXIsProcessTrusted()) appActive=\(NSApp.isActive) "
                + "policy=\(NSApp.activationPolicy().rawValue) appWindows=\(NSApp.windows.count) "
                + "visible=\(window.isVisible) key=\(window.isKeyWindow); " + enumerations.joined(separator: "; ")
        )
    }

    static func read(windowIdentifier: String) -> [AXNode] {
        let pid = getpid()
        return walkWindow(pid: pid, identifier: windowIdentifier)
    }

    private static func walkWindow(pid: pid_t, identifier: String) -> [AXNode] {
        let app = AXUIElementCreateApplication(pid)
        // The app's children: AXWindows of this process did not return when read from another thread.
        let window = children(of: app, attribute: kAXChildrenAttribute).first {
            string($0, kAXIdentifierAttribute) == identifier
        }
        guard let window else { return [] }
        var nodes: [AXNode] = []
        visit(window, path: "", depth: 0, into: &nodes)
        return nodes
    }

    private static func visit(
        _ element: AXUIElement, path: String, depth: Int, into nodes: inout [AXNode]
    ) {
        guard depth < 40 else { return }
        let role = string(element, kAXRoleAttribute) ?? "AXUnknown"
        let text = accessibleText(role: role) { string(element, $0) }
        let label = text.label
        let here = path + "/" + role + (label.isEmpty ? "" : "(\(label))")
        var inner: [String] = []
        var header = false
        if role == "AXRow" || role == "AXButton" { collect(element, labels: &inner, header: &header, depth: 0) }
        let subrole = string(element, kAXSubroleAttribute) ?? ""
        nodes.append(
            AXNode(
                role: role, subrole: subrole, label: label, textValues: text.values, path: here, isHeader: header,
                inner: inner))
        for child in children(of: element, attribute: kAXChildrenAttribute) {
            visit(child, path: here, depth: depth + 1, into: &nodes)
        }
    }

    /// The labels inside `element`, skipping the containers (groups, cells) VoiceOver passes through.
    private static func collect(
        _ element: AXUIElement, labels: inout [String], header: inout Bool, depth: Int
    ) {
        guard depth < 20 else { return }
        for child in children(of: element, attribute: kAXChildrenAttribute) {
            let role = string(child, kAXRoleAttribute) ?? ""
            if role == "AXHeading" { header = true }
            let label = accessibleText(role: role) { string(child, $0) }.label
            if !label.isEmpty && role != "AXGroup" && role != "AXCell" { labels.append(label) }
            collect(child, labels: &labels, header: &header, depth: depth + 1)
        }
    }

    /// What VoiceOver speaks as the name: the description (SwiftUI's label), else the title, else a static
    /// text's value.
    static func accessibleText(role: String, attribute: (String) -> String?) -> (label: String, values: [String]) {
        let names = [kAXDescriptionAttribute, kAXTitleAttribute].compactMap(attribute).filter { !$0.isEmpty }
        let value = attribute(kAXValueAttribute)
        let label = names.first ?? (role == "AXStaticText" ? value : nil) ?? ""
        return (label, names + [value].compactMap { $0 })
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        AXUIElementSetMessagingTimeout(element, 2)
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func children(of element: AXUIElement, attribute: String) -> [AXUIElement] {
        var value: CFTypeRef?
        AXUIElementSetMessagingTimeout(element, 2)
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
            let array = value as? [AnyObject]
        else { return [] }
        return array.map { $0 as! AXUIElement }
    }
}
