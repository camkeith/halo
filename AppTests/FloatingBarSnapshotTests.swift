#if DEBUG
    import AppKit
    import HaloUI
    import Testing

    @testable import Halo

    @Suite(.serialized) @MainActor struct FloatingBarSnapshotTests {
        @Test(
            .disabled(if: ProcessInfo.processInfo.environment["HALO_SKIP_CAPTURE_TESTS"] == "1"),
            .timeLimit(.minutes(1)), arguments: ["light", "dark"]
        )
        func longNoticeCopyIsVisible(appearance: String) async throws {
            let dark = appearance == "dark"
            let window = FloatingBarFixtures.window(.noticeD5Word)
            defer { WindowSnapshot.dismiss(window) }
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.center()
            // Like the live bar, the notice must be readable without taking key focus.
            window.orderFrontRegardless()
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            try await Task.sleep(for: .seconds(1.5))

            try #require(window.isVisible && !window.isKeyWindow)
            guard let image = try await captureForCheck(window) else { return }
            let bitmap = NSBitmapImageRep(cgImage: image)
            let scale = window.backingScaleFactor
            // The fixture centers the 320 pt card with 40 pt margins. The 224 pt copy column starts 48 pt
            // inside the card. Exclude the icons, rounded edges, title bar and shadow from the sample.
            let textX = Int((40 + 48) * scale)
            let textWidth = Int(224 * scale)
            let contentHeight = try #require(window.contentView?.bounds.height)
            let minY = bitmap.pixelsHigh - Int((contentHeight - 46) * scale)
            let maxY = bitmap.pixelsHigh - Int(46 * scale)
            try #require(minY >= 0 && minY < maxY && maxY <= bitmap.pixelsHigh)
            try #require(textX + textWidth <= bitmap.pixelsWide)
            var strongPixels = 0
            for y in minY..<maxY {
                for x in textX..<(textX + textWidth) {
                    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                        color.alphaComponent > 0.95
                    else { continue }
                    let luma =
                        0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent
                    if dark ? luma > 0.55 : luma < 0.48 { strongPixels += 1 }
                }
            }
            #expect(
                strongPixels > Int(80 * scale * scale),
                "Notice copy is washed out (\(appearance)): \(strongPixels) strong pixels")
        }

        /// Issue #118: the meeting bar in the production `FloatingBarPanel` (non-key, as in use) keeps its label and
        /// timer at 4.5:1 or better in either appearance over a light or a dark window. With SwiftUI glass, a light
        /// bar over a dark window measured 2.60:1 and 2.05:1.
        @Test(
            .disabled(if: ProcessInfo.processInfo.environment["HALO_SKIP_CAPTURE_TESTS"] == "1"),
            .timeLimit(.minutes(1)), arguments: ["light", "dark"], ["light", "dark"]
        )
        func meetingBarInThePanelIsLegible(bar: String, behind: String) async throws {
            let window = FloatingBarFixtures.panel(.meeting(.recording(elapsed: 754, level: -18)))
            defer { WindowSnapshot.dismiss(window) }
            window.appearance = NSAppearance(named: behind == "dark" ? .darkAqua : .aqua)
            window.childWindows?.first?.appearance = NSAppearance(named: bar == "dark" ? .darkAqua : .aqua)
            window.center()
            window.orderFrontRegardless()
            window.displayIfNeeded()
            try await Task.sleep(for: .seconds(1.5))

            let panel = try #require(window.childWindows?.first as? FloatingBarPanel)
            try #require(panel.isVisible && !panel.isKeyWindow)
            guard let image = try await captureForCheck(window) else { return }
            let bitmap = NSBitmapImageRep(cgImage: image)
            let scale = window.backingScaleFactor
            let bar = panel.frame
            // Points from the bar's leading edge: the label after the dot, and the timer before the buttons.
            for (name, start, width) in [("label", 52.0, 60.0), ("timer", 166.0, 56.0)] {
                let x = Int((bar.minX - window.frame.minX + start) * scale)
                let y = Int((window.frame.maxY - bar.midY - 8) * scale)
                let ratio = Self.contrast(bitmap, x: x, y: y, width: Int(width * scale), height: Int(16 * scale))
                #expect(ratio >= 4.5, "meeting \(name), \(bar) bar over \(behind): \(ratio):1")
            }
        }

        /// WCAG contrast between the crop's most common color (the plate) and the color farthest from it that
        /// covers at least 0.5 percent of the crop (the glyph cores).
        private static func contrast(_ bitmap: NSBitmapImageRep, x: Int, y: Int, width: Int, height: Int) -> Double {
            func luminance(_ color: NSColor) -> Double {
                func linear(_ c: CGFloat) -> Double {
                    let c = Double(c)
                    return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
                }
                return 0.2126 * linear(color.redComponent) + 0.7152 * linear(color.greenComponent) + 0.0722
                    * linear(color.blueComponent)
            }
            var counts: [Double: Int] = [:]
            for row in y..<(y + height) {
                for column in x..<(x + width) {
                    guard let color = bitmap.colorAt(x: column, y: row)?.usingColorSpace(.sRGB) else { continue }
                    counts[(luminance(color) * 1000).rounded() / 1000, default: 0] += 1
                }
            }
            guard let plate = counts.max(by: { $0.value < $1.value })?.key else { return 1 }
            let floor = width * height / 200
            return counts.filter { $0.value >= floor }.keys.map {
                (max($0, plate) + 0.05) / (min($0, plate) + 0.05)
            }.max() ?? 1
        }
    }

    /// The bar never activates Halo, so its controls' tags show only when the panel allows tooltips while Halo is
    /// inactive (QA F12, review of #179).
    @Suite @MainActor struct FloatingBarPanelTests {
        @Test func tooltipsShowWhileHaloIsInactive() {
            let panel = FloatingBarPanel(level: { -60 }, pause: {}, hide: {}, open: {})
            #expect(panel.allowsToolTipsWhenApplicationIsInactive)
            #expect(panel.styleMask.contains(.nonactivatingPanel))
        }

        /// The shadow is drawn around the bar, as private as the bar on a shared screen, and never without it.
        @Test func theShadowComesMovesAndGoesWithTheBar() async throws {
            let screen = try #require(NSScreen.main).visibleFrame
            let usable = CGRect(x: screen.minX + 80, y: screen.midY, width: 420, height: 160)
            let panel = FloatingBarPanel(level: { -60 }, pause: {}, hide: {}, open: {})
            defer { panel.orderOutImmediately() }
            let shadow = try #require(panel.childWindows?.first)
            #expect(shadow.ignoresMouseEvents && !shadow.isVisible)
            func isAround() -> Bool { shadow.frame == FloatingBarFrame.shadowFrame(around: panel.frame) }

            panel.place(model: FloatingBarModel(kind: .listening(labeled: false)), usableFrame: usable)
            panel.present(reduceMotion: false, interactive: true)
            #expect(shadow.isVisible && shadow.level == panel.level)
            // The window server's own answer: the property reads `.none` here also for a panel that may be captured.
            func sharingState(_ window: NSWindow) -> Int? {
                let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(window.windowNumber))
                return (list as? [[String: Any]])?.first?[kCGWindowSharingState as String] as? Int
            }
            for window in [panel, shadow] {
                try #require(await eventually { sharingState(window) != nil })
                #expect(sharingState(window) == Int(NSWindow.SharingType.none.rawValue))
            }
            #expect(NSApp.accessibilityWindows()?.contains { ($0 as? NSWindow) === shadow } == false)
            #expect(shadow.alphaValue == panel.alphaValue)
            // The bar rises 2 pt as it comes in, and its shadow with it.
            let bar = FloatingBarFrame.frame(usable: usable, size: CGSize(width: 124, height: 36), avoiding: nil)
            #expect(await eventually { panel.frame == bar && isAround() }, "\(shadow.frame) around \(panel.frame)")
            // The live captions card stands beside this frame.
            #expect(panel.barFrame == panel.frame)

            panel.place(model: FloatingBarModel(kind: .notice(NoticeCatalog.b1())), usableFrame: usable)
            #expect(panel.frame.width == 320 && isAround(), "\(shadow.frame) around \(panel.frame)")

            panel.dismiss(reduceMotion: true)
            #expect(shadow.alphaValue == panel.alphaValue)
            #expect(await eventually { !panel.isVisible })
            #expect(!shadow.isVisible)
            panel.present(reduceMotion: true, interactive: false)
            #expect(shadow.isVisible && shadow.ignoresMouseEvents)
            panel.orderOutImmediately()
            #expect(!shadow.isVisible)
        }

        /// A bar that changes its size while it still rises in keeps the new size, with its shadow around it.
        @Test func aNewSizeDuringTheRiseStays() async throws {
            let screen = try #require(NSScreen.main).visibleFrame
            let usable = CGRect(x: screen.minX + 80, y: screen.midY, width: 420, height: 160)
            let panel = FloatingBarPanel(level: { -60 }, pause: {}, hide: {}, open: {})
            defer { panel.orderOutImmediately() }
            let shadow = try #require(panel.childWindows?.first)
            panel.place(model: FloatingBarModel(kind: .listening(labeled: false)), usableFrame: usable)
            panel.present(reduceMotion: false, interactive: true)
            // The rise has to run before a new size can meet it.
            try await Task.sleep(for: .milliseconds(50))
            let notice = FloatingBarModel(kind: .notice(NoticeCatalog.b1()))
            panel.place(model: notice, usableFrame: usable)
            // Longer than the rise (140 ms), which used to put the old size back.
            try await Task.sleep(for: .milliseconds(400))
            #expect(panel.frame == FloatingBarFrame.frame(usable: usable, size: notice.size, avoiding: nil))
            #expect(shadow.frame == FloatingBarFrame.shadowFrame(around: panel.frame))
        }

        /// DESIGN.md, Panel behavior: a click beside the bar reaches the app beneath, under the shadow too. macOS gives
        /// a panel that takes clicks its clear parts as well, so the clickable panel is the bar and nothing more.
        @Test func aClickBesideTheBarReachesTheWindowBehindIt() async throws {
            let screen = try #require(NSScreen.main).visibleFrame
            let model = FloatingBarModel(kind: .meeting(.recording(elapsed: 754, level: -18)))
            let panel = FloatingBarPanel(level: { -60 }, pause: {}, hide: {}, open: {})
            panel.update(model: model, level: { -60 }, pause: {}, hide: {}, open: {})
            // Away from the menu bar, the Dock and the live bar's own place.
            let usable = CGRect(x: screen.minX + 80, y: screen.midY, width: 420, height: 160)
            let bar = FloatingBarFrame.frame(usable: usable, size: model.size, avoiding: nil)
            let field = NSPanel(
                contentRect: bar.insetBy(dx: -40, dy: -40), styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered, defer: false)
            field.isReleasedWhenClosed = false
            field.hidesOnDeactivate = false
            field.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue - 1)
            field.orderFrontRegardless()
            panel.place(model: model, usableFrame: usable)
            panel.present(reduceMotion: true, interactive: true)
            defer {
                panel.orderOutImmediately()
                field.orderOut(nil)
            }
            func window(at point: CGPoint) -> Int {
                NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0)
            }
            try #require(await eventually { window(at: CGPoint(x: bar.midX, y: bar.midY)) == panel.windowNumber })
            for x in [bar.minX + 13, bar.maxX - 13] {
                #expect(window(at: CGPoint(x: x, y: bar.midY)) == panel.windowNumber)
            }
            for distance in [4, 15, 27] as [CGFloat] {
                for point in [
                    CGPoint(x: bar.minX - distance, y: bar.midY), CGPoint(x: bar.maxX + distance, y: bar.midY),
                    CGPoint(x: bar.midX, y: bar.maxY + distance), CGPoint(x: bar.midX, y: bar.minY - distance),
                    CGPoint(x: bar.minX - distance, y: bar.maxY + distance),
                ] {
                    #expect(
                        window(at: point) == field.windowNumber,
                        "\(distance) pt from the bar, at \(point.x - bar.minX), \(point.y - bar.minY)")
                }
            }
        }
    }
#endif
