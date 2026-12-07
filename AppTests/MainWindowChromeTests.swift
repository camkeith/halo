import AppKit
import HaloUI
import Testing

@testable import Halo

/// The main window's chrome as a whole window: the detail runs under the floating sidebar and the toolbar, with no
/// band or divider (fix-main-window-chrome D8). Windows come from the factory, so none gets an autosave name.
@Suite @MainActor struct MainWindowChromeTests {
    @Test func detailScrollViewSpansWindow() async throws {
        let window = MainWindowController.makeWindow()
        defer { window.close() }
        window.orderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(200))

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

        #expect(!rects.isEmpty, "no detail scroll view; \(report)")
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

    @Test(
        .disabled(if: ProcessInfo.processInfo.environment["HALO_SKIP_CAPTURE_TESTS"] == "1"),
        .timeLimit(.minutes(1)),
        arguments: ["light", "dark"]
    )
    func toolbarRegionMatchesDetail(appearance: String) async throws {
        let name: NSAppearance.Name = appearance == "dark" ? .darkAqua : .aqua
        let window = MainWindowController.makeWindow()
        defer { window.close() }
        window.appearance = NSAppearance(named: name)
        window.center()
        window.orderFront(nil)
        try await Task.sleep(for: .seconds(1.5))
        let image = try await WindowSnapshot.capture(window)
        let bitmap = NSBitmapImageRep(cgImage: image)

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

        let columnX = px(width - 2 * inset)
        var samples: [(check: String, x: Int, y: Int)] = []
        for y in px(6)...px(toolbarHeight + 24) { samples.append(("column", columnX, y)) }
        for x in px(sidebarMaxX + 2)...columnX { samples.append(("row", x, px(6))) }
        let cornerRows = Array(px(6)...px(14)) + Array(px(toolbarHeight - 4)...px(toolbarHeight + 24))
        for x in px(sidebarMaxX + 2)...px(sidebarMaxX + 6) {
            for y in cornerRows { samples.append(("corner", x, y)) }
        }
        let reference = rgba(bitmap, columnX, px(toolbarHeight + 120))
        let colors = samples.map { rgba(bitmap, $0.x, $0.y) }

        let pixels = colors + [reference]
        if pixels.allSatisfy({ $0.a == 0 }) || pixels.allSatisfy(isBlack) || isBlack(reference) {
            Issue.record("capture is blank; the GUI session must be awake and unlocked")
            return
        }

        // The pixel just outside the rounded top-left corner: transparent, since the capture has no shadow.
        let outside = rgba(bitmap, 0, 0)
        if outside.a != 0 {
            Issue.record("the capture has the window shadow: alpha \(outside.a) outside the corner (\(appearance))")
        }

        let token = HaloTokens.Color.ground.value(for: name)
        let ground = RGBA(r: Int(token >> 16 & 0xff), g: Int(token >> 8 & 0xff), b: Int(token & 0xff), a: 255)
        if !reference.matches(ground, within: 2) {
            Issue.record("body \(reference.hex) is not the ground token \(ground.hex) (\(appearance))")
        }

        for (sample, color) in zip(samples, colors) where !color.matches(reference, within: 6) {
            Issue.record(
                """
                \(sample.check) check failed (\(appearance)) at \(sample.x), \(sample.y) px: \(color.hex), \
                body \(reference.hex)
                """
            )
            return
        }
    }
}

/// The Dictations section's three columns: the content column has its own toolbar section, so AppKit draws no hard
/// scroll-edge pocket (a band with a hairline) across the list and the detail (add-dictation-history "Snapshot
/// review").
@Suite @MainActor struct DictationsChromeTests {
    @Test func toolbarSplitsAtTheList() async throws {
        let window = DictationsFixtures.window(.detail)
        defer { window.close() }
        window.orderFront(nil)
        try await Task.sleep(for: .milliseconds(500))

        let items = window.toolbar?.items ?? []
        let dividers = items.compactMap { ($0 as? NSTrackingSeparatorToolbarItem)?.dividerIndex }
        #expect(dividers == [0, 1], "items: \(items.map(\.itemIdentifier.rawValue))")
    }

    /// SwiftUI rebuilds the toolbar when the section changes; the separator leaves with the list and comes back.
    @Test func separatorFollowsSectionSwitches() async throws {
        let navigation = MainWindowNavigation(section: .dictations)
        let state = DictationsFixtures.state(.list)
        let window = MainWindowController.makeWindow(
            navigation: navigation,
            dictations: DictationsColumns {
                DictationListView(state: state, actions: DictationsActions())
            } detail: {
                DictationNoSelectionView()
            })
        defer { window.close() }
        window.orderFront(nil)
        func dividers() async throws -> [Int] {
            try await Task.sleep(for: .milliseconds(500))
            return (window.toolbar?.items ?? []).compactMap { ($0 as? NSTrackingSeparatorToolbarItem)?.dividerIndex }
        }

        #expect(try await dividers() == [0, 1])
        navigation.section = .home
        #expect(try await dividers() == [0])
        navigation.section = .dictations
        #expect(try await dividers() == [0, 1])
        navigation.section = .notes
        #expect(try await dividers() == [0])
    }

    @Test(
        .disabled(if: ProcessInfo.processInfo.environment["HALO_SKIP_CAPTURE_TESTS"] == "1"),
        .timeLimit(.minutes(1)),
        arguments: ["light", "dark"], ["detail", "no-matches"]
    )
    func toolbarRegionIsGround(appearance: String, sample: String) async throws {
        let name: NSAppearance.Name = appearance == "dark" ? .darkAqua : .aqua
        // With no row shown (no matches) the detail column is DictationNoSelectionView, which must also own a scroll
        // view. The states with no list at all fill the section in the two-column form instead.
        let window = DictationsFixtures.window(sample == "no-matches" ? .noMatches : .detail)
        defer { window.close() }
        window.appearance = NSAppearance(named: name)
        window.center()
        window.orderFront(nil)
        try await Task.sleep(for: .seconds(1.5))
        let image = try await WindowSnapshot.capture(window)
        let bitmap = NSBitmapImageRep(cgImage: image)

        let scale = window.backingScaleFactor
        let toolbarHeight = window.frame.height - window.contentLayoutRect.height
        let content = try #require(window.contentView)
        let sidebarMaxX = try #require(
            sidebarScrollViews(in: window).map { $0.convert($0.bounds, to: nil).maxX }.max(),
            "no sidebar scroll view found"
        )
        let split = try #require(
            descendants(of: content).compactMap { $0 as? NSSplitView }.first { $0.arrangedSubviews.count == 3 },
            "no three-column split view found"
        )
        let detailColumn = split.arrangedSubviews[2]
        let detailMinX = detailColumn.convert(detailColumn.bounds, to: nil).minX
        func px(_ points: CGFloat) -> Int { Int((points * scale).rounded(.down)) }

        // Down each column from the top edge to just under the toolbar, and along the toolbar's bottom edge, where
        // the hard pocket drew its hairline. The search field sits farther right, over the detail.
        let gap: CGFloat = 8
        var samples: [(check: String, x: Int, y: Int)] = []
        for y in px(6)...px(toolbarHeight + 4) {
            samples.append(("list column", px(sidebarMaxX + gap), y))
            samples.append(("detail column", px(detailMinX + gap), y))
        }
        for y in px(toolbarHeight - 2)...px(toolbarHeight + 2) {
            for x in px(sidebarMaxX + gap)...px(detailMinX - gap) { samples.append(("list edge", x, y)) }
            for x in px(detailMinX + gap)...px(detailMinX + 120) { samples.append(("detail edge", x, y)) }
        }
        let colors = samples.map { rgba(bitmap, $0.x, $0.y) }
        if colors.allSatisfy({ $0.a == 0 }) || colors.allSatisfy(isBlack) {
            Issue.record("capture is blank; the GUI session must be awake and unlocked")
            return
        }

        let token = HaloTokens.Color.ground.value(for: name)
        let ground = RGBA(r: Int(token >> 16 & 0xff), g: Int(token >> 8 & 0xff), b: Int(token & 0xff), a: 255)
        for (check, color) in zip(samples, colors) where !color.matches(ground, within: 6) {
            Issue.record(
                "\(check.check) (\(appearance), \(sample)) at \(check.x), \(check.y) px: \(color.hex), ground \(ground.hex)"
            )
            return
        }
    }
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
