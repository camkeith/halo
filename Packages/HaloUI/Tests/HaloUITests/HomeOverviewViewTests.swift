import AppKit
import HaloCore
import SwiftUI
import Testing

@testable import HaloUI

/// Home's Overview as VoiceOver meets it (add-home-dashboard D3, task 1.10): the parts in their order, each with a
/// heading, every row and button named, and pressing one does its own thing. Hosted for real, the way
/// `ModelCheckRowAccessibilityTests` walks the tree.
@Suite(.serialized) @MainActor struct HomeOverviewViewTests {
    private let calendar = LibraryTestSupport.calendar("America/Los_Angeles")
    private let registry = LibrarySectionRegistry(shipped: [.home, .notes, .meetings, .dictations])
    /// Friday 2026-12-04 at 9:05, inside the morning window, so every part can show.
    private var morning: Date { LibraryTestSupport.local(calendar, 2026, 12, 4, 9, 5) }

    @MainActor private final class Box {
        var state: LibraryWindowState
        var performed: [String] = []
        init(_ state: LibraryWindowState) { self.state = state }
    }

    private struct Element {
        var object: NSObject
        var role: String
        var label: String
        /// What a plain text reads as.
        var value: String
    }

    private func box() -> Box {
        var state = LibraryWindowState(
            registry: registry, snapshot: snapshot(), load: .ready, calendar: calendar, fixedNow: morning)
        state.dictationKeyName = "Right Option"
        state.offersWordCalibration = true
        return Box(state)
    }

    private func dictation(_ id: String, at date: Date) -> HaloUI.LibraryItem {
        HaloUI.LibraryItem(
            id: id, title: "Dictation", createdAt: date, kind: .dictation, preview: "Send the deck \(id)",
            hasCopyText: true, audioMilliseconds: 12_000)
    }

    private func snapshot() -> LibrarySnapshot {
        LibrarySnapshot(dictations: [
            dictation("t1", at: morning.addingTimeInterval(-60)),
            dictation("y1", at: morning.addingTimeInterval(-24 * 3_600)),
        ])
    }

    private func overview(_ box: Box) -> HomeOverviewState {
        let due = (1...6).map { index in
            ActionItemsViewState.Row(
                action: MeetingActionState(
                    line: MeetingSummaryLineState(id: "a\(index)", text: "Task \(index)", anchors: []),
                    status: .open, dueDay: "2026-12-0\(index > 4 ? 4 : index)"),
                meetingID: "m9", meeting: "Weekly planning")
        }
        return box.state.homeOverview(
            liveMeeting: .init(
                id: "m1", title: "Pricing sync", startedAt: morning.addingTimeInterval(-300), isPaused: false),
            actions: due)
    }

    private func walk(_ element: NSObject, depth: Int, into found: inout [Element]) {
        func attribute(_ name: String) -> Any? {
            let selector = NSSelectorFromString(name)
            guard element.responds(to: selector) else { return nil }
            return element.perform(selector)?.takeUnretainedValue()
        }
        found.append(
            Element(
                object: element, role: attribute("accessibilityRole") as? String ?? "",
                label: attribute("accessibilityLabel") as? String ?? "",
                value: attribute("accessibilityValue") as? String ?? ""))
        guard depth < 40 else { return }
        for case let child as NSObject in attribute("accessibilityChildren") as? [Any] ?? [] {
            walk(child, depth: depth + 1, into: &found)
        }
    }

    /// Hosts the page over `box` and hands `body` its accessibility tree in reading order.
    private func withElements(_ box: Box, attention: Bool = true, _ body: ([Element]) throws -> Void) rethrows {
        if attention {
            box.state.attention = [
                .init(
                    id: "microphone", title: "Halo lost microphone access.", detail: nil, status: .problem,
                    actionTitle: "Open Settings")
            ]
        }
        let perform = HomeOverviewActions(
            openMeeting: { box.performed.append("meeting \($0)") },
            openDue: { meeting, _ in box.performed.append("due \(meeting)") },
            setDueStatus: { id, status in box.performed.append("status \(id) \(status == .done ? "done" : "open")") },
            showAllDue: { box.performed.append("all due") },
            fixAttention: { box.performed.append("fix \($0)") },
            hideYesterday: { box.performed.append("hide") })
        let view = HomeOverviewView(
            state: Binding(get: { box.state }, set: { box.state = $0 }), overview: overview(box), perform: perform)
        let size = NSSize(width: 720, height: 1600)
        let hosting = NSHostingView(rootView: view)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        defer { window.close() }
        let app = NSApplication.shared
        app.setValue(true, forKey: "accessibilityEnabled")
        app.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: true))
        defer {
            app.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: false))
            app.setValue(false, forKey: "accessibilityEnabled")
        }
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.layoutSubtreeIfNeeded()
        var found: [Element] = []
        walk(hosting, depth: 0, into: &found)
        try body(found)
    }

    private func press(_ element: Element) {
        _ = element.object.perform(NSSelectorFromString("accessibilityPerformPress"))
    }

    private func dump(_ elements: [Element]) -> String {
        elements.filter { !$0.label.isEmpty || !$0.value.isEmpty }
            .map { "\($0.role): \($0.label) \($0.value)" }.joined(separator: "\n")
    }

    @Test func thePartsAreHeadingsInTheirOrder() throws {
        try withElements(box()) { elements in
            let headings = elements.filter { $0.role == "AXHeading" }.map(\.label)
            // The key and week line reads first, as a heading of its own.
            let titles = ["Hold Right Option", "Now", "Needs attention", "Due", "Since yesterday", "Today so far"]
            let tree = dump(elements)
            try #require(headings.count == titles.count, "\(tree)")
            for (heading, title) in zip(headings, titles) { #expect(heading.hasPrefix(title), "\(heading)") }
        }
    }

    @Test func anEmptyLibraryHasNoHeadingsAndKeepsItsOneAction() throws {
        let box = box()
        box.state.snapshot = .empty
        box.state.offersWordCalibration = false
        let actions = LibraryActions(openDictationSettings: { box.performed.append("dictation settings") })
        let view = HomeOverviewView(
            state: .constant(box.state), overview: box.state.homeOverview(), actions: actions)
        let hosting = NSHostingView(rootView: view)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 800), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        defer { window.close() }
        let app = NSApplication.shared
        app.setValue(true, forKey: "accessibilityEnabled")
        app.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: true))
        defer {
            app.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: false))
            app.setValue(false, forKey: "accessibilityEnabled")
        }
        hosting.layoutSubtreeIfNeeded()
        var found: [Element] = []
        walk(hosting, depth: 0, into: &found)
        // Only the key and week line: no part draws a heading over nothing.
        let headings = found.filter { $0.role == "AXHeading" }.map(\.label)
        #expect(headings.count == 1 && headings[0].hasPrefix("Hold Right Option"), "\(dump(found))")
        // An empty library keeps the empty Home's words and its one action.
        let copy = EmptyStateCopy.section(.home, registry: registry, keyName: "Right Option")
        for text in [copy.title, copy.sentence] {
            let shown = found.contains { $0.label == text || $0.value == text }
            #expect(shown, "\(text) in:\n\(dump(found))")
        }
        #expect(pressed(try control("Dictation Settings…", in: found), box) == ["dictation settings"])
    }

    private func control(
        _ label: String, in elements: [Element], role: NSAccessibility.Role = .button
    ) throws -> Element {
        let matches = elements.filter { $0.role == role.rawValue && $0.label == label }
        let tree = dump(elements)
        try #require(matches.count == 1, "\(label) in:\n\(tree)")
        return matches[0]
    }

    private func button(in elements: [Element], _ matching: (String) -> Bool) throws -> Element {
        let found = elements.first { $0.role == NSAccessibility.Role.button.rawValue && matching($0.label) }
        let tree = dump(elements)
        return try #require(found, "\(tree)")
    }

    private func pressed(_ element: Element, _ box: Box) -> [String] {
        box.performed = []
        press(element)
        return box.performed
    }

    /// Each control is found by the name VoiceOver reads, once, and pressing it does that row's own thing.
    @Test func everyControlIsNamedAndActs() throws {
        let box = box()
        try withElements(box) { elements in
            let fix = try control("Open Settings. Halo lost microphone access.", in: elements)
            #expect(pressed(fix, box) == ["fix microphone"])
            let tick = try control("Done, Task 1", in: elements, role: .checkBox)
            #expect(pressed(tick, box) == ["status a1 done"])
            let due = try control("Task 1, due Tue, Dec 1, Weekly planning", in: elements)
            #expect(pressed(due, box) == ["due m9"])
            #expect(pressed(try control("1 more due", in: elements), box) == ["all due"])
            #expect(pressed(try control(HomeOverviewView.hideTitle, in: elements), box) == ["hide"])
            let live = try button(in: elements) { $0.hasPrefix("Pricing sync, Recording since") }
            #expect(pressed(live, box) == ["meeting m1"])
            press(try button(in: elements) { $0.contains("Send the deck t1") })
            #expect(box.state.path == [.item(.dictation, "t1")])
            box.state.path = []
            press(try control("See everything in Timeline", in: elements))
            #expect(box.state.mode == .timeline)
        }
    }

    /// A range, a tag or a kind left on the Timeline would hide the very items the button counts.
    @Test func seeEverythingShowsTodayWhateverTheTimelineWasNarrowedTo() throws {
        let box = box()
        box.state.modes[.home] = .timeline
        box.state.lens.range = DateInterval(start: morning.addingTimeInterval(-9 * 86_400), duration: 86_400)
        box.state.lens.tagPaths = ["work"]
        box.state.kinds.choose(.kind(.note), in: .home)
        #expect(box.state.timelineRail.rowIDs.isEmpty)
        box.state.modes[.home] = .overview
        try withElements(box) { elements in
            press(try control("See everything in Timeline", in: elements))
        }
        #expect(box.state.mode == .timeline)
        #expect(box.state.timelineRail.rowIDs.contains(LibraryWindowState.rowID(.dictation, "t1")))
    }

    private func index(in elements: [Element], _ matching: (Element) -> Bool) throws -> Int {
        let found = elements.firstIndex(where: matching)
        let tree = dump(elements)
        return try #require(found, "\(tree)")
    }

    /// Reading order: the offer and every part's rows come before the next part's heading.
    @Test func rowsReadUnderTheirOwnHeading() throws {
        try withElements(box()) { elements in
            @MainActor func at(_ label: String) throws -> Int { try index(in: elements) { $0.label == label } }
            @MainActor func heading(_ title: String) throws -> Int {
                try index(in: elements) { $0.role == "AXHeading" && $0.label.hasPrefix(title) }
            }
            let order = [
                try at(TeachWordsOfferRow.dismissTitle), try heading("Now"), try heading("Needs attention"),
                try at("Open Settings. Halo lost microphone access."), try heading("Due"), try at("Done, Task 1"),
                try heading("Since yesterday"), try heading("Today so far"),
            ]
            #expect(order == order.sorted(), "\(order)")
        }
    }
}
