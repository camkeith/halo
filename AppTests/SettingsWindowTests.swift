import AppKit
import ApplicationServices
import Foundation
import HaloCore
import HaloData
import HaloModels
import HaloPlatform
import HaloUI
import Observation
import SwiftUI
import Testing

@testable import Halo

@MainActor extension AskSettingsTests {
    @Test func askSettingsShowsItsRowsOverTheOwnerLibrary() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let app = AppDelegate()
        app.configureLibrary(
            service: NoGeneration(), tier: .essentials, defaults: LibraryTestStore.defaults(),
            makeStore: { fixture.store })
        let suite = "halo-ask-settings-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let provider = AskWebProviderSettings(defaults: defaults, credentials: AskWebKeychain(bundleIdentifier: suite))
        #expect(provider.provider == .none)
        app.installAskWebProviderSettings(provider) { _ in
            Issue.record("Provider Settings must issue zero searches")
            throw CancellationError()
        }
        try provider.saveInstance("https://search.fixture.invalid")
        provider.select(.searxng)
        let attachment = AskDraftAttachment(data: Data(repeating: 65, count: 2_000_000), kind: "file")
        let chat = AskThread.start(
            text: "Settings storage fixture", attachments: [.init(blobHash: attachment.hash, name: "fixture.bin")],
            lookIn: AskScope(shipped: [.dictations, .chats]), at: .now)
        try await fixture.store.createConversation(
            id: chat.id, firstVersion: try #require(chat.selectedPath().first), attachments: [attachment], at: .now)

        let controller = app.makeSettingsWindow(SettingsWindowTests.sources(.init()))
        controller.show(tab: "Ask")
        let window = try #require(controller.window)
        defer { window.close() }
        let tabs = try #require(window.contentViewController as? NSTabViewController)
        let labels = tabs.tabViewItems.map(\.label)
        let selected = tabs.selectedTabViewItemIndex
        try #require(labels[selected] == "Ask")
        #expect(
            labels == [
                "General", "Dictation", "Dictionary", "Snippets", "Ask", "Notes", "Models", "Privacy", "Advanced",
                "About",
            ])
        // What VoiceOver reads: on macOS 27 the pickers' values reach an accessibility client but not an in-process
        // walk of the pane's views (issue #209).
        let client = AccessibilityClientWindow(window)
        let deadline = ContinuousClock.now + waitLimit(.seconds(10))
        var copy = client.texts().joined(separator: "\n")
        while !copy.contains("Chats use 2 MB on this Mac"), window.isOnActiveSpace, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
            copy = client.texts().joined(separator: "\n")
        }
        // The rows mounted in the first screen of the form; the footer and Delete All Chats… below it are covered by
        // `webSearchFooterSaysItLeavesTheMac` and the `ask-settings-*` snapshots.
        withOffSpaceKnownIssue(window) {
            for value in ["15 minutes", "Forever", "Chats use 2 MB on this Mac", "SearXNG"] {
                #expect(copy.contains(value), "missing \(value)")
            }
            #expect(copy.contains("https://search.fixture.invalid"))
        }
        #expect(AskSettingsHost.storageLine(312_000_000) == "Chats use 312 MB on this Mac")
    }

    @Test func chordRefusedShowsSentenceAndRecorder() throws {
        let defaults = LibraryTestStore.defaults()
        let state = QuickAskChordState(defaults: defaults)
        state.seen = true
        state.checked = true
        let refused = QuickAskShortcut(
            state: state,
            registration: QuickAskRegistration(
                register: { _ in }, unregister: {}, hasShortcut: { true }, isEnabled: { false }),
            onPress: {})
        refused.apply()
        #expect(refused.quickAskChordRefused)
        #expect(!refused.isRegistered)
        #expect(AskSettingsHost.refusedLine("⌃⌘K") == "macOS didn't accept ⌃⌘K. Record another shortcut.")
        #expect(AskSettingsHost.refusedLine(nil) == "macOS didn't accept that shortcut. Record another shortcut.")
    }

    @Test func askSettingsDefaultsAndReset() throws {
        let defaults = LibraryTestStore.defaults()
        let settings = AskSettings(defaults: defaults)
        #expect(settings.idleTimeout == .fifteenMinutes)
        #expect(settings.keepChats == .forever)
        settings.idleTimeout = .never
        settings.keepChats = .ninetyDays
        #expect(settings.usesMemory)
        settings.usesMemory = false
        let reread = AskSettings(defaults: defaults)
        #expect(reread.idleTimeout == .never)
        #expect(reread.keepChats == .ninetyDays)
        #expect(!reread.usesMemory && !reread.memory.isUsed)
        reread.reset()
        #expect(reread.memory.isUsed && AskSettings(defaults: defaults).usesMemory)
        #expect(AskSettings(defaults: defaults).keepChats == .forever)
        #expect(AskSettings(defaults: defaults).idleTimeout == .fifteenMinutes)
    }

    /// Let Ask change your library (add-agent-tools D14): on by default, kept, read off the main actor, in Reset.
    @Test func askChangesLibraryDefaultsAndReset() {
        let defaults = LibraryTestStore.defaults()
        let settings = AskSettings(defaults: defaults)
        #expect(settings.changesLibrary && settings.changes.isOn)
        settings.changesLibrary = false
        #expect(!settings.changes.isOn)
        let reread = AskSettings(defaults: defaults)
        #expect(!reread.changesLibrary && !reread.changes.isOn)
        reread.reset()
        #expect(reread.changes.isOn && AskSettings(defaults: defaults).changesLibrary)
    }

    @Test func retentionQuestionNamesTheCount() {
        #expect(
            AskSettingsView.RetentionQuestion(choice: .ninetyDays, count: 12).title
                == "Delete 12 chats older than 90 days?")
        #expect(
            AskSettingsView.RetentionQuestion(choice: .thirtyDays, count: 1).title
                == "Delete 1 chat older than 30 days?")
        #expect(AskSettingsView.KeepChats.forever.days == nil)
        #expect(AskSettingsView.KeepChats.oneYear.days == 365)
    }

    @Test func webSearchFooterSaysItLeavesTheMac() {
        #expect(AskWebProviderSettingsSection.footer(.none).hasPrefix("Off."))
        #expect(AskWebProviderSettingsSection.footer(.exa).hasPrefix("Leaves this Mac"))
        #expect(AskWebProviderSettingsSection.footer(.searxng).contains("SearXNG"))
    }

    private actor NoGeneration: AskStreamingService {
        func streamAsk(_ request: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void)
            async throws -> LLMResult
        {
            Issue.record("Settings should not generate an answer")
            throw LLMServiceError.cancelled
        }

        func cancel(requestID: UUID) async {}
    }
}

/// The Settings window as a whole window (add-dictation design.md D11, D17): its token size and style, the two tabs,
/// one window however often it opens, each pane's form filling the window under the toolbar, the ground color under
/// the toolbar, and the meter's capture following the window's key state and running dictations. The live
/// controller runs on fakes: no test starts the microphone, opens System Settings or registers a login item.
@Suite @MainActor struct SettingsWindowTests {
    /// What the fake sources read; observable, so the controller sees a dictation start.
    @MainActor @Observable final class FakeWorld {
        var report = OnboardingFixtures.granted
        var running = false
        var termsAccepted = true
        var captures: [OnboardingModelTests.FakeCapture] = []
        var healthRefreshes = 0
        var downloads: [String] = []
        var removals: [String] = []
        var browserURLs: [URL] = []
        var reportCopies = 0
    }

    static func sources(_ world: FakeWorld) -> SettingsWindowController.Sources {
        SettingsWindowController.Sources(
            settings: SettingsFixtures.settings(),
            cleanup: SettingsFixtures.cleanup(),
            personalization: PersonalizationSettings(
                defaults: UserDefaults(suiteName: "halo.settings.personal.\(UUID().uuidString)")!),
            personalStore: { nil },
            commonWords: rareWords(),
            history: HistorySettingsModel(settings: temporaryHistorySettings()),
            notes: NotesSettings(
                defaults: UserDefaults(suiteName: "halo.settings.notes.\(UUID().uuidString)")!,
                history: temporaryHistorySettings(), policy: TextServicesPolicy()),
            templates: { [] },
            openTodayRecorder: { AnyView(Text("Record Shortcut")) },
            report: { world.report },
            refreshHealth: { world.healthRefreshes += 1 },
            listener: { .listening },
            backgroundDelivery: { .seen },
            dictationRunning: { world.running },
            inactiveSeconds: { 0 },
            environment: { SettingsFixtures.environment },
            speech: { SettingsFixtures.readySpeech },
            fetchSpeech: { SettingsFixtures.readySpeech },
            readSpeech: { SettingsFixtures.readySpeech },
            ultraDownloading: { false },
            termsAccepted: { world.termsAccepted },
            makeCapture: {
                let capture = OnboardingModelTests.FakeCapture()
                world.captures.append(capture)
                return capture
            },
            loginItem: LoginItem(
                status: { .enabled }, register: {}, unregister: {}, openSystemSettingsLoginItems: {}),
            recorder: { _ in AnyView(Text("⌃⌘V")) },
            openPane: { _ in },
            requestMicrophone: {},
            showDiagnostics: {},
            downloadModels: {},
            downloadModel: { world.downloads.append($0) },
            removeModels: { world.removals.append(contentsOf: $0) },
            downloadChoice: DownloadChoice(
                progress: OnboardingProgress(defaults: UserDefaults(suiteName: "halo.settings.choice.\(UUID())")!),
                memoryBytes: 16 * HardwareModelTiers.gibibyte),
            coordinator: nil,
            resetOnboarding: {},
            resetSettings: {},
            copyReport: { world.reportCopies += 1 },
            openLegal: { _ in },
            openBrowser: { world.browserURLs.append($0) },
            apps: SettingsFixtures.apps,
            lowPower: LowPowerState(center: NotificationCenter(), read: { false }))
    }

    private static let key = Notification(name: NSWindow.didBecomeKeyNotification)
    private static let resign = Notification(name: NSWindow.didResignKeyNotification)

    @Test func closingSettingsDiscardsBothImportPreviews() throws {
        let controller = SettingsWindowController(sources: Self.sources(FakeWorld()))
        controller.dictionary.importData(Data("Private fixture".utf8))
        controller.snippets.importData(Data("Private trigger,Private text".utf8))
        let word = try #require(controller.dictionary.state.pendingImport?.confirmationID)
        let snippet = try #require(controller.snippets.state.pendingImport?.confirmationID)
        controller.windowWillClose(Notification(name: NSWindow.willCloseNotification))
        #expect(controller.dictionary.state.pendingImport == nil)
        #expect(controller.snippets.state.pendingImport == nil)
        #expect(controller.dictionary.confirmImport(word) == nil)
        #expect(controller.snippets.confirmImport(snippet) == nil)

        // Settings keeps its pane models when the same window is used again.
        controller.dictionary.importData(Data("Replacement word".utf8))
        controller.snippets.importData(Data("Replacement trigger,Replacement expansion".utf8))
        let replacementWord = try #require(controller.dictionary.state.pendingImport?.confirmationID)
        let replacementSnippet = try #require(controller.snippets.state.pendingImport?.confirmationID)
        controller.dictionary.actions.cancelImport(word)
        controller.snippets.actions.cancelImport(snippet)
        #expect(controller.dictionary.confirmImport(word) == nil)
        #expect(controller.snippets.confirmImport(snippet) == nil)
        #expect(controller.dictionary.state.pendingImport?.confirmationID == replacementWord)
        #expect(controller.snippets.state.pendingImport?.confirmationID == replacementSnippet)
    }

    @Test(arguments: [ImportSummary.Kind.words, .snippets])
    func dismissingAnOlderImportRefusalKeepsTheReplacement(kind: ImportSummary.Kind) throws {
        let rig = NotchRig(clock: { 10 })
        let toast = NoticeCenterTests.FakeToast()
        rig.notices.toast = toast
        var sources = Self.sources(FakeWorld())
        sources.postPaneOutcome = { rig.notices.post($0.notice) }
        let controller = SettingsWindowController(sources: sources)
        let isDictionary = kind == .words
        let importData: (Data) -> Void =
            isDictionary ? { controller.dictionary.importData($0) } : { controller.snippets.importData($0) }
        let preview = {
            isDictionary ? controller.dictionary.state.pendingImport : controller.snippets.state.pendingImport
        }
        let expectedDetail =
            isDictionary
            ? "Halo can import plain text, CSV or TSV files." : "Halo imports files up to 3 MB."
        let refused = isDictionary ? Data([0]) : Data(count: VocabularyImport.maximumBytes + 1)
        let valid = Data((isDictionary ? "Replacement word" : "Replacement trigger,Replacement expansion").utf8)

        importData(valid)
        #expect(preview() != nil)
        importData(refused)
        let first = try #require(toast.shown)
        #expect(first.notice.detail == expectedDetail)
        #expect(preview() == nil)

        importData(refused)
        let replacement = try #require(toast.shown)
        #expect(replacement.notice == first.notice)
        #expect(replacement.presentationID != first.presentationID)
        rig.notices.closeCard(presentationID: first.presentationID, surface: first.surface)
        #expect(toast.shown?.presentationID == replacement.presentationID)

        importData(valid)
        let held = try #require(preview()?.confirmationID)
        rig.notices.closeCard(presentationID: replacement.presentationID, surface: replacement.surface)
        #expect(toast.shown == nil)
        #expect(preview()?.confirmationID == held)
    }

    enum ImportRequestInvalidation: CaseIterable {
        case close, newerPicker, directImport
    }

    @Test(arguments: ImportRequestInvalidation.allCases)
    func lateImportPickerCannotReplacePreviewOrReopenItAfterClose(invalidation: ImportRequestInvalidation) async throws
    {
        let (requests, arrived) = AsyncStream.makeStream(of: CheckedContinuation<URL?, Never>.self)
        defer { arrived.finish() }
        var replies = requests.makeAsyncIterator()
        let chooseFile: @MainActor () async -> URL? = { await withCheckedContinuation { arrived.yield($0) } }
        let dictionary = DictionaryPaneModel(
            environment: .init(
                store: { nil }, commonWords: rareWords(), language: { .en }, boosting: { .ready },
                downloadBoosting: {}, chooseFile: chooseFile))
        let snippets = SnippetsPaneModel(environment: .init(store: { nil }, chooseFile: chooseFile))

        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let older = directory.appending(path: "older.csv")
        let newer = directory.appending(path: "newer.csv")
        try Data("First,One\nSecond,Two".utf8).write(to: older)
        try Data("Third,Three".utf8).write(to: newer)

        let panes:
            [(
                choose: () -> Task<Void, Never>, discard: () -> Void, importData: (Data) -> Void,
                preview: () -> ImportSummary?
            )] = [
                (
                    dictionary.chooseImport, dictionary.discardImport, { dictionary.importData($0) },
                    { dictionary.state.pendingImport }
                ),
                (
                    snippets.chooseImport, snippets.discardImport, { snippets.importData($0) },
                    { snippets.state.pendingImport }
                ),
            ]
        for pane in panes {
            let firstTask = pane.choose()
            let first = try #require(await replies.next())
            switch invalidation {
            case .close:
                pane.discard()
                first.resume(returning: older)
                await firstTask.value
                #expect(pane.preview() == nil)
            case .newerPicker:
                let secondTask = pane.choose()
                let second = try #require(await replies.next())
                second.resume(returning: newer)
                await secondTask.value
                let current = pane.preview()
                first.resume(returning: older)
                await firstTask.value
                #expect(current?.adding == 1)
                #expect(pane.preview()?.confirmationID == current?.confirmationID)
            case .directImport:
                pane.importData(Data("Direct,Import".utf8))
                let current = pane.preview()
                first.resume(returning: older)
                await firstTask.value
                #expect(current?.adding == 1)
                #expect(pane.preview()?.confirmationID == current?.confirmationID)
            }
        }
    }

    @Test func aboutLicenseActionsOpenTheirOwnGitHubPages() {
        let world = FakeWorld()
        let actions = AboutHost(sources: Self.sources(world)).actions

        actions.openLicense()
        #expect(world.browserURLs.map(\.absoluteString) == ["https://github.com/camkeith/halo/blob/develop/LICENSE"])

        world.browserURLs.removeAll()
        actions.openLicensing()
        #expect(
            world.browserURLs.map(\.absoluteString) == ["https://github.com/camkeith/halo/blob/develop/LICENSING.md"])
    }

    /// Advanced's Copy Report reads "Copied" for the same moment as the Diagnostics button, then "Copy Report"
    /// again (issue #181).
    @Test func advancedCopyReportConfirms() async throws {
        let world = FakeWorld()
        let controller = SettingsWindowController(sources: Self.sources(world))
        #expect(!controller.reportCopied)
        controller.copyReport()
        #expect(world.reportCopies == 1)
        #expect(controller.reportCopied)
        let deadline = ContinuousClock.now + DiagnosticsViewState.copiedDuration + waitLimit(.seconds(3))
        while controller.reportCopied && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(!controller.reportCopied)
    }

    @Test func closingTheLegalWindowDoesNotReleaseIt() {
        let window = LegalWindowController.makeWindow(
            markdown: "# Terms of Service\n\nWords.", title: "Terms of Service")
        window.animationBehavior = .none
        window.makeKeyAndOrderFront(nil)
        WindowSnapshot.dismiss(window)
        #expect(!window.isReleasedWhenClosed)
        #expect(!window.isVisible)
        #expect(window.title == "Terms of Service")
    }

    @Test func geometry() async throws {
        let window = SettingsFixtures.window(SettingsFixtures.dictation)
        defer { window.close() }
        try await show(window)

        let content = try #require(window.contentView)
        #expect(
            content.bounds.size
                == NSSize(
                    width: HaloTokens.Layout.settingsWindowWidth, height: HaloTokens.Layout.settingsWindowHeight))
        #expect(content.bounds.size == NSSize(width: 920, height: 620))
        #expect(!window.styleMask.contains(.resizable))
        #expect(window.styleMask.contains(.fullSizeContentView))
        #expect(window.styleMask.contains(.titled))
        #expect(window.styleMask.contains(.closable))
        let tabs = try #require(window.contentViewController as? NSTabViewController)
        #expect(tabs.tabStyle == .toolbar)
        #expect(
            tabs.tabViewItems.map(\.label)
                == [
                    "General", "Dictation", "Dictionary", "Snippets", "Meetings", "Notes", "Models", "Privacy",
                    "Advanced", "About",
                ])
        #expect(tabs.selectedTabViewItemIndex == 1)
    }

    /// The window is named for the selected pane, so VoiceOver, the Window menu and Mission Control can tell it apart.
    @Test func theWindowIsNamedForTheSelectedPane() throws {
        let window = SettingsFixtures.window(SettingsFixtures.dictation)
        defer { window.close() }
        let tabs = try #require(window.contentViewController as? NSTabViewController)
        #expect(window.title == "Dictation")
        tabs.selectedTabViewItemIndex = 7
        #expect(window.title == "Privacy")
    }

    /// An unselected tab under the pointer takes the hover fill; the selected tab keeps the system pill alone.
    @Test func onlyAnUnselectedTabShowsTheHoverFill() {
        #expect(SettingsTab.showsHoverFill(hovering: true, selected: false))
        #expect(!SettingsTab.showsHoverFill(hovering: true, selected: true))
        #expect(!SettingsTab.showsHoverFill(hovering: false, selected: false))
    }

    /// Every tab fits the token width: the toolbar shows every tab, with no overflow menu (add-personalization D16),
    /// with Meetings when the library is open (add-meeting-capture), and with the twelve panes the live window shows
    /// when Calendar, Ask, Meetings and Notes all ship.
    @Test(arguments: [false, true]) func everyTabIsVisibleInTheToolbar(allPanes: Bool) async throws {
        let harness = allPanes ? CalendarSectionHarness() : nil
        let window =
            if let harness {
                SettingsFixtures.calendarAndAskWindow(calendar: harness.section)
            } else {
                SettingsFixtures.window(SettingsFixtures.dictation)
            }
        defer { window.close() }
        if allPanes {
            let labels = (window.contentViewController as? NSTabViewController)?.tabViewItems.map(\.label)
            #expect(labels?.count == 12, "\(labels ?? [])")
        }
        try await show(window)
        let toolbar = try #require(window.toolbar)
        let tabs = try #require(window.contentViewController as? NSTabViewController)
        let labels = tabs.tabViewItems.map(\.label)
        let visible = (toolbar.visibleItems ?? []).map(\.label).filter(labels.contains)
        #expect(visible == labels, "visible \(visible)")
        // `visibleItems` lists an item even when it sits under the window buttons, so the drawn items are measured
        // too: all of them, inside the window, clear of the zoom button. Twelve labels need the 920 pt window.
        let frame = try #require(window.contentView?.superview)
        let zoom = try #require(window.standardWindowButton(.zoomButton))
        let zoomEdge = zoom.convert(zoom.bounds, to: nil).maxX
        func viewers(_ view: NSView) -> [NSView] {
            let mine = String(describing: type(of: view)).hasSuffix("ToolbarItemViewer") ? [view] : []
            return mine + view.subviews.flatMap(viewers)
        }
        let drawn = viewers(frame).map { $0.convert($0.bounds, to: nil) }
        #expect(drawn.count == labels.count)
        for item in drawn {
            #expect(item.minX > zoomEdge && item.maxX <= window.frame.width, "item \(NSStringFromRect(item))")
        }
    }

    @Test func calendarSettingsApplyWorkingHoursAndWeekChoicesToTheGrid() async throws {
        let harness = CalendarSectionHarness {
            $0.firstWeekday = 2
            $0.hourHeight = 96
        }
        let section = harness.section
        let grid = NSHostingView(rootView: CalendarSectionView(section: section))
        let gridWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 896, height: 500), styleMask: [.titled],
            backing: .buffered, defer: false)
        gridWindow.isReleasedWhenClosed = false
        gridWindow.contentView = grid
        gridWindow.orderFront(nil)
        defer { gridWindow.close() }
        var sources = Self.sources(FakeWorld())
        sources.calendar = section
        let controller = SettingsWindowController(sources: sources)
        controller.show(tab: "Calendar")
        let window = try #require(controller.window)
        defer { window.close() }
        let tabs = try #require(window.contentViewController as? NSTabViewController)
        #expect(Array(tabs.tabViewItems.map(\.label).prefix(3)) == ["General", "Dictation", "Calendar"])
        let pane = try #require(tabs.tabView.selectedTabViewItem?.viewController?.view)
        try #require(
            await eventually {
                pane.layoutSubtreeIfNeeded()
                return CalendarSettingsTimeInput.fields(in: pane) != nil
            })
        let (start, end) = try #require(CalendarSettingsTimeInput.fields(in: pane))
        #expect(start.stringValue == CalendarSettingsTimeInput.formatted(8 * 60))
        #expect(end.stringValue == CalendarSettingsTimeInput.formatted(18 * 60))
        try #require(
            await eventually {
                grid.layoutSubtreeIfNeeded()
                guard let strip = self.descendants(DayStripScrollView.self, in: grid).first else { return false }
                return strip.contentSize.width > TimeGutterView.width
                    && strip.documentView?.bounds.width == strip.contentSize.width
                    && strip.documentView?.bounds.height == 24 * harness.section.settings.hourHeight
            })
        let strip = try #require(descendants(DayStripScrollView.self, in: grid).first)
        let document = try #require(strip.documentView)
        let off = try renderedColor(HaloTokens.Color.sunken)
        let work = try renderedColor(HaloTokens.Color.surface)
        try #require(off != work)
        let before = try workingHoursSamples(grid.rootView.section.settings)
        #expect(before == [off, off, work, off, off])

        try await CalendarSettingsTimeInput.enter("6:00am", in: start)
        try #require(await eventually { section.settings.dayStart == 6 * 60 })
        try await CalendarSettingsTimeInput.enter("20:00", in: end)
        try #require(await eventually { section.settings.dayEnd == 20 * 60 })
        let saved = CalendarSettingsStore(defaults: harness.defaults).load()
        #expect(saved.dayStart == 6 * 60)
        #expect(saved.dayEnd == 20 * 60)
        let mountedSettings = grid.rootView.section.settings
        #expect(mountedSettings.dayStart == 6 * 60)
        #expect(mountedSettings.dayEnd == 20 * 60)
        let after = try workingHoursSamples(mountedSettings)
        #expect(after == [off, work, work, work, off])
        #expect(descendants(DayStripScrollView.self, in: grid).first === strip)
        #expect(strip.documentView === document)
        try await checkCalendarWeekSettings(in: pane, grid: grid, strip: strip, harness: harness)
    }

    private func checkCalendarWeekSettings(
        in pane: NSView, grid: NSView, strip: DayStripScrollView, harness: CalendarSectionHarness
    ) async throws {
        let choices = descendants(NSPopUpButton.self, in: pane)
        let days = try #require(choices.first { $0.accessibilityLabel() == "Days per week" })
        let swipe = try #require(choices.first { $0.accessibilityLabel() == "Swipe moves by" })
        #expect(days.itemTitles == ["7", "5"])
        #expect(swipe.itemTitles == ["Day", "Week"])
        #expect(days.titleOfSelectedItem == "7")
        #expect(swipe.titleOfSelectedItem == "Day")
        #expect(strip.configuration.periodColumns == 7)
        #expect(strip.configuration.unit.columns == 1)

        swipe.selectItem(withTitle: "Week")
        #expect(swipe.sendAction(swipe.action, to: swipe.target))
        #expect(
            await eventually {
                grid.layoutSubtreeIfNeeded()
                return strip.configuration.unit.columns == 7
            })
        #expect(descendants(DayStripScrollView.self, in: grid).first === strip)

        days.selectItem(withTitle: "5")
        #expect(days.sendAction(days.action, to: days.target))
        #expect(
            await eventually {
                grid.layoutSubtreeIfNeeded()
                guard let current = self.descendants(DayStripScrollView.self, in: grid).first else { return false }
                return current.configuration.periodColumns == 5 && current.configuration.unit.columns == 5
            })
        #expect(harness.section.visibleDays.count == 5)
        let saved = CalendarSettingsStore(defaults: harness.defaults).load()
        #expect(saved.daysPerWeek == 5)
        #expect(saved.swipeByWeek)
    }

    private func descendants<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        (view as? T).map { [$0] } ?? view.subviews.flatMap { descendants(type, in: $0) }
    }

    /// Sample the actual Wednesday ground without the document's AppKit slot target overlay.
    private func workingHoursSamples(_ settings: CalendarSettings) throws -> [NSColor] {
        let renderer = ImageRenderer(
            content: DayColumnGroundView(
                isToday: true, dayStart: settings.dayStart, dayEnd: settings.dayEnd, hourHeight: settings.hourHeight
            )
            .frame(width: 32, height: 24 * settings.hourHeight)
            .environment(\.colorScheme, .light))
        renderer.scale = 1
        let bitmap = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
        // A quarter hour avoids the hour and half-hour rules. 05:15 and 21:15 stay outside both ranges.
        return try [5, 7, 10, 19, 21].map { hour in
            let y = Int((CGFloat(hour) + 0.25) * settings.hourHeight)
            return try #require(bitmap.colorAt(x: 16, y: y)?.usingColorSpace(.sRGB))
        }
    }

    private func renderedColor(_ token: ColorToken) throws -> NSColor {
        let renderer = ImageRenderer(content: token.color.frame(width: 8, height: 8).environment(\.colorScheme, .light))
        renderer.scale = 1
        let bitmap = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
        return try #require(bitmap.colorAt(x: 4, y: 4)?.usingColorSpace(.sRGB))
    }

    /// The live window lists the same nine tabs in the same order as the fixtures. Always-on has no pane until the
    /// app offers it.
    @Test func theLiveWindowHasTheNineTabs() throws {
        let controller = SettingsWindowController(sources: Self.sources(FakeWorld()))
        controller.show()
        let window = try #require(controller.window)
        defer { window.close() }
        let tabs = try #require(window.contentViewController as? NSTabViewController)
        #expect(
            tabs.tabViewItems.map(\.label) == [
                "General", "Dictation", "Dictionary", "Snippets", "Notes", "Models", "Privacy", "Advanced",
                "About",
            ])
        #expect(window.undoManager === controller.undoManager)
        #expect(window.title == "Dictation")
        controller.show(tab: "About")
        #expect(window.title == "About")
    }

    /// The Always-on pane sits after Meetings and shows only when the app offers the feature (add-always-on D11, D16).
    @Test func theAlwaysOnPaneShowsOnlyWhenOffered() throws {
        let rig = AlwaysOnRig()
        var sources = Self.sources(FakeWorld())
        sources.alwaysOn = SettingsWindowController.AlwaysOnSources(
            model: AlwaysOnSettingsModel(settings: rig.settings, controller: { [weak rig] in rig?.controller }),
            recorder: { _ in AnyView(EmptyView()) })
        let controller = SettingsWindowController(sources: sources)
        controller.show(tab: "Always-on")
        let window = try #require(controller.window)
        defer { window.close() }
        let tabs = try #require(window.contentViewController as? NSTabViewController)
        #expect(
            tabs.tabViewItems.map(\.label) == [
                "General", "Dictation", "Dictionary", "Snippets", "Always-on", "Notes", "Models", "Privacy",
                "Advanced", "About",
            ])
        #expect(window.title == "Always-on")
    }

    /// AppKit would tint the selected tab with the graphite accent, dimmer than the others in dark (13.2 defect 5), so
    /// each toolbar item shows Halo's own tab view and the toolbar no label of its own; the view's selection follows
    /// the tab, and a tab's action selects it.
    @Test func tabsDrawTheirOwnGlyphAndLabel() async throws {
        let window = SettingsFixtures.window(SettingsFixtures.dictation)
        defer { window.close() }
        try await show(window)
        let tabs = try #require(window.contentViewController as? SettingsTabViewController)
        let toolbar = try #require(window.toolbar)
        #expect(toolbar.displayMode == .iconOnly)
        #expect(toolbar.items.count == 10)
        #expect(toolbar.items.allSatisfy { $0.view is NSHostingView<SettingsTab> })
        #expect(tabs.selection.label == "Dictation")

        tabs.selectedTabViewItemIndex = 7
        #expect(tabs.selection.label == "Privacy")
        #expect(toolbar.selectedItemIdentifier?.rawValue == "Privacy")

        // The tab's button runs `select`; SwiftUI builds no accessibility tree in tests, so the test calls it.
        let general = try #require(
            toolbar.items.first { $0.itemIdentifier.rawValue == "General" }?.view as? NSHostingView<SettingsTab>)
        general.rootView.select()
        #expect(tabs.selectedTabViewItemIndex == 0)
        #expect(tabs.selection.label == "General")
        #expect(toolbar.selectedItemIdentifier?.rawValue == "General")

        // A click on a tab, sent to the window, selects it.
        let models = try #require(toolbar.items.first { $0.itemIdentifier.rawValue == "Models" }?.view)
        let point = models.convert(NSPoint(x: models.bounds.midX, y: models.bounds.midY), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(
                NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                    pressure: type == .leftMouseDown ? 1 : 0))
            window.sendEvent(event)
        }
        try await waitUntil { tabs.selectedTabViewItemIndex == 6 }
        #expect(tabs.selection.label == "Models")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["HALO_SKIP_CAPTURE_TESTS"] == "0"))
    func mountedModelsChecklistTracksOffline() async throws {
        let suite = "halo.settings.offline.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let speech = ModelRegistry.parakeetUltra
        let cleanup = ModelRegistry.s1MiniQ4KM
        let progress = OnboardingProgress(defaults: defaults)
        progress.downloadSelection = [speech.id]
        let choice = DownloadChoice(progress: progress, memoryBytes: 16 * HardwareModelTiers.gibibyte)
        let network = ModelEgressSettings(defaults: defaults)
        var requests: [[String]] = []
        var sources = Self.sources(FakeWorld())
        sources.network = network
        sources.downloadChoice = choice
        sources.downloadModels = { requests.append(choice.installOrder) }

        let controller = SettingsWindowController(sources: sources)
        controller.show(tab: "Models")
        let window = try #require(controller.window)
        defer { window.close() }
        window.setAccessibilityIdentifier(suite)
        let tabs = try #require(window.contentViewController as? NSTabViewController)
        let tab = tabs.tabViewItems[tabs.selectedTabViewItemIndex]
        try #require(tab.label == "Models")
        let pane = try #require(tab.viewController?.view)
        func mounted() -> Bool {
            window.isVisible && window.isKeyWindow && NSApp.keyWindow === window
                && tabs.tabView.selectedTabViewItem === tab && pane.window === window
        }
        func mountReport() -> String {
            let selected = tabs.tabView.selectedTabViewItem
            return "active=\(NSApp.isActive) targetWindow=\(window.windowNumber) visible=\(window.isVisible)"
                + " key=\(window.isKeyWindow) sameKey=\(NSApp.keyWindow === window)"
                + " tab=\(selected?.label ?? "nil") sameTab=\(selected === tab) paneWindow=\(pane.window?.windowNumber ?? -1)"
                + " attached=\(pane.window === window) hasScroll=\(outermostScrollView(in: pane) != nil)"
        }
        let deadline = ContinuousClock.now + waitLimit(.seconds(8))
        while !(mounted() && outermostScrollView(in: pane) != nil) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(30))
            window.contentView?.layoutSubtreeIfNeeded()
        }
        try #require(mounted(), "\(mountReport())")
        let scroll = try #require(outermostScrollView(in: pane))
        let document = try #require(scroll.documentView)
        let app = AXUIElementCreateApplication(getpid())
        var root: AXUIElement?
        try await waitUntil {
            let windows = axAttribute(app, kAXChildrenAttribute) as? [AXUIElement] ?? []
            root = windows.first { axAttribute($0, kAXIdentifierAttribute) as? String == suite }
            return root != nil
        }
        let windowAX = try #require(root)

        // A grouped Form can materialize rows as they enter the viewport.
        func find(_ role: String, _ name: String) async throws -> AXUIElement? {
            try #require(mounted(), "\(mountReport())")
            if let match = namedAXElement(in: windowAX, role: role, name: name) { return match }
            let page = max(scroll.documentVisibleRect.height / 2, 1)
            for y in stride(from: document.bounds.minY, through: document.bounds.maxY, by: page) {
                document.scrollToVisible(NSRect(x: document.bounds.midX, y: y, width: 1, height: page))
                try await Task.sleep(for: .milliseconds(50))
                if let match = namedAXElement(in: windowAX, role: role, name: name) { return match }
            }
            return nil
        }

        func button(_ name: String, enabled: Bool, value: String? = nil) async throws -> AXUIElement {
            let found = try await find(kAXButtonRole, name)
            try #require(found != nil, "Missing mounted button: \(name)")
            var matched: AXUIElement?
            try await waitUntil {
                guard let element = namedAXElement(in: windowAX, role: kAXButtonRole, name: name),
                    axAttribute(element, kAXEnabledAttribute) as? Bool == enabled,
                    value == nil || axAttribute(element, kAXValueAttribute) as? String == value
                else { return false }
                matched = element
                return true
            }
            try #require(mounted(), "\(mountReport())")
            return try #require(matched, "Unexpected mounted state for \(name)")
        }

        /// A checklist row is one checkbox named for the model, its role and its size (QA MODELS-9).
        func checkbox(_ spec: ModelSpec, role: String, checked: Bool) async throws -> AXUIElement {
            let name = ModelDownloadCopy.checkLabel(
                name: spec.displayName, detail: "\(role) · \(ModelDownloadCopy.size(spec.totalBytes))")
            let found = try await find(kAXCheckBoxRole, name)
            try #require(found != nil, "Missing mounted checkbox: \(name)")
            var matched: AXUIElement?
            try await waitUntil {
                guard let element = namedAXElement(in: windowAX, role: kAXCheckBoxRole, name: name),
                    (axAttribute(element, kAXValueAttribute) as? NSNumber)?.boolValue == checked
                else { return false }
                matched = element
                return true
            }
            return try #require(matched, "Unexpected mounted state for \(name)")
        }

        let initial = ModelDownloadCopy.title(count: 1, bytes: speech.totalBytes)
        let edited = ModelDownloadCopy.title(count: 1, bytes: cleanup.totalBytes)
        _ = try await button(initial, enabled: true)
        let initialNotice = try await find(kAXStaticTextRole, ModelDownloadCopy.offlineLine)
        #expect(initialNotice == nil)
        network.setOffline(true)
        _ = try await button(initial, enabled: false)
        let notice = try await find(kAXStaticTextRole, ModelDownloadCopy.offlineLine)
        try #require(notice != nil)
        let uncheck = try await checkbox(speech, role: "Dictation", checked: true)
        try #require(AXUIElementPerformAction(uncheck, kAXPressAction as CFString) == .success)
        _ = try await checkbox(speech, role: "Dictation", checked: false)
        let check = try await checkbox(cleanup, role: "Cleanup", checked: false)
        try #require(AXUIElementPerformAction(check, kAXPressAction as CFString) == .success)
        _ = try await checkbox(cleanup, role: "Cleanup", checked: true)
        _ = try await button(edited, enabled: false)

        network.setOffline(false)
        _ = try await button(edited, enabled: true)
        let cleared = try await find(kAXStaticTextRole, ModelDownloadCopy.offlineLine)
        #expect(cleared == nil)
        try #require(requests.isEmpty && choice.installOrder == [cleanup.id])
        let download = try await button(edited, enabled: true)
        try #require(AXUIElementPerformAction(download, kAXPressAction as CFString) == .success)
        try await waitUntil { !requests.isEmpty }
        #expect(requests == [[cleanup.id]])
    }

    @Test func oneWindowAfterTwoOpens() throws {
        let controller = SettingsWindowController(sources: Self.sources(FakeWorld()))
        controller.show()
        let first = try #require(controller.window)
        defer { first.close() }
        controller.show()
        #expect(controller.window === first)
        #expect(NSApp.windows.filter { $0.contentViewController is NSTabViewController && $0.isVisible }.count == 1)
    }

    /// Voice commands' switch, and Open Models under it (add-voice-commands D13).
    @Test func voiceCommandsSwitchesTheSettingAndOpensModels() {
        let sources = Self.sources(FakeWorld())
        let controller = SettingsWindowController(sources: sources)
        controller.show()
        defer { controller.window?.close() }
        controller.dictationActions.setCommands(false)
        #expect(!sources.settings.commands)
        controller.dictationActions.openModels()
        #expect(controller.showsTab("Models"))
    }

    /// Show All Shortcuts… in Settings › Dictation opens the Keyboard Shortcuts window in front of Settings
    /// (add-onboarding-shortcuts D12, task 8.3).
    @Test func showAllShortcutsOpensTheKeyboardShortcutsWindow() throws {
        let world = FakeWorld()
        var sources = Self.sources(world)
        let settings = sources.settings
        let sheet = ShortcutSheetWindowController(
            makeSheet: {
                ShortcutSheetInputs.make(settings: settings, globeActs: false, lookup: .fixed(), registry: .shipping)
            },
            showSettings: { _ in })
        sources.showKeyboardShortcuts = { sheet.show() }
        let controller = SettingsWindowController(sources: sources)
        controller.show()
        let settingsWindow = try #require(controller.window)
        defer { settingsWindow.close() }
        controller.dictationActions.showAllShortcuts()
        let window = try #require(sheet.window)
        defer { WindowSnapshot.dismiss(window) }
        #expect(window.isVisible)
        #expect(window.title == "Keyboard Shortcuts")
        #expect(window !== settingsWindow)
        // No z-order check: in the test host, which is not the active app, `NSApp.orderedWindows` listed Settings
        // ahead of a window ordered front after it. `show()` orders the window front with makeKeyAndOrderFront.
    }

    @Test func eachFormFillsTheWindow() async throws {
        let window = SettingsFixtures.window(SettingsFixtures.dictation)
        defer { window.close() }
        let tabs = try #require(window.contentViewController as? NSTabViewController)
        for index in tabs.tabViewItems.indices {
            tabs.selectedTabViewItemIndex = index
            try await show(window)
            let content = try #require(window.contentView)
            let pane = try #require(tabs.tabViewItems[index].viewController?.view)
            let scroll = try #require(outermostScrollView(in: pane), "tab \(index): no form scroll view")
            let frame = scroll.convert(scroll.bounds, to: nil)
            #expect(
                abs(frame.minX - content.bounds.minX) <= 0.5 && abs(frame.maxX - content.bounds.maxX) <= 0.5
                    && abs(frame.minY - content.bounds.minY) <= 0.5 && abs(frame.maxY - content.bounds.maxY) <= 0.5,
                "tab \(index): scroll view \(NSStringFromRect(frame)), content \(NSStringFromRect(content.bounds))")
        }
    }

    @Test func meterFollowsTheKeyWindow() throws {
        let world = FakeWorld()
        let controller = SettingsWindowController(sources: Self.sources(world))
        controller.show()
        defer { controller.window?.close() }
        controller.windowDidResignKey(Self.resign)
        #expect(!controller.meterRunning)

        controller.windowDidBecomeKey(Self.key)
        #expect(controller.meterRunning)
        let capture = try #require(world.captures.last)
        #expect(capture.started == 1)
        #expect(capture.selected == [SettingsFixtures.macBook.uid])

        controller.windowDidResignKey(Self.resign)
        #expect(!controller.meterRunning)
        #expect(capture.stops == 1)
    }

    /// Becoming key asks `prepare` once, then follows a load with `status` reads. `prepare` marks a model that is not
    /// installed loading again, so polling it asked every second while the window was open (QA DIAG-5).
    @Test func speechFollowsLoadsWithoutPreparingAgain() async throws {
        let calls = SpeechCalls()
        var sources = Self.sources(FakeWorld())
        sources.fetchSpeech = {
            calls.prepares += 1
            return SpeechServiceStatus(engines: [.ultra: .loading, .parakeetV2: .loading], appleLanguages: [.en])
        }
        sources.readSpeech = {
            calls.reads += 1
            return SpeechServiceStatus(
                engines: [.ultra: .notInstalled, .parakeetV2: .notInstalled], appleLanguages: [.en])
        }
        let controller = SettingsWindowController(sources: sources)
        defer { controller.windowWillClose(Notification(name: NSWindow.willCloseNotification)) }
        controller.windowDidBecomeKey(Self.key)
        try await waitUntil { calls.reads == 1 }
        // Long enough for another round of the once-a-second loop.
        try await Task.sleep(for: .milliseconds(1_500))
        #expect(calls.prepares == 1)
        #expect(calls.reads == 1)
    }

    /// Help › Acknowledgements opens About scrolled to its Acknowledgements section, not at the top (QA DIAG-12).
    @Test func acknowledgementsScrollsAboutToItsSection() async throws {
        let controller = SettingsWindowController(sources: Self.sources(FakeWorld()))
        controller.showAcknowledgements()
        let window = try #require(controller.window)
        defer { window.close() }
        let tabs = try #require(window.contentViewController as? NSTabViewController)
        let about = tabs.tabViewItems[tabs.selectedTabViewItemIndex]
        #expect(about.label == "About")
        #expect(window.title == "About")
        let pane = try #require(about.viewController?.view)
        try await waitUntil { (outermostScrollView(in: pane)?.contentView.bounds.minY ?? 0) > 100 }
    }

    /// Only the Dictation pane draws the meter: Halo › About Halo and Help › Acknowledgements open Settings on About,
    /// and the microphone stays off there (QA DIAG-1).
    @Test func meterRunsOnlyOnTheDictationPane() async throws {
        let world = FakeWorld()
        let controller = SettingsWindowController(sources: Self.sources(world))
        controller.show(tab: "About")
        defer { controller.window?.close() }
        controller.windowDidBecomeKey(Self.key)
        #expect(!controller.meterRunning)
        #expect(world.captures.isEmpty)

        controller.show(tab: "Dictation")
        try await waitUntil { controller.meterRunning }
        let capture = try #require(world.captures.last)

        controller.show(tab: "About")
        try await waitUntil { !controller.meterRunning }
        #expect(capture.stops == 1)
    }

    @Test func meterStopsWhenADictationStarts() async throws {
        let world = FakeWorld()
        let controller = SettingsWindowController(sources: Self.sources(world))
        controller.show()
        defer { controller.window?.close() }
        controller.windowDidBecomeKey(Self.key)
        #expect(controller.meterRunning)
        let capture = try #require(world.captures.last)

        world.running = true
        try await waitUntil { !controller.meterRunning }
        #expect(capture.stops == 1)

        world.running = false
        try await waitUntil { controller.meterRunning }
        #expect(world.captures.count == 2)
        controller.windowWillClose(Notification(name: NSWindow.willCloseNotification))
        #expect(!controller.meterRunning)
    }

    @Test func noMeterBeforeTheTerms() throws {
        let world = FakeWorld()
        world.termsAccepted = false
        let controller = SettingsWindowController(sources: Self.sources(world))
        controller.show()
        defer { controller.window?.close() }
        controller.windowDidBecomeKey(Self.key)
        #expect(!controller.meterRunning)
        #expect(world.captures.isEmpty)
    }

    @Test func noMeterWithoutTheMicrophone() throws {
        let world = FakeWorld()
        world.report = OnboardingFixtures.report(microphone: .denied, trusted: true)
        let controller = SettingsWindowController(sources: Self.sources(world))
        controller.show()
        defer { controller.window?.close() }
        controller.windowDidBecomeKey(Self.key)
        #expect(!controller.meterRunning)
        #expect(world.captures.isEmpty)
    }

    @Test(
        .disabled(if: ProcessInfo.processInfo.environment["HALO_SKIP_CAPTURE_TESTS"] == "1"),
        .timeLimit(.minutes(1)),
        arguments: ["light", "dark"]
    )
    func groundUnderTheToolbar(appearance: String) async throws {
        let name: NSAppearance.Name = appearance == "dark" ? .darkAqua : .aqua
        let window = SettingsFixtures.window(SettingsFixtures.dictation)
        defer { window.close() }
        window.appearance = NSAppearance(named: name)
        window.center()
        window.orderFront(nil)
        try await Task.sleep(for: .seconds(1.5))
        guard let image = try await captureForCheck(window) else { return }
        let bitmap = NSBitmapImageRep(cgImage: image)
        let scale = window.backingScaleFactor
        let x = Int((window.frame.width / 2 * scale).rounded(.down))
        let y = Int((4 * scale).rounded(.down))
        let color = try #require(bitmap.colorAt(x: x, y: y))
        func byte(_ component: CGFloat) -> Int { Int((component * 255).rounded()) }
        let pixel = (byte(color.redComponent), byte(color.greenComponent), byte(color.blueComponent))
        if color.alphaComponent == 0 || pixel == (0, 0, 0) {
            Issue.record("capture is blank; the GUI session must be awake and unlocked")
            return
        }
        let token = HaloTokens.Color.ground.value(for: name)
        let ground = (Int(token >> 16 & 0xff), Int(token >> 8 & 0xff), Int(token & 0xff))
        let matches = abs(pixel.0 - ground.0) <= 2 && abs(pixel.1 - ground.1) <= 2 && abs(pixel.2 - ground.2) <= 2
        #expect(matches, "4 pt below the top \(pixel) is not the ground \(ground) (\(appearance))")
    }
}

@MainActor private func show(_ window: NSWindow) async throws {
    window.orderFront(nil)
    window.contentView?.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(200))
}

/// Counts the Settings window's speech asks.
@MainActor private final class SpeechCalls {
    var prepares = 0
    var reads = 0
}

/// Polls `condition` on the main actor for up to 5 s.
@MainActor private func waitUntil(_ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + waitLimit(.seconds(5))
    while !condition() {
        guard ContinuousClock.now < deadline else {
            Issue.record("condition not met in time")
            return
        }
        try await Task.sleep(for: .milliseconds(10))
    }
}

/// The one scroll view in `view` that sits in no other scroll view.
@MainActor private func outermostScrollView(in view: NSView) -> NSScrollView? {
    func descendants(_ view: NSView) -> [NSView] { view.subviews.flatMap { [$0] + descendants($0) } }
    func nested(_ view: NSView) -> Bool {
        var parent = view.superview
        while let current = parent {
            if current is NSScrollView { return true }
            parent = current.superview
        }
        return false
    }
    let outermost = ([view] + descendants(view)).compactMap { $0 as? NSScrollView }.filter { !nested($0) }
    return outermost.count == 1 ? outermost[0] : nil
}

@MainActor private func axAttribute(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success ? value : nil
}

@MainActor private func namedAXElement(in root: AXUIElement, role: String, name: String) -> AXUIElement? {
    var pending = [root]
    var seen = Set<AXUIElement>()
    while let element = pending.popLast() {
        guard seen.insert(element).inserted else { continue }
        if axAttribute(element, kAXRoleAttribute) as? String == role {
            let attributes =
                role == kAXStaticTextRole
                ? [kAXDescriptionAttribute, kAXTitleAttribute, kAXValueAttribute]
                : [kAXDescriptionAttribute, kAXTitleAttribute]
            if attributes.contains(where: { axAttribute(element, $0) as? String == name }) { return element }
        }
        pending.append(contentsOf: axAttribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? [])
    }
    return nil
}
