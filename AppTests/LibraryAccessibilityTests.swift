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
    /// "3:42 PM, Send the pricing deck to Ana, dictation"; a meeting adds its source, length and state ("1:00 PM,
    /// Design review, meeting, Zoom, 42:10").
    private static let rowLabel = /^\d{1,2}:\d{2}\s?[AP]M, .+, (dictation|note|meeting(, .+)?)$/
    /// "Friday, December 4, 3 dictations" or "Sunday, December 6, nothing".
    private static let dayLabel =
        /^(Monday|Tuesday|Wednesday|Thursday|Friday|Saturday|Sunday), [A-Z][a-z]+ \d{1,2}, (nothing|\d+ (dictation|note|meeting)s?(, \d+ (dictation|note|meeting)s?)*)$/

    /// "3 hours later".
    private static let gapLabel = /^[0-9]+ hours later$/

    @Test(arguments: [LibraryViewMode.timeline, .list])
    func rowsAreOneLabeledElement(_ mode: LibraryViewMode) async throws {
        let state = LibraryFixtures.state(mode: mode)
        let (window, elements) = try await shownTree(state, name: "rows-\(mode.rawValue)")
        defer { window.close() }

        withOffSpaceKnownIssue(window) {
            // Rows the collection has drawn; a row scrolled out of view has no cells yet. The sidebar is not checked.
            let rows = elements.filter { $0.role == "AXRow" && !$0.inner.isEmpty && !$0.path.contains("(Sidebar)") }
            // The now line and the gap markers are rail rows with one label of their own (improve-timeline D4, D10).
            let markers = rows.filter { row in row.inner.contains { Self.isMarker($0) } }
            for marker in markers {
                #expect(marker.inner.count == 1, "a marker row speaks \(marker.inner)")
            }
            let itemRows = rows.filter { row in !row.isHeader && !row.inner.contains { Self.isMarker($0) } }
            #expect(!itemRows.isEmpty, "no item rows; \(summary(elements))")
            for row in itemRows {
                let labels = row.inner.filter { $0.wholeMatch(of: Self.rowLabel) != nil }
                #expect(labels.count == 1, "row has \(labels.count) item labels: \(row.inner)")
                if mode == .timeline {
                    // The Timeline row is one element: nothing else in it speaks, not even its mark.
                    #expect(row.inner.count == 1, "row speaks more than one element: \(row.inner)")
                }
            }
            if mode == .timeline {
                #expect(markers.contains { $0.inner == ["Now"] }, "no now line; \(summary(elements))")
            } else {
                #expect(markers.isEmpty, "the List speaks rail markers: \(markers.map(\.inner))")
            }
            // Every spoken label is one the state draws; the rail's rows carry the same labels as the List's.
            let labels = Dictionary(uniqueKeysWithValues: state.listRows.map { ($0.id, $0.accessibilityLabel) })
            let expected = Set(
                mode == .list
                    ? state.listRows.map(\.accessibilityLabel)
                    : state.timelineRail.rowIDs.compactMap { labels[$0] })
            let spoken = Set(itemRows.flatMap(\.inner).filter { $0.wholeMatch(of: Self.rowLabel) != nil })
            #expect(spoken.isSubset(of: expected), "labels the state does not draw: \(spoken.subtracting(expected))")
            assertButtonsHaveTitles(elements)
        }
    }

    /// Rail accessibility (improve-timeline D11): "Today", the 08:00 row, the 10:30 row, then "Now" with the time;
    /// gap markers read their text; marks and the runway are not elements.
    @Test func timelineReadsInDrawingOrder() async throws {
        let state = Self.todayState()
        let (window, elements) = try await shownTree(state, name: "rail-order")
        defer { window.close() }

        withOffSpaceKnownIssue(window) {
            let rows = elements.filter { $0.role == "AXRow" && !$0.path.contains("(Sidebar)") }
            let spoken = rows.flatMap(\.inner)
            let labels = Dictionary(uniqueKeysWithValues: state.listRows.map { ($0.id, $0.accessibilityLabel) })
            let items = state.timelineRail.rowIDs.compactMap { labels[$0] }
            #expect(items.count == 2)
            let ordered = spoken.filter { $0.hasPrefix("Today") || items.contains($0) || $0 == "Now" }
            #expect(
                ordered.count == 4 && ordered.first?.hasPrefix("Today") == true
                    && Array(ordered.dropFirst()) == items + ["Now"],
                "read \(spoken); \(summary(elements))")
            let now = elements.first { $0.label == "Now" && $0.role != "AXRow" }
            #expect(
                now?.value == LibraryFormat.time(Self.railNow, calendar: LibraryFixtures.calendar),
                "\(String(describing: now))")
            #expect(spoken.contains("3 hours later"), "read \(spoken)")
            // Each non-header row speaks one element: the item, the gap or the now line. The marks and the runway
            // speak nothing, so the rows speak exactly the two items, the two gaps and the now line.
            let other = rows.filter { !$0.isHeader && !$0.inner.isEmpty }
            #expect(other.allSatisfy { $0.inner.count == 1 }, "rows speak \(other.map(\.inner))")
            #expect(other.count == 5, "rows speak \(other.map(\.inner))")
        }
    }

    /// The Calendar header reads previous, Today, next, the title as a header, then the period control
    /// (improve-timeline D12).
    @Test(arguments: [CalendarGrid.Period.week, .month])
    func calendarHeaderReadsInOrder(_ period: CalendarGrid.Period) async throws {
        let state = LibraryFixtures.state(mode: .calendar, period: period)
        let (window, elements) = try await shownTree(state, name: "calendar-header-\(period)")
        defer { window.close() }
        withOffSpaceKnownIssue(window) {
            let header = try #require(CalendarHeaderNodes(elements, period: period), "\(summary(elements))")
            #expect(header.title.isHeading, "title \(header.title.node.path)")
            #expect(!header.title.node.label.isEmpty)
        }
    }

    /// Buttons stay put (improve-timeline D12): the previous, Today and next buttons keep their place for a short
    /// and a long title, before the title, with the period control the trailing element of the header.
    @Test func calendarButtonsStayPut() async throws {
        let calendar = LibraryFixtures.calendar
        func day(_ month: Int, _ day: Int) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: month, day: day))!
        }
        let cases: [(CalendarGrid.Period, DateInterval)] = [
            (.month, calendar.dateInterval(of: .month, for: day(5, 15))!),
            (.month, calendar.dateInterval(of: .month, for: day(9, 15))!),
            (.week, DateInterval(start: day(11, 30), end: day(12, 7))),
        ]
        var places: [[CGFloat]] = []
        for (index, (period, range)) in cases.enumerated() {
            var state = LibraryFixtures.state(mode: .calendar, period: period)
            // A period with no item shows the filtered-empty state, so each period holds one.
            state.snapshot.dictations.append(
                HaloUI.LibraryItem(
                    id: "stay-\(index)", title: "Dictation", createdAt: range.start.addingTimeInterval(36_000),
                    kind: .dictation, preview: "A dictation in this period.", appName: "Mail",
                    audioMilliseconds: 3_000))
            state.lens.range = range
            let (window, elements) = try await shownTree(state, name: "calendar-stay-\(index)")
            defer { window.close() }
            withOffSpaceKnownIssue(window) {
                let header = try #require(CalendarHeaderNodes(elements, period: period), "\(summary(elements))")
                let buttons = [header.previous, header.today, header.next].compactMap(\.frame)
                let title = try #require(header.title.node.frame)
                let control = try #require(header.control.frame)
                #expect(buttons.count == 3)
                let origin = window.frame.minX
                places.append(buttons.map { $0.minX - origin })
                #expect(buttons.allSatisfy { $0.maxX <= title.minX }, "buttons \(buttons), title \(title)")
                #expect(
                    (buttons + [title]).allSatisfy { $0.maxX < control.maxX }, "control \(control), title \(title)")
            }
        }
        // Places come only from windows read on the active Space; an off-Space read recorded a known issue above.
        guard let first = places.first else { return }
        for place in places {
            #expect(zip(place, first).allSatisfy { abs($0 - $1) <= 0.5 }, "button places \(places)")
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

    private static func isMarker(_ label: String) -> Bool {
        label == "Now" || label.wholeMatch(of: gapLabel) != nil
    }

    /// 13:30 on Friday 4 December 2026 in Los Angeles.
    static let railNow = LibraryFixtures.calendar.date(
        from: DateComponents(year: 2026, month: 12, day: 4, hour: 13, minute: 30))!

    /// Home in the shipping build with dictations at 08:00 and 10:30 today, at 13:30.
    static func todayState() -> LibraryWindowState {
        func dictation(_ id: String, _ hour: Int, _ minute: Int, _ preview: String) -> HaloUI.LibraryItem {
            let at = LibraryFixtures.calendar.date(
                from: DateComponents(year: 2026, month: 12, day: 4, hour: hour, minute: minute))!
            return HaloUI.LibraryItem(
                id: id, title: "Dictation", createdAt: at, kind: .dictation, preview: preview, appName: "Mail",
                audioMilliseconds: 4_000)
        }
        var state = LibraryFixtures.shipped()
        state.snapshot = LibrarySnapshot(dictations: [
            dictation("rail-1", 8, 0, "Book the train to the coast for Saturday morning."),
            dictation("rail-2", 10, 30, "Ask Ana for the final copy of the pricing page."),
        ])
        state.fixedNow = railNow
        return state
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
        var elements = AXTree.read(windowIdentifier: identifier)
        // Under load the window can be missing from the application's children for a moment; read again. A window off
        // the active Space is never listed, so it is not waited for (`withOffSpaceKnownIssue`).
        for _ in 0..<30 where elements.isEmpty && window.isOnActiveSpace {
            try await Task.sleep(for: .milliseconds(300))
            elements = AXTree.read(windowIdentifier: identifier)
        }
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
        guard !elements.isEmpty else { return "0 elements; " + AXTree.applicationSummary() }
        return "\(elements.count) elements: " + elements.prefix(120).map(\.path).joined(separator: "; ")
    }
}

/// AppKit lists only the windows on the active Space in the AX tree. When another app is in full screen on the
/// development Mac, the test window opens on a different Space and the tree is empty; the expectations then record a
/// known issue instead of failing, and run in full whenever the window is on the active Space (fix-test-stability).
@MainActor func withOffSpaceKnownIssue(_ window: NSWindow, _ body: () throws -> Void) {
    let offSpace = !window.isOnActiveSpace
    // `withKnownIssue` records an error thrown by the body itself; it rethrows only from its precondition, which
    // cannot throw here, so anything caught is still recorded rather than lost.
    do {
        try withKnownIssue("the window is not on the active Space", isIntermittent: true) {
            try body()
        } when: {
            offSpace
        }
    } catch {
        Issue.record(error)
    }
}

/// The Calendar header's elements in reading order: previous, Today, next, the title, then the period control.
private struct CalendarHeaderNodes {
    let previous: AXNode
    let today: AXNode
    let next: AXNode
    let title: (node: AXNode, isHeading: Bool)
    let control: AXNode

    /// Nil unless all five are found in this order.
    init?(_ elements: [AXNode], period: CalendarGrid.Period) {
        let unit = period == .week ? "week" : "month"
        guard let previous = elements.firstIndex(where: { $0.role == "AXButton" && $0.label == "Previous \(unit)" }),
            let today = elements[previous...].firstIndex(where: { $0.role == "AXButton" && $0.label == "Today" }),
            let next = elements[today...].firstIndex(where: { $0.role == "AXButton" && $0.label == "Next \(unit)" }),
            let title = elements[next...].dropFirst().firstIndex(where: {
                !$0.label.isEmpty && ($0.role == "AXHeading" || $0.role == "AXStaticText")
            }),
            let control = elements[title...].dropFirst().firstIndex(where: {
                $0.role == "AXRadioGroup" || $0.role == "AXTabGroup" || $0.label == "Period"
            })
        else { return nil }
        self.previous = elements[previous]
        self.today = elements[today]
        self.next = elements[next]
        let node = elements[title]
        self.title = (node, node.role == "AXHeading")
        self.control = elements[control]
    }
}

/// One accessibility element as VoiceOver reaches it, with the labels of the elements inside it.
struct AXNode: Sendable {
    let role: String
    /// AXCloseButton and the like for the window's own buttons.
    let subrole: String
    let label: String
    /// The element's value when it is a string (the now line's time).
    let value: String
    /// The element's frame in screen coordinates (top-left origin), when it has one.
    let frame: CGRect?
    /// Whether the element has the accessibility focus.
    let focused: Bool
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
        let app = AXUIElementCreateApplication(getpid())
        // The app's children: AXWindows of this process did not return when read from another thread.
        let window = children(of: app, attribute: kAXChildrenAttribute).first {
            string($0, kAXIdentifierAttribute) == windowIdentifier
        }
        guard let window else { return [] }
        var nodes: [AXNode] = []
        visit(window, path: "", depth: 0, into: &nodes)
        return nodes
    }

    /// The application's top-level children and windows, for diagnostics when a read finds nothing (a window on
    /// another Space, for one, is left out of the tree).
    static func applicationSummary() -> String {
        let app = AXUIElementCreateApplication(getpid())
        let top = children(of: app, attribute: kAXChildrenAttribute)
        let names = top.prefix(12).map {
            "\(string($0, kAXRoleAttribute) ?? "?")[\(string($0, kAXIdentifierAttribute) ?? "")]"
        }
        let windows = children(of: app, attribute: kAXWindowsAttribute).count
        let own = NSApp.windows.map {
            "visible=\($0.isVisible) ax=\($0.isAccessibilityElement()) "
                + "activeSpace=\($0.isOnActiveSpace) unoccluded=\($0.occlusionState.contains(.visible))"
        }
        let appWindows = (NSApp.accessibilityWindows() ?? []).count
        return "\(top.count) app children \(names); AX windows \(windows); NSApp ax windows \(appWindows); "
            + "active=\(NSApp.isActive) hidden=\(NSApp.isHidden) windows \(own)"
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
        if role == "AXRow" || role == "AXButton" || role == "AXCell" {
            collect(element, labels: &inner, header: &header, depth: 0)
        }
        let subrole = string(element, kAXSubroleAttribute) ?? ""
        nodes.append(
            AXNode(
                role: role, subrole: subrole, label: label, value: string(element, kAXValueAttribute) ?? "",
                frame: frame(element), focused: bool(element, kAXFocusedAttribute), textValues: text.values,
                path: here, isHeader: header,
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

    private static func bool(_ element: AXUIElement, _ attribute: String) -> Bool {
        var value: CFTypeRef?
        AXUIElementSetMessagingTimeout(element, 2)
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return false }
        return (value as? Bool) ?? false
    }

    private static func frame(_ element: AXUIElement) -> CGRect? {
        var position: CFTypeRef?
        var size: CFTypeRef?
        AXUIElementSetMessagingTimeout(element, 2)
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &position) == .success,
            AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &size) == .success,
            let position, let size, CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID()
        else { return nil }
        var origin = CGPoint.zero
        var extent = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &origin),
            AXValueGetValue(size as! AXValue, .cgSize, &extent)
        else { return nil }
        return CGRect(origin: origin, size: extent)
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
