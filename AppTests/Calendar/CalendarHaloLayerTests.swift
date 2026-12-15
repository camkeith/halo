import AppKit
import HaloCore
import HaloUI
import SwiftUI
import Testing

@testable import Halo

@MainActor @Suite(.serialized) struct CalendarHaloLayerTests {
    @Test func theDayColumnDrawsOnlyTicksForKeptDictationsAndUpdatesAfterDeletion() async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let now = FakeCalendar.date(9, 11)
        let days = [Calendar.current.startOfDay(for: now)]
        for minute in [2, 6, 10, 14] {
            _ = try await temporary.store.insertDictation(
                rawText: "Cluster fixture", cleanedText: nil, bundleID: nil,
                createdAt: FakeCalendar.date(9, 14, minute))
        }
        let singleton = try await temporary.store.insertDictation(
            rawText: "Single fixture", cleanedText: nil, bundleID: nil, createdAt: FakeCalendar.date(9, 15))
        let history = DictationHistory(settings: temporaryHistorySettings(), pausePlayback: {})
        let source = DictationCalendarSource(store: temporary.store, history: history)
        let harness = CalendarModelHarness(haloSources: [source])
        let model = harness.model
        try #require(await eventually { model.haloItems.count == 5 })

        func column(showDictations: Bool) throws -> NSBitmapImageRep {
            var settings = CalendarSettings()
            settings.hourHeight = 60
            if !showDictations { settings.haloKinds.remove(.dictation) }
            let grid = CalendarWeekGrid(
                days: days, occurrences: [], calendar: .current, settings: settings,
                dayWidth: 112, allDayOpen: false)
            let context = CalendarGridContext(
                grid: grid, model: model, selection: nil, isFocused: false, now: now,
                increaseContrast: false, select: { _ in }, openDay: { _ in },
                popovers: CalendarPopoverCoordinator(), beforeOpenEvent: {})
            let view = CalendarDayColumnView(context: context, dayIndex: 0, titleSize: 12, width: 120, height: 1440)
            let renderer = ImageRenderer(content: view.environment(\.colorScheme, .light))
            return NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
        }

        let hidden = try column(showDictations: false)
        let visible = try column(showDictations: true)
        func changedColumns(at y: Int, in bitmap: NSBitmapImageRep) -> [Int] {
            (0..<120).filter { x in bitmap.colorAt(x: x, y: y) != hidden.colorAt(x: x, y: y) }
        }
        #expect(changedColumns(at: 842, in: visible) == [115, 116, 117, 118])
        #expect(changedColumns(at: 900, in: visible) == [116, 117])
        #expect(changedColumns(at: 854, in: visible).isEmpty)
        let dictations = await DictationsModelTests().makeModel(
            temporary.store, speech: ScriptedSpeech([]).transcriber, history: history)
        await dictations.delete(id: singleton)
        try #require(await eventually { model.haloItems.count == 4 })
        let afterDelete = try column(showDictations: true)
        #expect(changedColumns(at: 900, in: afterDelete).isEmpty)
        #expect(changedColumns(at: 842, in: afterDelete) == [115, 116, 117, 118])
    }

    @Test func aSingleTickOpensDetailsAndRoutesToTheExactDictation() async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let start = FakeCalendar.date(9, 2)
        let id = try await temporary.store.insertDictation(
            rawText: "Synthetic dictation from the tick", cleanedText: nil, bundleID: nil, createdAt: start)
        let source = DictationCalendarSource(store: temporary.store, history: nil)
        let harness = CalendarModelHarness(haloSources: [source])
        harness.setAccessibility(reduceMotion: true)
        let model = harness.model
        try #require(await eventually { model.haloItems.map(\.id) == [id] })
        let defaults = try #require(UserDefaults(suiteName: "CalendarHaloLayerTests.\(UUID())"))
        let library = LibraryWindowModel(store: temporary.store, defaults: defaults)
        library.state.select(.section(.calendar))
        let popovers = CalendarPopoverCoordinator(
            router: CalendarDefaultRouter(workspace: FakeCalendarWorkspace(), library: library))
        let window = try await clickTick(at: start, model: model, popovers: popovers)
        defer { window.close() }
        #expect(model.selection == .halo(.dictation, id))
        #expect(library.state.destination == .section(.calendar))
        let visibleChild = window.childWindows?.first(where: \.isVisible)
        let child = try #require(visibleChild)
        let surface = try #require(child.contentView)
        func openButton(in view: NSView) -> NSButton? {
            if let button = view as? NSButton, button.title == "Open in Dictations" { return button }
            return view.subviews.lazy.compactMap { openButton(in: $0) }.first
        }
        try #require(
            await eventually {
                surface.layoutSubtreeIfNeeded()
                return openButton(in: surface)?.toolTip == "Opens in Dictations"
            })
        let button = try #require(openButton(in: surface))
        button.performClick(nil)
        try #require(await eventually { library.state.destination == .section(.dictations) })
        #expect(library.state.path == [.item(.dictation, id)])
        #expect(!child.isVisible)
    }

    @Test(.disabled(if: ProcessInfo.processInfo.environment["HALO_SKIP_CAPTURE_TESTS"] == "1"))
    func clusterListRoutesTheSelectedRowAndRejectsDeletedRows() async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let start = FakeCalendar.date(9, 2)
        var ids: [String] = []
        for minute in (0..<9).reversed() {
            let id = try await temporary.store.insertDictation(
                rawText: "Synthetic cluster row \(minute)\nSecond line of fixture", cleanedText: nil, bundleID: nil,
                createdAt: start.addingTimeInterval(TimeInterval(60 * minute)))
            ids.insert(id, at: 0)
        }
        let source = DictationCalendarSource(store: temporary.store, history: nil)
        let harness = CalendarModelHarness(haloSources: [source])
        harness.setAccessibility(reduceMotion: true)
        let model = harness.model
        try #require(await eventually { model.haloItems.count == ids.count })
        let suite = "CalendarHaloLayerTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let library = LibraryWindowModel(store: temporary.store, defaults: defaults)
        var keyboardNavigation = false
        let popovers = CalendarPopoverCoordinator(
            router: CalendarDefaultRouter(workspace: FakeCalendarWorkspace(), library: library),
            keyboardNavigation: { keyboardNavigation })

        func withCluster(_ exercise: (NSWindow) async throws -> Void) async throws {
            library.state.select(.section(.calendar))
            let window = try await clickTick(at: start, model: model, popovers: popovers)
            defer {
                popovers.dismissEventImmediately()
                window.close()
            }
            let visibleChild = window.childWindows?.first(where: \.isVisible)
            let child = try #require(visibleChild)
            try #require(await eventually { child.isKeyWindow })
            #expect(model.selection == .halo(.dictation, ids[0]))
            try await exercise(child)
        }

        let listID = "calendar-cluster-list"
        func clusterItems(in child: NSWindow) -> [AXItem] {
            AXItem.popover(in: child, containing: listID).items
        }

        func focused(_ id: String, in child: NSWindow) async throws {
            let exposed = await eventually { clusterItems(in: child).contains { $0.id == id } }
            try #require(exposed, "Expected \(id) in the cluster popover AX tree")
            var focus = AXItem.focusedControl(in: child)
            let matched = await eventually {
                focus = AXItem.focusedControl(in: child)
                return focus.id == id
            }
            try #require(matched, "Expected \(id), observed \(focus.id ?? "none"), AX status \(focus.status.rawValue)")
        }

        try await withCluster { child in
            try await focused(listID, in: child)
            try press("\t", keyCode: 48, in: child)
            try await focused(listID, in: child)
            try press("\u{f701}", keyCode: 125, in: child)
            try press("\r", keyCode: 36, in: child)
            try #require(await eventually { library.state.path == [.item(.dictation, ids[1])] })
            #expect(!child.isVisible)
        }
        keyboardNavigation = true
        try await withCluster { child in
            try await focused(listID, in: child)
            try press("\t", keyCode: 48, in: child)
            try await focused("calendar-cluster-open", in: child)
            try press("\t", keyCode: 48, flags: .shift, in: child)
            try await focused(listID, in: child)
            try press("\r", keyCode: 36, in: child)
            try #require(await eventually { library.state.path == [.item(.dictation, ids[0])] })
        }
        try await withCluster { child in
            try await focused(listID, in: child)
            @MainActor func visibleRow(_ id: String) -> AXItem? {
                let nodes = clusterItems(in: child)
                guard let list = nodes.first(where: { $0.id == listID }) else { return nil }
                return nodes.first {
                    $0.role == NSAccessibility.Role.button.rawValue && $0.id == "calendar-cluster-row-\(id)"
                        && !$0.frame.isEmpty && list.frame.insetBy(dx: -1, dy: -1).contains($0.frame)
                }
            }
            try #require(await eventually { visibleRow(ids[7]) != nil })
            #expect(visibleRow(ids[8]) == nil)
            for _ in 0..<8 { try press("\u{f701}", keyCode: 125, in: child) }
            try #require(await eventually { visibleRow(ids[8]) != nil })
            let row = try #require(visibleRow(ids[7]))
            #expect(row.label.contains("Synthetic cluster row 7"))
            #expect(!row.label.contains("Second line"))
            try click(in: child, at: child.convertPoint(fromScreen: NSPoint(x: row.frame.midX, y: row.frame.midY)))
            try #require(await eventually { library.state.path == [.item(.dictation, ids[7])] })
        }
        try await withCluster { child in
            try await focused(listID, in: child)
            try press("\u{f701}", keyCode: 125, in: child)
            try await temporary.store.deleteDictation(id: ids[1])
            await model.reloadHaloItems()
            try press("\r", keyCode: 36, in: child)
            try press("\u{f701}", keyCode: 125, in: child)
            try press("\r", keyCode: 36, in: child)
            try #require(await eventually { library.state.path == [.item(.dictation, ids[0])] })
        }
    }

    @Test(arguments: [false, true])
    func fourDictationClusterDownAndReturnKeepTheExactID(deleteBeforeOpen: Bool) async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let start = FakeCalendar.date(9, 2)
        var ids: [String] = []
        for minute in (0..<4).reversed() {
            let id = try await temporary.store.insertDictation(
                rawText: "Cluster row \(minute)\nSecond line", cleanedText: nil, bundleID: nil,
                createdAt: start.addingTimeInterval(TimeInterval(minute * 60)))
            ids.insert(id, at: 0)
        }
        let source = DictationCalendarSource(store: temporary.store, history: nil)
        let harness = CalendarModelHarness(haloSources: [source])
        try #require(await eventually { harness.model.haloItems.count == 4 })
        let library = LibraryWindowModel(store: temporary.store, defaults: LibraryTestStore.defaults())
        library.state.select(.section(.calendar))
        let rows = CalendarDictationCluster(
            anchorID: ids[0], model: harness.model, calendar: .current,
            router: CalendarDefaultRouter(workspace: FakeCalendarWorkspace(), library: library))
        try #require(rows.items.map(\.id) == ids && rows.selectedID == ids[0] && rows.stop == .list)
        let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        var requested: [String] = []
        #expect(rows.handle(Key.down.event(in: window), keyboardNavigation: true) { requested.append($0) })
        #expect(rows.selectedID == ids[1] && requested.isEmpty)
        #expect(rows.handle(Key.returnKey.event(in: window), keyboardNavigation: true) { requested.append($0) })
        try #require(requested == [ids[1]])

        if deleteBeforeOpen {
            try await temporary.store.deleteDictation(id: ids[1])
            await harness.model.reloadHaloItems()
            try #require(rows.items.map(\.id) == [ids[0], ids[2], ids[3]])
            #expect(await !rows.open(requested[0]))
            #expect(library.state.destination == .section(.calendar) && library.state.path.isEmpty)
        } else {
            #expect(await rows.open(requested[0]))
            #expect(
                library.state.destination == .section(.dictations) && library.state.path == [.item(.dictation, ids[1])])
        }
    }

    @Test func aQueuedClusterRowPressOnlySelectsWhenAdmitted() async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let start = FakeCalendar.date(9, 2)
        var ids: [String] = []
        for minute in 0..<4 {
            let id = try await temporary.store.insertDictation(
                rawText: "Cluster row \(minute)", cleanedText: nil, bundleID: nil,
                createdAt: start.addingTimeInterval(TimeInterval(60 * minute)))
            ids.append(id)
        }
        let source = DictationCalendarSource(store: temporary.store, history: nil)
        let model = CalendarModelHarness(haloSources: [source]).model
        let router = CalendarFixtureRouter()
        let rows = CalendarDictationCluster(anchorID: ids[0], model: model, calendar: .current, router: router)
        try #require(await eventually { rows.items.map(\.id) == ids })

        // Hold each button request at the same boundary where the controller queues its main-actor task.
        var requested: [String] = []
        let host = NSHostingView(
            rootView: CalendarDictationClusterView(rows: rows) { requested.append($0) }
                .environment(\.accessibilityEnabled, true))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 240), styleMask: .borderless,
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host

        func rowButton(_ id: String) -> NSObject? {
            host.layoutSubtreeIfNeeded()
            for y in stride(from: host.bounds.minY, to: host.bounds.maxY, by: 8) {
                let location = host.convert(NSPoint(x: host.bounds.midX, y: y), to: nil)
                let point = window.convertPoint(toScreen: location)
                if let node = host.accessibilityHitTest(point) as? NSObject,
                    (node as AnyObject).accessibilityIdentifier?() == "calendar-cluster-row-\(id)",
                    (node as AnyObject).accessibilityRole?() == .button
                {
                    return node
                }
            }
            return nil
        }

        try #require(await eventually { rowButton(ids[1]) != nil })
        let stale = try #require(rowButton(ids[1]))
        try #require((stale as AnyObject).accessibilityPerformPress?() == true)
        try #require(requested == [ids[1]])
        try await temporary.store.deleteDictation(id: ids[1])
        await model.reloadHaloItems()
        try #require(rows.items.map(\.id) == [ids[0], ids[2], ids[3]])
        #expect(await !rows.open(requested.removeFirst()))
        #expect(rows.selectedID == ids[0])
        #expect(router.performed.isEmpty)

        try #require(await eventually { rowButton(ids[2]) != nil })
        let live = try #require(rowButton(ids[2]))
        try #require((live as AnyObject).accessibilityPerformPress?() == true)
        try #require(requested == [ids[2]])
        #expect(rows.selectedID == ids[0])
        #expect(await rows.open(requested.removeFirst()))
        #expect(rows.selectedID == ids[2])
        #expect(router.performed == [.openDictation(ids[2])])
        #expect(!window.isVisible && !window.isKeyWindow)
    }

    @Test func aSuspendedClusterRouteOnlyDispatchesOnce() async throws {
        let start = FakeCalendar.date(9, 2)
        let items = ["first", "second"].map {
            CalendarHaloItem(id: $0, kind: .dictation, start: start, end: start, title: $0)
        }
        let model = CalendarModelHarness(haloSources: [CalendarFixtureSource(kind: .dictation, items: items)]).model
        try #require(await eventually { model.haloItems.count == 2 })
        let router = PausedDictationRouter()
        let rows = CalendarDictationCluster(anchorID: "first", model: model, calendar: .current, router: router)
        #expect(await !rows.open("missing"))
        let firstOpen = Task { await rows.open("second") }
        try #require(await eventually { router.resume != nil })
        #expect(rows.selectedID == "second")
        #expect(await !rows.open("first"))
        #expect(rows.selectedID == "second")
        #expect(router.actions == [.openDictation("second")])
        router.resume?.resume(returning: true)
        #expect(await firstOpen.value)
    }

    private func press(_ key: String, keyCode: UInt16, flags: NSEvent.ModifierFlags = [], in child: NSWindow) throws {
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: child.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key,
                isARepeat: false, keyCode: keyCode))
        NSApp.sendEvent(event)
    }

    private func click(in window: NSWindow, at point: NSPoint) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(
                NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
                    pressure: type == .leftMouseDown ? 1 : 0))
            window.sendEvent(event)
        }
    }

    private func clickTick(at start: Date, model: CalendarModel, popovers: CalendarPopoverCoordinator) async throws
        -> NSWindow
    {
        let calendar = Calendar.current
        var settings = CalendarSettings()
        settings.hourHeight = 60
        let grid = CalendarWeekGrid(
            days: [calendar.startOfDay(for: start)], occurrences: [], calendar: calendar, settings: settings,
            dayWidth: 112, allDayOpen: false)
        let context = CalendarGridContext(
            grid: grid, model: model, selection: nil, isFocused: true, now: start, increaseContrast: false,
            select: { model.selection = $0 }, openDay: { _ in }, popovers: popovers, beforeOpenEvent: {})
        let host = NSHostingView(
            rootView: CalendarDayColumnView(context: context, dayIndex: 0, titleSize: 12, width: 120, height: 400))
        let window = NSWindow(
            contentRect: NSRect(x: 320, y: 320, width: 120, height: 400), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        try #require(await eventually { window.isVisible })
        host.layoutSubtreeIfNeeded()
        let minute = CGFloat(CalendarTimeRules.wallClockMinute(of: start, in: calendar))
        let point = host.convert(NSPoint(x: 117, y: host.isFlipped ? minute : host.bounds.height - minute), to: nil)
        try click(in: window, at: point)

        try #require(
            await eventually { window.childWindows?.contains(where: \.isVisible) == true },
            "One click on the dictation tick must open the anchored popover.")
        return window
    }

    @Test func dayAgendaShowsKeptDictationWithoutCalendarAccessAndFollowsDeletion() async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let now = FakeCalendar.date(9, 11)
        let title = "Synthetic words for the Day agenda"
        let id = try await temporary.store.insertDictation(
            rawText: title, cleanedText: nil, bundleID: nil, createdAt: now)
        let defaults = try #require(UserDefaults(suiteName: "CalendarHaloLayerTests.\(UUID())"))
        let history = DictationHistory(settings: temporaryHistorySettings(), pausePlayback: {})
        let backend = FakeCalendarBackend(database: FakeCalendarDatabase(authorization: .denied))
        let service = CalendarService(
            store: CalendarStore(backend: backend), center: NotificationCenter(), workspaceCenter: NotificationCenter())
        let library = LibraryWindowModel(store: temporary.store, defaults: defaults)
        let section = AppDelegate.makeCalendarSection(
            library: library, service: service, settingsStore: CalendarSettingsStore(defaults: defaults),
            clock: FakeCalendarClock(now: now), baseCalendar: .current, localStore: temporary.store, history: history)
        let ownerView = LibraryOwnerViews.make(library: library, dictations: nil, calendar: section)
        let host = NSHostingView(rootView: try #require(ownerView(.section(.calendar))))
        host.frame = NSRect(x: 0, y: 0, width: 1000, height: 600)
        section.setVisible(true)
        section.setWindowVisible(true)
        defer { section.setVisible(false) }
        section.openDay(now)
        host.layoutSubtreeIfNeeded()

        try #require(await eventually { service.access == .denied })
        #expect(section.sourcedKinds == [.dictation])
        func agendaItems() -> [CalendarHaloItem] {
            CalendarDayLedgerView(model: section.model, settings: section.settings, calendar: section.calendar)
                .haloItems
        }
        try #require(await eventually { agendaItems().map(\.id) == [id] })
        #expect(agendaItems().map(\.title) == [title])

        let dictations = await DictationsModelTests().makeModel(
            temporary.store, speech: ScriptedSpeech([]).transcriber, history: history)
        await dictations.delete(id: id)
        #expect(await eventually { agendaItems().isEmpty })
        #expect(section.model.period.view == .day)
        #expect(backend.fetchCount == 0)
    }
}

@MainActor private final class PausedDictationRouter: CalendarLinkRouter {
    var actions: [CalendarAction] = []
    var resume: CheckedContinuation<Bool, Never>?

    func availability(_ action: CalendarAction) -> CalendarActionAvailability { .shown(help: "Opens in Dictations") }
    func isRecordIntentOn(_ key: OccurrenceKey) -> Bool { false }

    func perform(_ action: CalendarAction) async -> Bool {
        actions.append(action)
        guard resume == nil else { return false }
        return await withCheckedContinuation { resume = $0 }
    }
}
