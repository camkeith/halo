#if DEBUG
    import AppKit
    import HaloCore
    import ScreenCaptureKit

    /// Debug-only whole-window snapshots: renders each registered window in light and dark to PNG as the window
    /// server composites it, through ScreenCaptureKit's no-consent path for the app's own windows, then exits
    /// (fix-main-window-chrome D5, D6).
    @MainActor
    enum WindowSnapshot {
        // Later UI changes add their windows here, one line each, with a lowercase hyphenated name. Windows show
        // fixed content only, never the user's data, since the PNGs are attached to reviews.
        static let windows: [(name: String, make: @MainActor () -> NSWindow)] = [
            ("main-window", MainWindowController.makeWindow)
        ]

        private enum SnapshotError: String, Error {
            case relativeFolder
            case missingScreen
            case missingWindow
            case missingDisplay
            case missingPNG
        }

        /// Starts the snapshot run when launched with `-HaloSnapshotWindows <absolute folder>`; launch arguments
        /// only, so a stored preference with the same name never starts it. The run ends the process.
        static func runIfRequested() -> Bool {
            let arguments = ProcessInfo.processInfo.arguments
            guard let index = arguments.firstIndex(of: "-HaloSnapshotWindows") else { return false }
            let folder = arguments.indices.contains(index + 1) ? arguments[index + 1] : ""
            Task {
                do {
                    try await run(folder: folder)
                    // `make snapshots` launches through `open`, which hides the exit status, so it checks this line.
                    print("snapshot done")
                    exit(0)
                } catch {
                    fail(describe(error))
                }
            }
            // A stuck capture never hangs the caller.
            Task {
                try? await Task.sleep(for: .seconds(120))
                fail("timeout")
            }
            return true
        }

        /// The window as composited on screen, at backing scale, in sRGB, without its shadow.
        static func capture(_ window: NSWindow) async throws -> CGImage {
            guard let screen = window.screen,
                let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")]
                    as? CGDirectDisplayID
            else { throw SnapshotError.missingScreen }
            let frame = window.frame
            // ScreenCaptureKit measures from the display's top-left corner.
            let sourceRect = CGRect(
                x: frame.minX - screen.frame.minX,
                y: screen.frame.maxY - frame.maxY,
                width: frame.width,
                height: frame.height
            )
            return try await grab(
                windowID: CGWindowID(window.windowNumber),
                displayID: displayID,
                sourceRect: sourceRect,
                scale: window.backingScaleFactor
            )
        }

        // Nonisolated, so no ScreenCaptureKit object crosses into the main actor (D5 "Concurrency structure", R7).
        nonisolated private static func grab(
            windowID: CGWindowID,
            displayID: CGDirectDisplayID,
            sourceRect: CGRect,
            scale: CGFloat
        ) async throws -> CGImage {
            let content = try await SCShareableContent.currentProcess
            guard let scWindow = content.windows.first(where: { $0.windowID == windowID }) else {
                throw SnapshotError.missingWindow
            }
            guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
                throw SnapshotError.missingDisplay
            }
            let filter = SCContentFilter(display: display, including: [scWindow])
            let configuration = SCStreamConfiguration()
            configuration.sourceRect = sourceRect
            configuration.width = Int(sourceRect.width * scale)
            configuration.height = Int(sourceRect.height * scale)
            configuration.showsCursor = false
            configuration.backgroundColor = .clear
            // A display filter draws the window shadow inside sourceRect unless told not to (R15).
            configuration.ignoreShadowsDisplay = true
            // sRGB pixels compare directly with the sRGB design tokens (D7 "Colors").
            configuration.colorSpaceName = CGColorSpace.sRGB
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        }

        private static func run(folder: String) async throws {
            // `open` launches with `/` as the working directory, so a relative folder is refused.
            guard folder.hasPrefix("/") else { throw SnapshotError.relativeFolder }
            let directory = URL(filePath: folder, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for entry in windows {
                for (label, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                    let window = entry.make()
                    // The window's own appearance; the system appearance is never touched.
                    window.appearance = NSAppearance(named: appearance)
                    window.center()
                    window.makeKeyAndOrderFront(nil)
                    NSApp.activate()
                    window.contentView?.layoutSubtreeIfNeeded()
                    window.displayIfNeeded()
                    // Lets the glass and the toolbar settle (D6, K2).
                    try await Task.sleep(for: .seconds(1.5))
                    let key = window.isKeyWindow
                    let image = try await capture(window)
                    guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
                    else { throw SnapshotError.missingPNG }
                    let file = "\(entry.name)-\(label).png"
                    try png.write(to: directory.appending(path: file))
                    // The file name only, never the folder.
                    let line = "snapshot wrote \(file) key=\(key) size=\(image.width)x\(image.height)"
                    HaloLog.ui.notice("\(line, privacy: .public)")
                    print(line)
                    window.close()
                }
            }
        }

        private static func fail(_ reason: String) -> Never {
            HaloLog.ui.error("snapshot failed: \(reason, privacy: .public)")
            print("snapshot failed: \(reason)")
            exit(1)
        }

        /// The error's type and case or code only; a description can embed a file path.
        private static func describe(_ error: any Error) -> String {
            if let error = error as? SnapshotError { return "SnapshotError.\(error.rawValue)" }
            let nsError = error as NSError
            return "\(type(of: error)) \(nsError.domain) \(nsError.code)"
        }
    }
#endif
