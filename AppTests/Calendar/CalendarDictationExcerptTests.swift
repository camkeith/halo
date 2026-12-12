import AppKit
import HaloCore
import HaloData
import HaloUI
import SwiftUI
import Synchronization
import Testing
import Vision

@testable import Halo

@MainActor @Suite(.serialized) struct CalendarDictationExcerptTests {
    @Test(arguments: [false, true], [false, true])
    func anOpenSingletonReadsTheFullAuthoritativeText(corrected: Bool, undone: Bool) async throws {
        let fixture = try await Fixture.make(corrected: corrected, undone: undone)
        defer { fixture.close() }
        fixture.mount()
        try #require(await eventually { fixture.excerpt.text == fixture.fullText })
        #expect(fixture.reader.calls.withLock { $0 } == [fixture.id])
        #expect(fixture.fullText.count > 200)
        #expect(fixture.model.haloItems.first?.title.count == 200)
        await fixture.store.store.close()
    }

    @Test func targetAssignmentAfterAppearanceStartsTheRead() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.close() }
        fixture.mount(open: false)
        for _ in 0..<20 { await Task.yield() }
        #expect(fixture.reader.calls.withLock { $0 }.isEmpty)
        fixture.model.openPopover = .halo(.dictation, fixture.id)
        #expect(await eventually { fixture.excerpt.text == fixture.fullText })
        #expect(fixture.reader.calls.withLock { $0 } == [fixture.id])
        await fixture.store.store.close()
    }

    @Test func aSuccessfulSourceRefreshRereadsAnIdenticalGridPrefix() async throws {
        let fixture = try await Fixture.make(corrected: true)
        defer { fixture.close() }
        fixture.mount()
        try #require(await eventually { fixture.excerpt.text == fixture.fullText })
        let originalItems = fixture.model.haloItems
        let replacement = String(repeating: "corrected ", count: 120) + "new final sentence"
        try await fixture.store.store.setCorrectedText(id: fixture.id, text: replacement)
        await fixture.model.reloadHaloItems()
        #expect(fixture.model.haloItems == originalItems)
        #expect(await eventually { fixture.excerpt.text == replacement })
        #expect(fixture.reader.calls.withLock { $0 } == [fixture.id, fixture.id])
        await fixture.store.store.close()
    }

    enum Ineligible: CaseIterable { case closed, grouped }

    @Test(arguments: Ineligible.allCases)
    func closedAndGroupedPresentationsDoNotReadFullText(reason: Ineligible) async throws {
        let fixture = try await Fixture.make()
        defer { fixture.close() }
        if reason == .grouped {
            _ = try await fixture.store.store.insertDictation(
                rawText: "Other words", cleanedText: nil, bundleID: nil, createdAt: FakeCalendar.date(9, 10, 1))
            await fixture.model.reloadHaloItems()
        }
        fixture.mount(open: reason != .closed)
        for _ in 0..<30 { await Task.yield() }
        #expect(fixture.reader.calls.withLock { $0 }.isEmpty && fixture.excerpt.text == nil)
        await fixture.store.store.close()
    }

    enum Stale: CaseIterable { case deleted, closed, replaced, disappeared, grouped }

    @Test(arguments: Stale.allCases)
    func aLateReadCannotRevealTextAfterItsPresentationExpires(reason: Stale) async throws {
        let fixture = try await Fixture.make()
        defer { fixture.close() }
        let reader = HeldReader()
        fixture.mount(read: { await reader.read($0) })
        try #require(await eventually { reader.calls.withLock { $0 } == [fixture.id] })
        switch reason {
        case .deleted:
            try await fixture.store.store.deleteDictation(id: fixture.id)
            await fixture.model.reloadHaloItems()
        case .closed: fixture.model.openPopover = nil
        case .replaced: fixture.model.openPopover = .halo(.dictation, "replacement")
        case .disappeared: fixture.host.rootView = AnyView(EmptyView())
        case .grouped:
            _ = try await fixture.store.store.insertDictation(
                rawText: "Other words", cleanedText: nil, bundleID: nil, createdAt: FakeCalendar.date(9, 10, 1))
            await fixture.model.reloadHaloItems()
        }
        for _ in 0..<20 { await Task.yield() }
        reader.completeFirst("Expired full transcript")
        for _ in 0..<30 { await Task.yield() }
        #expect(fixture.excerpt.text == nil)
        #expect(reader.calls.withLock { $0 } == [fixture.id])
        await fixture.store.store.close()
    }

    @Test func anOlderRefreshCannotReplaceNewerWords() async throws {
        let fixture = try await Fixture.make(corrected: true)
        defer { fixture.close() }
        let reader = HeldReader()
        fixture.mount(read: { await reader.read($0) })
        try #require(await eventually { reader.calls.withLock { $0 }.count == 1 })
        let replacement = String(repeating: "corrected ", count: 120) + "new final sentence"
        try await fixture.store.store.setCorrectedText(id: fixture.id, text: replacement)
        await fixture.model.reloadHaloItems()
        try #require(await eventually { reader.calls.withLock { $0 }.count == 2 })
        reader.completeLast(replacement)
        try #require(await eventually { fixture.excerpt.text == replacement })
        reader.completeFirst(fixture.fullText)
        for _ in 0..<30 { await Task.yield() }
        #expect(fixture.excerpt.text == replacement)
        await fixture.store.store.close()
    }

    @Test func aFailedSourceReadDoesNotRefreshTheTranscript() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.close() }
        fixture.mount()
        try #require(await eventually { fixture.excerpt.text == fixture.fullText })
        await fixture.store.store.close()
        await fixture.model.reloadHaloItems()
        for _ in 0..<30 { await Task.yield() }
        #expect(fixture.excerpt.text == fixture.fullText)
        #expect(fixture.reader.calls.withLock { $0 } == [fixture.id])
    }

    @Test func geometryChangesReflowWithoutAnotherRead() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.close() }
        fixture.mount()
        try #require(await eventually { fixture.excerpt.text == fixture.fullText })
        try #require(
            await eventually {
                fixture.host.layoutSubtreeIfNeeded()
                return fixture.excerpt.width == 288
            })
        let wide = fixture.excerpt.displayedText
        fixture.window.setContentSize(NSSize(width: 240, height: 240))
        try #require(
            await eventually {
                fixture.host.layoutSubtreeIfNeeded()
                return fixture.excerpt.width == 208
            })
        #expect(fixture.excerpt.displayedText.count < wide.count)
        #expect(fixture.reader.calls.withLock { $0 } == [fixture.id])
        await fixture.store.store.close()
    }

    @Test func anUntranscribedItemDoesNotReadWords() async throws {
        let date = FakeCalendar.date(9, 10)
        let item = CalendarHaloItem(
            id: "audio", kind: .dictation, start: date, end: date, title: "Audio", state: .untranscribed)
        let model = CalendarModelHarness(haloSources: [CalendarFixtureSource(kind: .dictation, items: [item])]).model
        try #require(await eventually { model.haloItems.count == 1 })
        model.openPopover = .halo(.dictation, item.id)
        let reader = HeldReader()
        let state = CalendarDictationExcerptState()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 240), styleMask: .borderless, backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(
            rootView: CalendarDictationDetails(
                model: model, id: item.id, calendar: .current, router: nil, readText: { await reader.read($0) },
                excerpt: state
            ) {})
        window.contentView = host
        defer { window.close() }
        for _ in 0..<30 { await Task.yield() }
        #expect(reader.calls.withLock { $0 }.isEmpty && state.text == nil)
    }

    @Test func theRealFactoryRendersThreeLinesBeyondTheGridPreview() async throws {
        let store = try await LibraryTestStore()
        defer { store.remove() }
        let id = try await store.store.insertDictation(
            rawText: "Raw words", cleanedText: "Cleaned words", bundleID: nil, createdAt: FakeCalendar.date(9, 10))
        let full = String(repeating: "fit ", count: 200)
        try await store.store.setCorrectedText(id: id, text: full)
        let harness = CalendarModelHarness()
        let popover = OffscreenPopover()
        popover.child.appearance = NSAppearance(named: .aqua)
        let library = LibraryWindowModel(store: store.store, defaults: LibraryTestStore.defaults())
        let section = AppDelegate.makeCalendarSection(
            library: library, service: harness.service,
            settingsStore: CalendarSettingsStore(defaults: LibraryTestStore.defaults()),
            clock: FakeCalendarClock(now: FakeCalendar.date(9, 11)), baseCalendar: .current, localStore: store.store,
            history: nil, popover: popover)
        section.setVisible(true)
        section.setWindowVisible(true)
        try #require(await eventually { section.model.haloItems.map(\.id) == [id] })
        let item = try #require(section.model.haloItems.first)
        #expect(item.title.count == 200 && full.count > 200)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 480), styleMask: .titled, backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        let anchor = NSView(frame: NSRect(x: 100, y: 200, width: 24, height: 28))
        try #require(window.contentView).addSubview(anchor)
        defer {
            section.popovers.dismissGridPopovers()
            window.close()
            popover.child.close()
        }
        section.popovers.openDictation(item, in: section.model, calendar: section.calendar, at: anchor)
        try #require(popover.isShown)
        let body = try #require(popover.child.contentView)
        var caption: [VNRecognizedTextObservation] = []
        var captured: CGImage?
        var recognized: [String] = []
        let rendered = await eventually {
            body.layoutSubtreeIfNeeded()
            guard let bitmap = body.bitmapImageRepForCachingDisplay(in: body.bounds) else { return false }
            body.cacheDisplay(in: body.bounds, to: bitmap)
            guard let image = bitmap.cgImage,
                let opaque = CGContext(
                    data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { return false }
            let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            opaque.setFillColor(CGColor(gray: 1, alpha: 1))
            opaque.fill(bounds)
            opaque.draw(image, in: bounds)
            guard let image = opaque.makeImage() else { return false }
            let recognition = VNRecognizeTextRequest()
            recognition.usesLanguageCorrection = false
            do { try VNImageRequestHandler(cgImage: image).perform([recognition]) } catch { return false }
            recognized = (recognition.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            caption = (recognition.results ?? []).filter {
                let text = $0.topCandidates(1).first?.string.lowercased() ?? ""
                return text.contains("fit") || text.contains("tit")
            }
            captured = image
            let last = caption.min { $0.boundingBox.midY < $1.boundingBox.midY }
            return caption.count == 3 && (last?.boundingBox.width ?? 0) * body.bounds.width >= 216
        }
        let image = try #require(captured)
        if let path = ProcessInfo.processInfo.environment["HALO_EXCERPT_SNAPSHOT"] {
            try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
                .write(to: URL(filePath: path))
        }
        if !rendered { print("Factory excerpt recognition: ", recognized) }
        try #require(rendered)
        let union = caption.reduce(CGRect.null) { $0.union($1.boundingBox) }
        let scale = CGFloat(image.width) / body.bounds.width
        #expect(union.height * CGFloat(image.height) / scale <= 45.5)
        #expect(caption.allSatisfy { $0.boundingBox.width * CGFloat(image.width) / scale <= 288.5 })
        if let path = ProcessInfo.processInfo.environment["HALO_EXCERPT_SNAPSHOT"] {
            try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])).write(
                to: URL(filePath: path))
        }
        #expect(!window.isVisible && !popover.child.isVisible)
        await store.store.close()
    }

    @MainActor private final class Fixture {
        let store: LibraryTestStore
        let id: String
        let fullText: String
        let model: CalendarModel
        let reader: Reader
        let excerpt = CalendarDictationExcerptState()
        let window: NSWindow
        let host: NSHostingView<AnyView>
        var closes = 0

        static func make(corrected: Bool = false, undone: Bool = false) async throws -> Fixture {
            let store = try await LibraryTestStore()
            let raw = String(repeating: "raw words ", count: 120) + "raw final sentence"
            let cleaned = String(repeating: "cleaned words ", count: 120) + "cleaned final sentence"
            let id = try await store.store.insertDictation(
                rawText: raw, cleanedText: cleaned, bundleID: nil, createdAt: FakeCalendar.date(9, 10))
            try await store.store.setAIEditUndone(id: id, undone)
            if corrected {
                try await store.store.setCorrectedText(
                    id: id, text: String(repeating: "corrected ", count: 120) + "old final sentence")
            }
            let full = try #require(try await store.store.dictation(id: id)?.shownText)
            let model = CalendarModelHarness(haloSources: [DictationCalendarSource(store: store.store, history: nil)])
                .model
            try #require(await eventually { model.haloItems.map(\.id) == [id] })
            return Fixture(store: store, id: id, fullText: full, model: model)
        }

        private init(store: LibraryTestStore, id: String, fullText: String, model: CalendarModel) {
            self.store = store
            self.id = id
            self.fullText = fullText
            self.model = model
            reader = Reader(store.store)
            window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 320, height: 240), styleMask: .titled, backing: .buffered,
                defer: false)
            window.isReleasedWhenClosed = false
            host = NSHostingView(rootView: AnyView(EmptyView()))
            window.contentView = host
        }

        func mount(open: Bool = true, read: CalendarDictationTextReader? = nil) {
            model.openPopover = open ? .halo(.dictation, id) : nil
            host.rootView = AnyView(
                CalendarDictationDetails(
                    model: model, id: id, calendar: .current, router: CalendarFixtureRouter(),
                    readText: read ?? { [reader] in try await reader.read($0) }, excerpt: excerpt
                ) { self.closes += 1 })
            host.layoutSubtreeIfNeeded()
        }

        func close() {
            host.rootView = AnyView(EmptyView())
            window.close()
            store.remove()
        }
    }

    private nonisolated final class Reader: Sendable {
        let store: LocalStore
        let calls = Mutex<[String]>([])
        init(_ store: LocalStore) { self.store = store }
        func read(_ id: String) async throws -> String? {
            calls.withLock { $0.append(id) }
            return try await store.dictationTexts(ids: [id])[id]
        }
    }

    private nonisolated final class HeldReader: Sendable {
        let calls = Mutex<[String]>([])
        private let pending = Mutex<[CheckedContinuation<String?, Never>]>([])
        func read(_ id: String) async -> String? {
            return await withCheckedContinuation { continuation in
                pending.withLock { $0.append(continuation) }
                calls.withLock { $0.append(id) }
            }
        }
        func completeFirst(_ text: String) { pending.withLock { $0.removeFirst() }.resume(returning: text) }
        func completeLast(_ text: String) { pending.withLock { $0.removeLast() }.resume(returning: text) }
    }

    @MainActor private final class OffscreenPopover: NSPopover {
        private var presented = false
        let child: NSWindow = {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 320, height: 360), styleMask: .borderless, backing: .buffered,
                defer: false)
            window.isReleasedWhenClosed = false
            return window
        }()
        override var isShown: Bool { presented }
        override func show(relativeTo positioningRect: NSRect, of positioningView: NSView, preferredEdge: NSRectEdge) {
            child.contentView = contentViewController?.view
            presented = true
        }
        override func close() {
            guard presented else { return }
            presented = false
            child.contentView = nil
            delegate?.popoverDidClose?(Notification(name: NSPopover.didCloseNotification, object: self))
        }
    }
}
