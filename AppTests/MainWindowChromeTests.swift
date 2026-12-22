import AppKit
import HaloData
import HaloUI
import SwiftUI
import Testing

@testable import Halo

/// A main window state the chrome is checked in: the empty shipping window, the fixture library (registry with
/// Notes) in Home Timeline, Home List and Trash (add-library-views D15, K2), and Dictations' owner views: the list as
/// the section root, the library's no-match results over it, and a pushed detail (D18). The Calendar section has its
/// own case per `CalendarViewKind` (`calendarGroundSpansWindow`).
enum ChromeCase: String, CaseIterable, Sendable, CustomTestStringConvertible {
    case empty, homeOverview, homeTimeline, homeList, trash, dictationsList
    case dictationsNoMatches, dictationsDetail
    /// People in the native host that Trash and Forget can withdraw, over a library that is not open.
    case people, inbox

    var testDescription: String { rawValue }

    @MainActor var state: LibraryWindowState {
        switch self {
        case .empty: LibraryWindowState()
        case .homeOverview: LibraryFixtures.state(mode: .overview)
        case .homeTimeline: LibraryFixtures.state(mode: .timeline)
        case .homeList: LibraryFixtures.state(mode: .list)
        case .trash: LibraryFixtures.state(destination: .section(.trash), mode: .list)
        case .dictationsList, .dictationsNoMatches, .dictationsDetail:
            DictationsFixtures.windowState(sample)
        case .people, .inbox:
            {
                let section: LibrarySection = self == .people ? .people : .inbox
                var state = LibraryWindowState(registry: .shipping, destination: .section(section))
                state.ownedSections = [section]
                return state
            }()
        }
    }

    /// The owner views the window hosts: Dictations' fixed list and detail, or none.
    @MainActor var ownerView: @MainActor (LibraryItemRef) -> AnyView? {
        switch self {
        case .dictationsList, .dictationsNoMatches, .dictationsDetail:
            LibraryOwnerViews.fixed(DictationsFixtures.state(sample))
        case .empty, .homeOverview, .homeTimeline, .homeList, .trash:
            { _ in nil }
        case .people, .inbox:
            {
                let store = LocalStore(
                    root: FileManager.default.temporaryDirectory.appending(path: "halo-chrome-\(UUID().uuidString)"),
                    keys: MemoryKeyStore())
                return { ref in
                    LibraryOwnerViews.protected(store, ref: ref, admission: nil) {
                        GraphOwnerDirectoryView(store: store, open: { _ in }, create: { _ in })
                    }
                }
            }()
        }
    }

    private var sample: DictationsFixtures.Sample {
        switch self {
        case .dictationsNoMatches: .noMatches
        case .dictationsDetail: .detail
        default: .list
        }
    }
}

/// The main window's chrome as a whole window: the detail runs under the floating sidebar and the toolbar, with no
/// band or divider (fix-main-window-chrome D8, add-library-views D15). Windows come from the factory, so none gets
/// an autosave name.
@Suite @MainActor struct MainWindowChromeTests {
    /// The graph pages' own scroll views sit in a native host below the toolbar, over a ground scroll view.
    @Test(arguments: ChromeCase.allCases.filter { $0 != .people && $0 != .inbox })
    func detailScrollViewSpansWindow(_ chrome: ChromeCase) async throws {
        let window = MainWindowController.makeWindow(state: chrome.state, ownerView: chrome.ownerView)
        defer { window.close() }
        window.orderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(300))

        #expect(window.toolbar != nil)
        #expect(window.styleMask.contains(.fullSizeContentView))
        #expect(window.frameAutosaveName.isEmpty)

        let content = try #require(window.contentView)
        let bounds = content.bounds
        let sidebar = sidebarScrollViews(in: window)
        let all = descendants(of: content).compactMap { $0 as? NSScrollView }
        let detail = all.filter { view in
            !sidebar.contains { $0 === view } && !hasScrollViewAncestor(view)
        }
        let rects = detail.map { $0.convert($0.bounds, to: nil) }
        let found =
            all.map { view in
                let mark = sidebar.contains { $0 === view } ? "sidebar " : ""
                return mark + NSStringFromRect(view.convert(view.bounds, to: nil))
            }
            .joined(separator: ", ")
        let report = "scroll views: [\(found)], bounds \(NSStringFromRect(bounds))"

        #expect(rects.count == 1, "the detail column has \(rects.count) scroll views; \(report)")
        #expect(
            rects.contains {
                abs($0.minX - bounds.minX) <= 0.5 && abs($0.minY - bounds.minY) <= 0.5
                    && abs($0.maxY - bounds.maxY) <= 0.5
            },
            "no detail scroll view runs under the sidebar at full height; \(report)"
        )
        #expect(
            rects.allSatisfy { abs($0.maxY - bounds.maxY) <= 0.5 },
            "a detail scroll view stops below the toolbar; \(report)"
        )
    }

    /// Calendar's views share one ground scroll view that runs under the sidebar and the toolbar; the grid's own
    /// scroll views sit inside it.
    @Test(arguments: CalendarViewKind.allCases)
    func calendarGroundSpansWindow(_ view: CalendarViewKind) async throws {
        let calendar = CalendarSectionHarness()
        let model = LibraryWindowModel(store: nil, defaults: LibraryTestStore.defaults())
        let controller = MainWindowController(model: model, calendar: calendar.section)
        let window = controller.window
        window.setFrameAutosaveName("")
        defer { window.close() }
        calendar.section.showView(view)
        model.state.select(.section(.calendar))
        window.orderFront(nil)
        let content = try #require(window.contentView)
        let sidebar = sidebarScrollViews(in: window)
        #expect(
            await eventually {
                content.layoutSubtreeIfNeeded()
                return descendants(of: content).compactMap { $0 as? NSScrollView }.contains { scroll in
                    let frame = scroll.convert(scroll.bounds, to: nil)
                    return !sidebar.contains { $0 === scroll } && abs(frame.minX - content.bounds.minX) <= 0.5
                        && abs(frame.minY - content.bounds.minY) <= 0.5
                        && abs(frame.maxY - content.bounds.maxY) <= 0.5
                }
            }, "no scroll view of \(view) fills the column")
    }

    @Test(
        .disabled(if: ProcessInfo.processInfo.environment["HALO_SKIP_CAPTURE_TESTS"] == "1"),
        .timeLimit(.minutes(1)),
        arguments: ChromeCase.allCases, ["light", "dark"]
    )
    func toolbarRegionMatchesDetail(_ chrome: ChromeCase, appearance: String) async throws {
        let name: NSAppearance.Name = appearance == "dark" ? .darkAqua : .aqua
        let window = MainWindowController.makeWindow(state: chrome.state, ownerView: chrome.ownerView)
        defer { window.close() }
        window.appearance = NSAppearance(named: name)
        window.center()
        let image: CGImage
        if #available(macOS 27, *) {
            // macOS 27 draws its own toolbar band and hairline in every window that is not key, a plain SwiftUI one
            // included, and only a window-level override hides it (support-macos-27-3 D2). The key window has none, but
            // the band outlasts the moment it becomes key, so a capture counts only if the window stayed key from
            // before the wait until after the capture; a mismatch then always fails.
            var resigned = false
            let observer = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification, object: window, queue: nil
            ) { _ in MainActor.assumeIsolated { resigned = true } }
            defer { NotificationCenter.default.removeObserver(observer) }
            var keyed: CGImage?
            for _ in 0..<3 where keyed == nil {
                window.makeKeyAndOrderFront(nil)
                try #require(await eventually { window.isKeyWindow }, "the window is not key")
                resigned = false
                try await Task.sleep(for: .seconds(1.5))
                guard let captured = try await captureForCheck(window) else { return }
                if window.isKeyWindow && !resigned { keyed = captured }
            }
            image = try #require(keyed, "the window kept losing the keyboard\n\(TestHostFocus.focusTrace)")
        } else {
            window.orderFront(nil)
            try await Task.sleep(for: .seconds(1.5))
            guard let captured = try await captureForCheck(window) else { return }
            image = captured
        }
        let bitmap = NSBitmapImageRep(cgImage: image)
        let label = "\(chrome.rawValue), \(appearance)"

        let scale = window.backingScaleFactor
        let width = window.frame.width
        let toolbarHeight = window.frame.height - window.contentLayoutRect.height
        let inset = HaloTokens.Layout.contentInset
        let sidebarMaxX = try #require(
            sidebarScrollViews(in: window).map { $0.convert($0.bounds, to: nil).maxX }.max(),
            "no sidebar scroll view found"
        )
        // Points to pixels. colorAt(x:y:) has a top-left origin, so y is measured down from the window's top edge.
        func px(_ points: CGFloat) -> Int { Int((points * scale).rounded(.down)) }

        // The column runs clear of the trailing toolbar items (the search field, its glass and any buttons before
        // it), 2 insets before them.
        let items = toolbarItemFrames(in: window)
        let trailingItems = items.map(\.minX).filter { $0 > width / 2 }
        #expect(!trailingItems.isEmpty, "no trailing toolbar item found")
        let trailingX = min(width, trailingItems.min() ?? width) - 2 * inset
        let columnX = px(trailingX)
        let rowEndX = px(trailingX)
        var samples: [(check: String, x: Int, y: Int)] = []
        // A control the column crosses (Home's mode picker, whose selected List segment is now its last) is a control
        // on the ground, not the ground: its frame and glass are skipped.
        let controls = items.map { $0.insetBy(dx: -4, dy: -4) }
        for y in px(6)...px(toolbarHeight + 24) {
            let point = CGPoint(x: CGFloat(columnX) / scale, y: window.frame.height - CGFloat(y) / scale)
            if !controls.contains(where: { $0.contains(point) }) { samples.append(("column", columnX, y)) }
        }
        for x in px(sidebarMaxX + 2)...rowEndX { samples.append(("row", x, px(6))) }
        let cornerRows = Array(px(6)...px(14)) + Array(px(toolbarHeight - 4)...px(toolbarHeight + 24))
        for x in px(sidebarMaxX + 2)...px(sidebarMaxX + 6) {
            for y in cornerRows { samples.append(("corner", x, y)) }
        }
        let colors = samples.map { rgba(bitmap, $0.x, $0.y) }
        let body = rgba(bitmap, columnX, px(toolbarHeight + 120))

        let pixels = colors + [body]
        if pixels.allSatisfy({ $0.a == 0 }) || pixels.allSatisfy(isBlack) || isBlack(body) {
            Issue.record("capture is blank; the GUI session must be awake and unlocked")
            return
        }

        // The pixel just outside the rounded top-left corner: transparent, since the capture has no shadow.
        let outside = rgba(bitmap, 0, 0)
        if outside.a != 0 {
            Issue.record("the capture has the window shadow: alpha \(outside.a) outside the corner (\(label))")
        }

        // The detail ground is the reference: rows and controls may sit on the body, so the token is compared.
        let token = HaloTokens.Color.ground.value(for: name)
        let ground = RGBA(r: Int(token >> 16 & 0xff), g: Int(token >> 8 & 0xff), b: Int(token & 0xff), a: 255)
        for (sample, color) in zip(samples, colors) where !color.matches(ground, within: 8) {
            let saved = save(image, "chrome-\(chrome.rawValue)-\(appearance)")
            Issue.record(
                """
                \(sample.check) check failed (\(label)) at \(sample.x), \(sample.y) px: \(color.hex), \
                ground \(ground.hex); capture \(saved)
                """
            )
            return
        }
    }

    /// K8: a pushed item puts its title in the window toolbar and shows the toolbar back button; Back restores the
    /// section's title.
    @Test func pushedItemShowsTitleAndBackButton() async throws {
        let model = LibraryWindowModel(
            store: nil, registry: LibraryFixtures.registry, defaults: LibraryTestStore.defaults())
        model.state = LibraryFixtures.state()
        // The library's own item view (D3), with no owner for Dictations.
        model.state.ownedSections = []
        let controller = MainWindowController(model: model)
        let window = controller.window
        defer { window.close() }
        window.orderFront(nil)
        try await waitUntil { window.title == "Home" }
        #expect(backButton(in: window) == nil, "a back button at the stack root; \(toolbarReport(window))")

        let rootItems = toolbarReport(window)
        model.state.open(.item(.dictation, "dictation-1"))
        try await waitUntil { window.title == "Dictation" }
        #expect(window.title == "Dictation", "title \(window.title), path \(model.state.path); root \(rootItems)")
        #expect(window.subtitle.contains("2026"), "subtitle \(window.subtitle)")
        try await waitUntil { backButton(in: window) != nil }
        if backButton(in: window) == nil { Issue.record("no back button; \(toolbarReport(window))") }

        controller.libraryBack(nil)
        try await waitUntil { window.title == "Home" }
        #expect(model.state.path.isEmpty)
    }
}

/// The window frames of the toolbar's item views and search fields, in window coordinates.
@MainActor private func toolbarItemFrames(in window: NSWindow) -> [CGRect] {
    let frameViews = window.contentView?.superview.map(descendants(of:)) ?? []
    let content = window.contentView
    let toolbarHeight = window.frame.height - window.contentLayoutRect.height
    let views =
        frameViews.filter { view in
            guard view.window === window, !(content.map { view.isDescendant(of: $0) } ?? true) else { return false }
            return view is NSControl
        }
        + (window.toolbar?.items ?? []).compactMap { $0.view }.filter { $0.window === window }
    return views.map { $0.convert($0.bounds, to: nil) }
        .filter { $0.width > 0 && $0.height > 0 && $0.minY >= window.frame.height - toolbarHeight - 1 }
}

/// The toolbar's back button: the navigation stack's back item, shown and enabled.
@MainActor private func backButton(in window: NSWindow) -> NSToolbarItem? {
    (window.toolbar?.items ?? []).first { item in
        item.itemIdentifier.rawValue.hasSuffix("navigationStack.back") && !item.isHidden && item.isEnabled
    }
}

@MainActor private func toolbarReport(_ window: NSWindow) -> String {
    let items = (window.toolbar?.items ?? []).map { item in
        "\(item.itemIdentifier.rawValue)[\(item.label) hidden \(item.isHidden) enabled \(item.isEnabled)]"
    }
    let buttons = (window.contentView?.superview.map(descendants(of:)) ?? [])
        .filter { $0.accessibilityRole() == .button }
        .map { "\(type(of: $0))(\($0.accessibilityLabel() ?? "-"), \($0.accessibilityTitle() ?? "-"))" }
    return "items \(items), buttons \(buttons)"
}

/// Writes a failing capture to the temporary directory for review and returns its path.
private func save(_ image: CGImage, _ name: String) -> String {
    let url = FileManager.default.temporaryDirectory.appending(path: "\(name).png")
    let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    try? data?.write(to: url)
    return url.path
}

/// A pixel's 8-bit channels as the capture stores them. colorAt(x:y:) reports the image's sRGB values in a Generic
/// RGB color, so the components are read as they are, never through usingColorSpace (design.md D7 "Colors").
private struct RGBA {
    let r: Int
    let g: Int
    let b: Int
    let a: Int

    var hex: String { String(format: "#%02x%02x%02x", r, g, b) }

    func matches(_ other: RGBA, within tolerance: Int) -> Bool {
        abs(r - other.r) <= tolerance && abs(g - other.g) <= tolerance && abs(b - other.b) <= tolerance
    }
}

private func rgba(_ bitmap: NSBitmapImageRep, _ x: Int, _ y: Int) -> RGBA {
    guard let color = bitmap.colorAt(x: x, y: y) else { return RGBA(r: 0, g: 0, b: 0, a: 0) }
    func byte(_ component: CGFloat) -> Int { Int((component * 255).rounded()) }
    return RGBA(
        r: byte(color.redComponent),
        g: byte(color.greenComponent),
        b: byte(color.blueComponent),
        a: byte(color.alphaComponent)
    )
}

private func isBlack(_ color: RGBA) -> Bool { color.r == 0 && color.g == 0 && color.b == 0 }

@MainActor private func descendants(of view: NSView) -> [NSView] {
    view.subviews.flatMap { [$0] + descendants(of: $0) }
}

@MainActor private func hasScrollViewAncestor(_ view: NSView) -> Bool {
    var parent = view.superview
    while let current = parent {
        if current is NSScrollView { return true }
        parent = current.superview
    }
    return false
}

/// The sidebar's scroll views: those under the first arranged subview of the first split view in the content view
/// (D8).
@MainActor private func sidebarScrollViews(in window: NSWindow) -> [NSScrollView] {
    guard let content = window.contentView else { return [] }
    let all = descendants(of: content)
    guard let split = all.lazy.compactMap({ $0 as? NSSplitView }).first, let column = split.arrangedSubviews.first
    else { return [] }
    return all.compactMap { $0 as? NSScrollView }.filter { $0.isDescendant(of: column) }
}
