import AppKit
import HaloCore
import HaloUI
import SwiftUI
import Synchronization
import Testing

@testable import Halo

@MainActor @Suite(.serialized) struct CalendarPopoverLiveTests {
    @Test func monthDetailsKeepTheirPopoverThroughRenameAndConfirmedDeletion() async throws {
        let fixture = CalendarSectionHarness(events: [fixture()])
        let section = fixture.section
        let harness = fixture.model
        let model = harness.model
        let key = CalendarModelHarness.key("review")
        section.openMonth(FakeCalendar.date(9))
        try #require(await harness.drawn(["review"]))
        harness.setAccessibility(reduceMotion: true)

        let window = NSWindow(
            contentRect: NSRect(x: 240, y: 240, width: 700, height: 384), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        let anchor = NSView(frame: NSRect(x: 50, y: 90, width: 100, height: 40))
        try #require(window.contentView).addSubview(anchor)
        window.orderFront(nil)
        defer {
            section.popovers.dismissEventImmediately()
            window.close()
        }
        model.selection = .event(key)
        section.popovers.openMonthEvent(
            try #require(model.occurrences[key]), in: model, calendar: section.calendar, at: anchor
        ) {}
        try #require(await eventually { model.openPopover == .event(key) })
        let child = try #require(window.childWindows?.first(where: { $0.isVisible }))
        let body = try #require(child.contentView)
        let projection = CalendarEventPopoverView(model: model, source: .week(key), calendar: section.calendar) {}
        try #require(await eventually { guests(in: model) == ["First guest"] })

        harness.database.update(itemID: "review") { $0.fields.title = "Renamed review" }
        harness.refetch()
        try #require(await eventually { projection.currentEvent?.title == "Renamed review" })
        #expect(window.childWindows?.first(where: \.isVisible) === child)

        let lookupBefore = harness.backend.counters.withLock { $0.identifierReads }
        harness.backend.counters.withLock { $0.omitItemFromNextFetch = "review" }
        harness.refetch()
        try #require(await harness.drawn([]))
        await Task.yield()
        #expect(window.childWindows?.first(where: \.isVisible) === child)
        #expect(projection.currentEvent?.title == "Renamed review")
        #expect(fixture.router.performed.isEmpty)
        try #require(await eventually { harness.backend.counters.withLock { $0.identifierReads } > lookupBefore })

        harness.database.remove(itemID: "review")
        harness.refetch()
        try #require(await eventually { fixture.router.performed == [.forgetRecordIntent(key)] })
        #expect(window.childWindows?.first(where: \.isVisible) === child)
        try #require(await eventually { findButton("Close", in: body)?.keyEquivalent == "\r" })
        #expect(findButton("Open in Calendar", in: body) == nil)
        try #require(findButton("Close", in: body)).performClick(nil)
        #expect(await eventually { !child.isVisible && model.openPopover == nil })
        #expect(model.presentedEventDetail == nil)
    }

    /// D33 with an injected clock: the open popover re-evaluates its state (Join) on the minute ticks without a new
    /// popover, and VoiceOver hears "Starts now" at the start and "Ended" at the end, once each.
    @Test func anOpenPopoverFollowsTheClockAcrossStartAndEnd() async throws {
        let start = FakeCalendar.date(9, 10)
        let link = try #require(URL(string: "https://zoom.us/j/5550100"))
        let fixture = CalendarSectionHarness(events: [
            FakeCalendar.event(
                FakeCalendar.fields("call", title: "Customer call", start: start, minutes: 30, url: link))
        ])
        let section = fixture.section
        let harness = fixture.model
        let model = harness.model
        let key = CalendarModelHarness.key("call")
        fixture.clock.tick(to: start.addingTimeInterval(-12 * 60))
        section.openMonth(FakeCalendar.date(9))
        try #require(await harness.drawn(["call"]))
        harness.setAccessibility(reduceMotion: true)
        var spoken: [String] = []
        section.popovers.announce = { text, _ in spoken.append(text) }

        let window = NSWindow(
            contentRect: NSRect(x: 240, y: 240, width: 700, height: 384), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        let anchor = NSView(frame: NSRect(x: 50, y: 90, width: 100, height: 40))
        try #require(window.contentView).addSubview(anchor)
        window.orderFront(nil)
        defer {
            section.popovers.dismissEventImmediately()
            window.close()
        }
        model.selection = .event(key)
        section.popovers.openMonthEvent(
            try #require(model.occurrences[key]), in: model, calendar: section.calendar, at: anchor
        ) {}
        try #require(await eventually { model.openPopover == .event(key) })
        let child = try #require(window.childWindows?.first(where: { $0.isVisible }))
        let body = try #require(child.contentView)
        func join() -> NSButton? { findButton("Join", in: body) }

        // Twelve minutes before: Join is a plain button. The caption text itself is HaloUI's
        // `PopoverLiveTransition` (its own suite); here the view must re-evaluate it on each tick.
        try #require(await eventually { join() != nil })
        #expect(join()?.keyEquivalent != "\r")

        // Within ten minutes Join becomes the primary action in the same popover.
        fixture.clock.tick(to: start.addingTimeInterval(-6 * 60))
        try #require(await eventually { section.now == start.addingTimeInterval(-6 * 60) })
        try #require(await eventually { join()?.keyEquivalent == "\r" })
        fixture.clock.tick(to: start.addingTimeInterval(-5 * 60))
        try #require(await eventually { section.now == start.addingTimeInterval(-5 * 60) })
        try await Task.sleep(for: .milliseconds(200))
        #expect(spoken.isEmpty, "A minute tick says nothing.")

        // At the start: "Starts now", once; Join stays primary.
        fixture.clock.tick(to: start)
        try #require(await eventually { spoken == ["Starts now"] })
        #expect(join()?.keyEquivalent == "\r")

        // At the end: "Ended", Join leaves, and the same popover stays open.
        fixture.clock.tick(to: start.addingTimeInterval(30 * 60))
        try #require(await eventually { join() == nil })
        #expect(spoken == ["Starts now", "Ended"])
        #expect(window.childWindows?.first(where: \.isVisible) === child)
        #expect(model.openPopover == .event(key))
    }

    /// The system's narrow space before "PM" read as "3:00PM".
    @Test func theMovedLineWritesItsTimeWithAPlainSpace() {
        var calendar = Calendar.current
        calendar.locale = Locale(identifier: "en_US")
        let text = CalendarEventPopoverView.movedText(to: FakeCalendar.date(17, 15), calendar: calendar)
        #expect(text.hasPrefix("Moved to ") && text.hasSuffix(", 3:00 PM."), "\(text)")
        #expect(!text.contains("\u{202F}"))
    }

    @Test(arguments: [9, 10, 17, 31]) func movedEventKeepsItsNativeChildAtTheNewWeekBlock(day: Int) async throws {
        try await checkMovedEvent(day: day, repeating: false)
    }

    @Test func movedSeriesKeepsItsNativeChildAtTheResolvedOccurrence() async throws {
        try await checkMovedEvent(day: 9, repeating: true)
    }

    private func checkMovedEvent(day: Int, repeating: Bool) async throws {
        _ = NSApplication.shared
        var initial = fixture(repeating: repeating)
        if repeating {
            // Make the open occurrence different from the first in the series.
            initial.fields.start = FakeCalendar.date(2, 10)
            initial.fields.end = FakeCalendar.date(2, 11)
            initial.fields.occurrenceDate = initial.fields.start
        }
        let events = repeating ? [initial, fixture(repeating: true)] : [initial]
        let fixture = CalendarSectionHarness(
            events: events,
            configure: {
                $0.firstWeekday = 2
                $0.hourHeight = 64
            })
        let section = fixture.section
        let harness = fixture.model
        try #require(await harness.drawn(["review"]))
        let model = harness.model
        let key = eventKey(at: FakeCalendar.date(9, 10), repeating: repeating)
        harness.setAccessibility(reduceMotion: true)
        let popovers = section.popovers
        let host = NSHostingView(rootView: CalendarSectionView(section: section))
        let screen = try #require(NSScreen.main).visibleFrame
        let window = NSWindow(
            contentRect: NSRect(x: screen.midX - 448, y: screen.midY - 310, width: 896, height: 540),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let root = try #require(window.contentView)
        host.sizingOptions = []
        host.frame = root.bounds
        host.autoresizingMask = [.width, .height]
        root.addSubview(host)
        window.orderFront(nil)
        section.setWindowVisible(true)
        defer {
            popovers.dismissEventImmediately()
            window.close()
        }
        try #require(await eventually { findStrip(in: host)?.contentSize.width ?? 0 > 800 })
        harness.setAccessibility(reduceMotion: true, increaseContrast: true)
        let laidOut = await eventually {
            host.layoutSubtreeIfNeeded()
            return findStrip(in: host)?.documentView?.bounds.width ?? 0 > 800
        }
        try #require(laidOut, "The Week hours document must fill the viewport before measuring the blocks.")
        let strip = try #require(findStrip(in: host))
        let document = try #require(strip.documentView)
        strip.contentView.scroll(to: NSPoint(x: 0, y: 8 * 64))
        strip.reflectScrolledClipView(strip.contentView)
        let y = strip.contentView.bounds.minY
        let x = TimeGutterView.width + strip.configuration.columnWidth * 2.5
        let point = gridPoint(x: x, hour: 10.5, in: document)
        let block = try #require(blockAnchor(for: key, in: document, at: point))
        model.selection = .event(key)
        popovers.openWeekEvent(try #require(model.occurrences[key]), in: model, calendar: section.calendar, at: block)
        try #require(await eventually { model.openPopover == .event(key) })
        let child = try #require(window.childWindows?.first(where: { $0.isVisible }))
        try #require(await eventually { guests(in: model) == ["First guest"] })
        // The late detail may change the height once; the frame to compare with is the settled one.
        let original = try await settledFrame(of: child)

        let gate = DetailGate()
        var released = false
        defer { if !released { gate.release.signal() } }
        let start = FakeCalendar.date(day, 11)
        let database = harness.database
        let end = FakeCalendar.date(day, 12)
        let guest = FakeCalendar.person("New guest", email: "new@example.com")
        harness.backend.counters.withLock {
            // Publish the edit on the same serial queue that takes and holds the next snapshot.
            // A pending detail read cannot see new invitees before the snapshot is held.
            $0.beforeNextEventSnapshot = {
                database.update(itemID: "review") {
                    if repeating {
                        $0.fields.start = $0.fields.start.addingTimeInterval(3600)
                        $0.fields.end = $0.fields.end.addingTimeInterval(3600)
                        $0.fields.occurrenceDate = $0.fields.start
                    } else {
                        $0.fields.start = start
                        $0.fields.end = end
                    }
                    $0.participants.attendees = [guest]
                }
            }
            $0.afterNextEventSnapshot = { gate.hold() }
        }
        harness.refetch()
        try #require(await eventually { gate.entered.withLock { $0 } })
        #expect(child.isVisible && child.frame == original)
        #expect(guests(in: model) == ["First guest"])
        gate.release.signal()
        released = true

        if day >= 17 {
            let originalPeriod = model.period
            let button = try #require(await goThereButton(in: child), "A move offscreen needs a Go There action.")
            #expect(child.isVisible && child.frame.minX == original.minX && child.frame.width == original.width)
            #expect(model.period == originalPeriod)
            #expect(strip.contentView.bounds.minY == y)
            #expect(button.keyEquivalent == "\r")
            button.performClick(nil)
            try #require(await eventually { section.visibleDays.contains(section.calendar.startOfDay(for: start)) })
        }

        let resolvedKey = eventKey(at: start, repeating: repeating)
        try #require(await eventually { model.occurrences[resolvedKey]?.start == start })
        if repeating {
            #expect(model.occurrences[key] == nil)
            try #require(await eventually { model.openPopover == .event(resolvedKey) })
        }
        let followed = await eventually {
            host.layoutSubtreeIfNeeded()
            let column = section.visibleDays.firstIndex { section.calendar.isDate($0, inSameDayAs: start) }
            guard let column else { return false }
            let newX = TimeGutterView.width + (CGFloat(column) + 0.5) * strip.configuration.columnWidth
            let newPoint = gridPoint(x: newX, hour: 11.5, in: document)
            guard let newBlock = blockAnchor(for: resolvedKey, in: document, at: newPoint) else { return false }
            let frame = window.convertToScreen(newBlock.convert(newBlock.bounds, to: nil))
            // The arrow can be on either side, depending on the screen edge.
            let gap = min(abs(child.frame.minX - frame.maxX), abs(child.frame.maxX - frame.minX))
            return window.childWindows?.first(where: \.isVisible) === child
                && child.frame != original && gap < 35
        }
        #expect(followed, "Native child frame: \(original) to \(child.frame); visible: \(child.isVisible)")
        #expect(model.openPopover == .event(resolvedKey))
        #expect(model.selection == .event(resolvedKey))
        #expect(model.weekPopoverEvent(for: resolvedKey, in: .current)?.start == start)
        #expect(await eventually { guests(in: model) == ["New guest"] })
        #expect(model.presentedEventDetail?.key == resolvedKey)
        #expect(fixture.router.performed.isEmpty)
        if day < 17 { #expect(strip.contentView.bounds.minY == y) }
        #expect(child.contentView.flatMap { findButton("Go There", in: $0) } == nil)

        if repeating {
            database.remove(itemID: "review")
            harness.refetch()
            try #require(await eventually { fixture.router.performed == [.forgetRecordIntent(resolvedKey)] })
            #expect(window.childWindows?.first(where: \.isVisible) === child)
            let body = try #require(child.contentView)
            try #require(await eventually { findButton("Close", in: body)?.keyEquivalent == "\r" })
            try #require(findButton("Close", in: body)).performClick(nil)
            #expect(await eventually { model.openPopover == nil && !child.isVisible })
            #expect(model.presentedEventDetail == nil)
        }
    }

    @Test(arguments: [true, false])
    func aWeekPopoverFollowsOnlyAUniqueResyncedOccurrence(repeating: Bool) async throws {
        _ = NSApplication.shared
        let start = FakeCalendar.date(9, 10)
        let oldKey = eventKey(at: start, repeating: repeating)
        let newKey = OccurrenceKey(itemID: "resynced", instance: oldKey.instance)
        let fixture = CalendarSectionHarness(
            events: [fixture(repeating: repeating)],
            configure: {
                $0.firstWeekday = 2
                $0.hourHeight = 64
            })
        let section = fixture.section
        let harness = fixture.model
        let model = harness.model
        fixture.clock.now = FakeCalendar.date(9, 9)
        try #require(await harness.drawn(["review"]))
        harness.setAccessibility(reduceMotion: true)
        let host = NSHostingView(rootView: CalendarSectionView(section: section))
        let screen = try #require(NSScreen.main).visibleFrame
        let window = NSWindow(
            contentRect: NSRect(x: screen.midX - 448, y: screen.midY - 310, width: 896, height: 540),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let root = try #require(window.contentView)
        host.sizingOptions = []
        host.frame = root.bounds
        host.autoresizingMask = [.width, .height]
        root.addSubview(host)
        window.orderFront(nil)
        section.setWindowVisible(true)
        defer {
            section.popovers.dismissEventImmediately()
            window.close()
        }
        try #require(await eventually { findStrip(in: host)?.contentSize.width ?? 0 > 800 })
        harness.setAccessibility(reduceMotion: true, increaseContrast: true)
        try #require(
            await eventually {
                host.layoutSubtreeIfNeeded()
                return findStrip(in: host)?.documentView?.bounds.width ?? 0 > 800
            })
        let strip = try #require(findStrip(in: host))
        let document = try #require(strip.documentView)
        strip.contentView.scroll(to: NSPoint(x: 0, y: 8 * 64))
        strip.reflectScrolledClipView(strip.contentView)
        let x = TimeGutterView.width + strip.configuration.columnWidth * 2.5
        let anchor = try #require(blockAnchor(for: oldKey, in: document, at: gridPoint(x: x, hour: 10.5, in: document)))
        model.selection = .event(oldKey)
        section.popovers.openWeekEvent(
            try #require(model.occurrences[oldKey]), in: model, calendar: section.calendar, at: anchor)
        let child = try #require(window.childWindows?.first(where: { $0.isVisible }))
        let body = try #require(child.contentView)
        let projection = CalendarEventPopoverView(model: model, source: .week(oldKey), calendar: section.calendar) {}
        try #require(await eventually { guests(in: model) == ["First guest"] })

        let link = try #require(URL(string: "https://zoom.us/j/1234"))
        harness.database.update(itemID: "review") {
            $0.fields.itemID = "resynced"
            $0.fields.title = "Resynced review"
            $0.fields.url = link
            $0.participants.attendees = [FakeCalendar.person("New guest", email: "new@example.com")]
        }
        harness.database.add(
            FakeCalendar.event(
                FakeCalendar.fields("duplicate", start: start, repeats: repeating, externalID: "ext-review")),
            FakeCalendar.event(
                FakeCalendar.fields(
                    "other-date", start: FakeCalendar.date(10, 10), repeats: repeating, externalID: "ext-review")))
        let lookups = { harness.backend.counters.withLock { $0.fetches.filter { $0.calendarIDs == nil }.count } }
        let before = lookups()
        harness.refetch()
        try #require(await eventually { model.occurrences[oldKey] == nil && lookups() > before })
        await model.service.store.storeDidChange()
        await Task.yield()
        #expect(model.openPopover == .event(oldKey))
        #expect(projection.currentEvent?.title == "Original review")
        #expect(model.deletedWeekEvent == nil)
        #expect(fixture.router.performed.isEmpty)
        #expect(window.childWindows?.first(where: \.isVisible) === child)

        harness.database.remove(itemID: "duplicate")
        harness.refetch()
        try #require(await eventually { model.openPopover == .event(newKey) }, "Follow the uniquely resolved key.")
        #expect(model.selection == .event(newKey))
        #expect(projection.currentEvent?.title == "Resynced review")
        #expect(window.childWindows?.first(where: \.isVisible) === child)
        try #require(
            await eventually { guests(in: model) == ["New guest"] },
            """
            open \(String(describing: model.openPopover)); detail \(String(describing: model.presentedEventDetail?.key)); \
            guests \(String(describing: guests(in: model))); reading \(model.isReadingEventDetail); \
            drawn \(model.occurrences[newKey] != nil); moved \(String(describing: model.resolvedWeekMove?.key))
            """)
        #expect(model.presentedEventDetail?.key == newKey)
        try #require(await eventually { findButton("Copy Link", in: body) != nil })
        try #require(findButton("Copy Link", in: body)).performClick(nil)
        #expect(await eventually { fixture.router.performed == [.copyLink(link)] })
    }

    /// A redraw that replaces an open event's block view (an overlap cluster that splits into blocks) hands the
    /// popover to the new view, whether the new view mounts before or after the old one leaves. Without the handoff,
    /// the old view's departure closed the popover, depending on SwiftUI's order of appear and disappear actions.
    @Test(arguments: [true, false])
    func aRedrawnBlockKeepsItsOpenWeekPopover(replacementFirst: Bool) async throws {
        let fixture = CalendarSectionHarness(events: [fixture()])
        let section = fixture.section
        let harness = fixture.model
        let model = harness.model
        let key = CalendarModelHarness.key("review")
        try #require(await harness.drawn(["review"]))
        harness.setAccessibility(reduceMotion: true)
        let window = NSWindow(
            contentRect: NSRect(x: 240, y: 240, width: 700, height: 384), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        let root = try #require(window.contentView)
        let oldView = NSView(frame: NSRect(x: 50, y: 90, width: 100, height: 40))
        let newView = NSView(frame: NSRect(x: 160, y: 90, width: 100, height: 40))
        root.addSubview(oldView)
        window.orderFront(nil)
        defer {
            section.popovers.dismissEventImmediately()
            window.close()
        }
        let popovers = section.popovers
        let old = CalendarAnchor()
        old.view = oldView
        let replacement = CalendarAnchor()
        replacement.view = newView
        popovers.registerWeekAnchor(old, for: key)
        model.selection = .event(key)
        popovers.openWeekEvent(try #require(model.occurrences[key]), in: model, calendar: section.calendar, at: oldView)
        try #require(await eventually { model.openPopover == .event(key) })
        let child = try #require(window.childWindows?.first(where: { $0.isVisible }))

        // The order CalendarTimedEventInteraction's onAppear and onDisappear run in, either way round.
        if replacementFirst {
            root.addSubview(newView)
            popovers.registerWeekAnchor(replacement, for: key)
            popovers.unregisterWeekAnchor(old, for: key)
            oldView.removeFromSuperview()
            popovers.dismissWeekEvent(key, at: oldView, in: model)
        } else {
            popovers.unregisterWeekAnchor(old, for: key)
            oldView.removeFromSuperview()
            popovers.dismissWeekEvent(key, at: oldView, in: model)
            root.addSubview(newView)
            popovers.registerWeekAnchor(replacement, for: key)
        }
        for _ in 0..<20 { await Task.yield() }
        #expect(model.openPopover == .event(key))
        #expect(window.childWindows?.first(where: \.isVisible) === child)

        // With no replacement, the departing block still closes its popover.
        popovers.unregisterWeekAnchor(replacement, for: key)
        newView.removeFromSuperview()
        popovers.dismissWeekEvent(key, at: newView, in: model)
        #expect(await eventually { model.openPopover == nil && !child.isVisible })
    }

    @Test func weekPopoverFollowsLayoutAndVerticalScrollButClosesAtHorizontalStart() async throws {
        _ = NSApplication.shared
        let holidayIDs = (0..<5).map { "holiday\($0)" }
        let allDay = holidayIDs.map { id in
            FakeCalendar.event(
                FakeCalendar.fields(id, start: FakeCalendar.date(9), end: FakeCalendar.date(10), allDay: true))
        }
        let fixture = CalendarSectionHarness(
            events: [fixture()] + allDay,
            configure: {
                $0.firstWeekday = 2
                $0.hourHeight = 64
            })
        let section = fixture.section
        let harness = fixture.model
        try #require(await harness.drawn(Set(["review"] + holidayIDs)))
        let model = harness.model
        let key = CalendarModelHarness.key("review")
        let event = try #require(model.occurrences[key])
        let popovers = section.popovers
        let host = NSHostingView(rootView: CalendarSectionView(section: section))
        let screen = try #require(NSScreen.main).visibleFrame
        let window = NSWindow(
            contentRect: NSRect(x: screen.midX - 448, y: screen.midY - 310, width: 896, height: 540),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let root = try #require(window.contentView)
        host.sizingOptions = []
        host.frame = root.bounds
        host.autoresizingMask = [.width, .height]
        root.addSubview(host)
        window.orderFront(nil)
        section.setWindowVisible(true)
        defer {
            popovers.dismissEventImmediately()
            window.close()
        }
        try #require(await eventually { findStrip(in: host)?.contentSize.width ?? 0 > 800 })
        harness.setAccessibility(reduceMotion: true, increaseContrast: true)
        try #require(
            await eventually {
                host.layoutSubtreeIfNeeded()
                return findStrip(in: host)?.documentView?.bounds.width ?? 0 > 800
            })
        let strip = try #require(findStrip(in: host))
        let document = try #require(strip.documentView)
        let clip = strip.contentView
        func scroll(to y: CGFloat) {
            clip.scroll(to: NSPoint(x: 0, y: y))
            strip.reflectScrolledClipView(clip)
        }
        scroll(to: 8 * 64)
        let x = TimeGutterView.width + strip.configuration.columnWidth * 2.5
        let block = try #require(blockAnchor(for: key, in: document, at: gridPoint(x: x, hour: 10.5, in: document)))
        let originalAnchor = block.convert(block.bounds, to: root)
        model.selection = .event(key)
        popovers.openWeekEvent(event, in: model, calendar: section.calendar, at: block)
        let child = try #require(window.childWindows?.first(where: { $0.isVisible }))
        let positioning = try #require(root.subviews.first { $0 !== host && $0.frame == originalAnchor })
        try #require(await eventually { guests(in: model) == ["First guest"] })

        func checkLayoutChange(_ label: String, change: () -> Void) async {
            let before = positioning.frame
            let childBefore = child.frame
            change()
            let followed = await eventually {
                host.layoutSubtreeIfNeeded()
                let frame = block.convert(block.bounds, to: root)
                let screenFrame = window.convertToScreen(root.convert(frame, to: nil))
                let gap = min(abs(child.frame.minX - screenFrame.maxX), abs(child.frame.maxX - screenFrame.minX))
                return frame != before && positioning.frame == frame && child.frame != childBefore && gap < 35
            }
            let blockFrame = block.convert(block.bounds, to: root)
            #expect(
                followed,
                """
                The native child must follow unchanged event geometry after \(label).
                Block: \(before) to \(blockFrame). Anchor: \(positioning.frame). Child: \(childBefore) to \(child.frame).
                """)
            #expect(window.childWindows?.first(where: \.isVisible) === child)
            #expect(model.occurrences[key] == event)
            #expect(model.openPopover == .event(key))
        }

        await checkLayoutChange("expanding the all-day strip") { model.allDayExpanded = true }
        await checkLayoutChange("collapsing the all-day strip") { model.allDayExpanded = false }
        await checkLayoutChange("resizing the window") { window.setContentSize(NSSize(width: 960, height: 540)) }
        let originalChild = child.frame

        scroll(to: 8 * 64 + 32)
        let followed = await eventually {
            positioning.frame == block.convert(block.bounds, to: root) && child.frame != originalChild
        }
        #expect(followed, "The native child must follow an unchanged event during vertical scrolling.")

        scroll(to: 10 * 64 + 32)
        let clipped = block.convert(block.bounds, to: root).intersection(clip.convert(clip.bounds, to: root))
        try #require(abs(clipped.height - 32) < 0.5)
        #expect(await eventually { positioning.frame == clipped })

        scroll(to: 11 * 64 + 24)
        let viewport = clip.convert(clip.bounds, to: root)
        let clamped = NSRect(x: clipped.minX, y: viewport.maxY - 8, width: clipped.width, height: 8)
        #expect(await eventually { positioning.frame == clamped })
        #expect(window.childWindows?.first(where: \.isVisible) === child)
        #expect(model.openPopover == .event(key))
        #expect(model.selection == .event(key))
        #expect(model.occurrences[key] == event)
        #expect(guests(in: model) == ["First guest"])

        let period = model.period
        #expect(!strip.isMoving)
        let distance = strip.configuration.columnWidth / 4
        #expect(strip.handle(DayStripScrollSample(dx: -distance, dy: 0, phase: .began)) == .move(distance))
        #expect(model.openPopover == nil)
        #expect(await eventually { !child.isVisible })
        #expect(strip.isUserMoving && strip.settleTarget == nil)
        #expect(model.period == period)
        strip.handle(DayStripScrollSample(dx: 0, dy: 0, phase: .cancelled))
    }

    private func gridPoint(x: CGFloat, hour: CGFloat, in document: NSView) -> NSPoint {
        let y = hour * 64
        return document.convert(NSPoint(x: x, y: document.isFlipped ? y : document.bounds.height - y), to: nil)
    }

    private func goThereButton(in child: NSWindow) async -> NSButton? {
        guard let content = child.contentView else { return nil }
        _ = await eventually {
            content.layoutSubtreeIfNeeded()
            return findButton("Go There", in: content) != nil
        }
        return findButton("Go There", in: content)
    }

    private func findButton(_ title: String, in view: NSView) -> NSButton? {
        if let button = view as? NSButton, button.title == title { return button }
        return view.subviews.lazy.compactMap { findButton(title, in: $0) }.first
    }

    private func findStrip(in view: NSView) -> DayStripScrollView? {
        if let strip = view as? DayStripScrollView { return strip }
        return view.subviews.lazy.compactMap { findStrip(in: $0) }.first
    }

    private func blockAnchor(for key: OccurrenceKey, in view: NSView, at point: NSPoint) -> NSView? {
        if view is CalendarContextMenuAnchor.ContextView,
            view.identifier?.rawValue == "calendar-event-context-\(key.itemID)", !view.isHiddenOrHasHiddenAncestor,
            view.bounds.intersection(view.visibleRect).contains(view.convert(point, from: nil))
        {
            return view
        }
        return view.subviews.lazy.compactMap { blockAnchor(for: key, in: $0, at: point) }.first
    }

    @Test(arguments: [true, false])
    func syncReplacesVisibleDetailsAndRevocationKeepsThePopoverWithoutPrivateRows(notify: Bool) async throws {
        let harness = CalendarModelHarness(events: [fixture()])
        try #require(await harness.drawn(["review"]))
        let model = harness.model
        let key = CalendarModelHarness.key("review")
        let event = try #require(model.occurrences[key])
        let window = NSWindow(
            contentRect: NSRect(x: 240, y: 240, width: 320, height: 300), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        let anchor = NSView(frame: NSRect(x: 50, y: 90, width: 100, height: 40))
        try #require(window.contentView).addSubview(anchor)
        window.orderFront(nil)
        let coordinator = CalendarPopoverCoordinator(router: CalendarFixtureRouter())
        defer {
            coordinator.dismissEvent(at: anchor)
            window.close()
        }
        try #require(await eventually { window.isVisible })
        harness.setAccessibility(reduceMotion: true)
        model.selection = .event(key)
        coordinator.openWeekEvent(event, in: model, calendar: .current, at: anchor)
        let child = try #require(window.childWindows?.first(where: { $0.isVisible }))
        let body = try #require(child.contentView)
        let content = CalendarEventPopoverView(model: model, source: .week(key), calendar: .current, close: {})
        #expect(content.currentEvent?.title == "Original review")
        try #require(await eventually { guests(in: model) == ["First guest"] })
        try #require(await eventually { findButton("Open in Calendar", in: body) != nil })

        let gate = DetailGate()
        var released = false
        defer { if !released { gate.release.signal() } }
        harness.backend.counters.withLock { $0.afterNextParticipantSnapshot = { gate.hold() } }
        harness.database.update(itemID: "review") {
            $0.fields.title = "Renamed review"
            $0.participants.attendees = [FakeCalendar.person("Second guest", email: "second@example.com")]
        }
        harness.backend.postChange()
        let began = await eventually { gate.entered.withLock { $0 } }
        try #require(began, "A same-key sync must re-read the visible details.")
        #expect(content.currentEvent?.title == "Renamed review")
        #expect(guests(in: model) == ["First guest"], "Keep the old detail while a refresh is pending.")
        if !notify { harness.database.setAuthorization(.denied) }
        gate.release.signal()
        released = true

        if notify {
            try #require(await eventually { guests(in: model) == ["Second guest"] })
            #expect(child.isVisible)
            harness.database.setAuthorization(.denied)
            harness.backend.postChange()
        }
        #expect(await eventually { model.service.access == .denied && model.occurrences.isEmpty })
        #expect(model.service.cache.occurrences(in: model.period.interval).isEmpty)
        anchor.removeFromSuperview()
        #expect(model.presentedEventDetail == nil)
        #expect(content.currentEvent == nil)
        #expect(model.openPopover == .event(key))
        #expect(window.childWindows?.first(where: \.isVisible) === child)
        #expect(await eventually { findButton("Open in Calendar", in: body) == nil })
    }

    @Test(arguments: [true, false], [CalendarAccessState.denied, .writeOnly])
    func accessLossOffersSettingsOnlyWithAHandler(hasHandler: Bool, access: CalendarAccessState) async throws {
        let harness = CalendarModelHarness(events: [fixture()])
        try #require(await harness.drawn(["review"]))
        let model = harness.model
        let key = CalendarModelHarness.key("review")
        let workspace = FakeCalendarWorkspace()
        let defaults = try #require(UserDefaults(suiteName: "CalendarPopoverLiveTests.\(UUID())"))
        let library = LibraryWindowModel(store: nil, defaults: defaults)
        let router = CalendarDefaultRouter(workspace: workspace, library: library)
        let coordinator = CalendarPopoverCoordinator(router: hasHandler ? router : nil)
        let window = NSWindow(
            contentRect: NSRect(x: 240, y: 240, width: 320, height: 300), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        let anchor = NSView(frame: NSRect(x: 50, y: 90, width: 100, height: 40))
        try #require(window.contentView).addSubview(anchor)
        window.orderFront(nil)
        defer {
            coordinator.dismissEventImmediately()
            window.close()
        }
        harness.setAccessibility(reduceMotion: true)
        coordinator.openWeekEvent(try #require(model.occurrences[key]), in: model, calendar: .current, at: anchor)
        let child = try #require(window.childWindows?.first(where: { $0.isVisible }))
        let body = try #require(child.contentView)
        let projection = CalendarEventPopoverView(model: model, source: .week(key), calendar: .current, close: {})
        try #require(await eventually { guests(in: model) == ["First guest"] })
        #expect(projection.currentEvent?.title == "Original review")
        #expect(findButton("Open System Settings", in: body) == nil)

        harness.database.setAuthorization(access)
        harness.database.state.withLock { $0.grant = access }
        await harness.service.checkAccess()
        try #require(await eventually { model.occurrences.isEmpty && model.presentedEventDetail == nil })
        anchor.removeFromSuperview()
        #expect(projection.currentEvent == nil)
        #expect(window.childWindows?.first(where: \.isVisible) === child)
        try #require(
            await eventually {
                body.layoutSubtreeIfNeeded()
                return findButton("Close", in: body) != nil
            })
        #expect(harness.backend.counters.withLock { $0.accessRequests } == 0)
        if hasHandler {
            try #require(
                await eventually {
                    body.layoutSubtreeIfNeeded()
                    return findButton("Open System Settings", in: body) != nil
                }, "The retained child needs a Calendars recovery action.")
            let settings = try #require(findButton("Open System Settings", in: body))
            #expect(settings.keyEquivalent == "\r")
            #expect(settings.toolTip == "Opens Privacy & Security › Calendars")
            settings.performClick(nil)
            try #require(await eventually { !workspace.opened.isEmpty })
            #expect(
                workspace.opened.map(\.absoluteString) == [
                    "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars"
                ])
        } else {
            #expect(findButton("Open System Settings", in: body) == nil)
            #expect(workspace.opened.isEmpty)
        }
        #expect(harness.backend.counters.withLock { $0.accessRequests } == (hasHandler && access == .writeOnly ? 1 : 0))
        #expect(findButton("Open in Calendar", in: body) == nil)
        #expect(window.childWindows?.first(where: \.isVisible) === child)
        let close = try #require(findButton("Close", in: body))
        #expect(close.keyEquivalent == (hasHandler ? "" : "\r"))
        close.performClick(nil)
        #expect(await eventually { !child.isVisible && model.openPopover == nil })
    }

    @Test func onlyConfirmedDeletionChangesTheNativePopoverAndForgetsTheExactIntent() async throws {
        let harness = CalendarModelHarness(events: [fixture()])
        try #require(await harness.drawn(["review"]))
        let model = harness.model
        let key = CalendarModelHarness.key("review")
        let other = CalendarModelHarness.key("other")
        let router = CalendarFixtureRouter(armed: [key, other])
        let coordinator = CalendarPopoverCoordinator(router: router)
        let window = NSWindow(
            contentRect: NSRect(x: 240, y: 240, width: 320, height: 300), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        let anchor = NSView(frame: NSRect(x: 50, y: 90, width: 100, height: 40))
        try #require(window.contentView).addSubview(anchor)
        window.orderFront(nil)
        defer {
            coordinator.dismissEventImmediately()
            window.close()
        }
        harness.setAccessibility(reduceMotion: true)
        coordinator.openWeekEvent(try #require(model.occurrences[key]), in: model, calendar: .current, at: anchor)
        let child = try #require(window.childWindows?.first(where: { $0.isVisible }))
        let body = try #require(child.contentView)
        let projection = CalendarEventPopoverView(model: model, source: .week(key), calendar: .current, close: {})
        try #require(await eventually { guests(in: model) == ["First guest"] })
        let original = try await settledFrame(of: child)
        try #require(await eventually { findButton("Open in Calendar", in: body) != nil })

        let lookupBefore = harness.backend.counters.withLock { $0.identifierReads }
        harness.backend.counters.withLock { $0.omitItemFromNextFetch = "review" }
        harness.refetch()
        try #require(await harness.drawn([]))
        try #require(await eventually { harness.backend.counters.withLock { $0.identifierReads } > lookupBefore })
        #expect(router.performed.isEmpty)
        #expect(router.armed == [key, other])
        #expect(window.childWindows?.first(where: \.isVisible) === child)
        #expect(child.frame == original)
        #expect(projection.currentEvent?.title == "Original review")

        harness.database.remove(itemID: "review")
        harness.refetch()
        #expect(await eventually { router.performed == [.forgetRecordIntent(key)] })
        #expect(harness.backend.counters.withLock { $0.refreshReads } == 1)
        #expect(router.armed == [other])
        #expect(projection.currentEvent?.title == "Original review")
        #expect(guests(in: model) == ["First guest"])
        anchor.removeFromSuperview()
        #expect(window.childWindows?.first(where: \.isVisible) === child)
        #expect(child.frame.minX == original.minX && child.frame.width == original.width)
        let closeReady = await eventually {
            body.layoutSubtreeIfNeeded()
            return findButton("Close", in: body)?.keyEquivalent == "\r"
        }
        try #require(closeReady)
        #expect(findButton("Open in Calendar", in: body) == nil)

        let generation = model.service.cache.latestGeneration
        harness.refetch()
        try #require(await eventually { model.service.cache.latestGeneration != generation })
        let closeButton = try #require(findButton("Close", in: body))
        closeButton.performClick(nil)
        #expect(model.openPopover == nil)
        #expect(model.presentedEventDetail == nil)
        #expect(router.performed == [.forgetRecordIntent(key)])
    }

    @Test func authorizationLostDuringResolveAlsoEvictsOtherEvents() async throws {
        let neighbor = FakeCalendar.event(FakeCalendar.fields("neighbor", start: FakeCalendar.date(10, 10)))
        let harness = CalendarModelHarness(events: [fixture(), neighbor])
        try #require(await harness.drawn(["review", "neighbor"]))
        let model = harness.model
        let key = CalendarModelHarness.key("review")
        model.openPopover = .event(key)
        try #require(await eventually { guests(in: model) == ["First guest"] })

        let database = harness.database
        harness.backend.counters.withLock {
            $0.omitItemFromNextFetch = "review"
            $0.afterNextIdentifierSnapshot = { database.setAuthorization(.writeOnly) }
        }
        harness.refetch()

        try #require(await eventually { model.service.access == .writeOnly })
        #expect(model.service.cache.occurrences.isEmpty)
        #expect(model.occurrences.isEmpty)
        #expect(model.presentedEventDetail == nil)
        #expect(model.openPopover == .event(key))
    }

    @Test func closingDuringAReadCannotRepublishInvitees() async throws {
        let harness = CalendarModelHarness(events: [fixture()])
        try #require(await harness.drawn(["review"]))
        let model = harness.model
        let gate = DetailGate()
        var released = false
        defer { if !released { gate.release.signal() } }
        harness.backend.counters.withLock { $0.afterNextParticipantSnapshot = { gate.hold() } }
        model.openPopover = .event(CalendarModelHarness.key("review"))
        try #require(await eventually { gate.entered.withLock { $0 } })
        model.openPopover = nil
        gate.release.signal()
        released = true
        await model.service.store.storeDidChange()
        await Task.yield()
        #expect(model.presentedEventDetail == nil)
    }

    @Test func authorizationLostDuringTheReadDiscardsTheSnapshot() async throws {
        let harness = CalendarModelHarness(events: [fixture()])
        try #require(await harness.drawn(["review"]))
        let event = try #require(harness.model.occurrences[CalendarModelHarness.key("review")])
        let gate = DetailGate()
        var released = false
        defer { if !released { gate.release.signal() } }
        harness.backend.counters.withLock { $0.afterNextParticipantSnapshot = { gate.hold() } }
        let read = Task { try await harness.service.store.detail(for: event) }
        try #require(await eventually { gate.entered.withLock { $0 } })
        harness.database.setAuthorization(.denied)
        gate.release.signal()
        released = true
        await #expect(throws: CalendarReadNotAuthorized.self) { try await read.value }
    }

    /// The popover's frame once it has held still for 200 ms.
    private func settledFrame(of child: NSWindow) async throws -> NSRect {
        var last = child.frame
        let deadline = ContinuousClock.now + waitLimit(.seconds(4))
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(200))
            if child.frame == last { return last }
            last = child.frame
        }
        return last
    }

    private func eventKey(at date: Date, repeating: Bool) -> OccurrenceKey {
        OccurrenceKey(itemID: "review", instance: repeating ? .occurrence(date) : .single)
    }

    private func fixture(repeating: Bool = false) -> FakeCalendarDatabase.Event {
        FakeCalendar.event(
            FakeCalendar.fields(
                "review", title: "Original review", start: FakeCalendar.date(9, 10), repeats: repeating,
                hasAttendees: true),
            participants: .init(
                organizer: nil, attendees: [FakeCalendar.person("First guest", email: "first@example.com")]))
    }

    private func guests(in model: CalendarModel) -> [String]? {
        model.presentedEventDetail?.invitees.map(\.displayName)
    }

    private final class DetailGate: Sendable {
        let entered = Mutex(false)
        let release = DispatchSemaphore(value: 0)

        func hold() {
            entered.withLock { $0 = true }
            _ = release.wait(timeout: .now() + waitLimit(.seconds(10)) / .seconds(1))
        }
    }
}
