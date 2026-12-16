// `insbench insert` (add-dictation design.md D16, task 12.1). Runs the real `TextInserter`
// against the fixture (`--pid` and `--field`, judged from the fixture's own text files) or the
// frontmost app (`--frontmost`, judged through AX), after seeding the clipboard with a sentinel
// (or a 20 MB TIFF), and checks the clipboard restore and that the sentinel was never pasted.
// Runs inside `NSApplication.shared.run()` so the lazy pasteboard promise is served by the main
// run loop. Output is codes and timings only: never text, app names, bundle ids or paths.

import AppKit
import HaloPlatform

struct InsertOptions {
    var trials: Int
    /// The fixture's pid and field; nil with `--frontmost`.
    var fixture: (pid: pid_t, field: FixtureField, report: URL)?
    var largeClipboard: Bool
    var hold: Double?
}

@MainActor
func runInsert(_ arguments: [String]) -> Never {
    guard let trialsText = option("--trials", in: arguments), let trials = Int(trialsText), trials > 0 else {
        printUsage()
        exit(2)
    }
    var options = InsertOptions(
        trials: trials, fixture: nil, largeClipboard: arguments.contains("--large-clipboard"), hold: nil)
    if let holdText = option("--hold", in: arguments) {
        guard let hold = Double(holdText), hold >= 0 else {
            printUsage()
            exit(2)
        }
        options.hold = hold
    }
    let frontmost = arguments.contains("--frontmost")
    if !frontmost {
        guard let pid = option("--pid", in: arguments).flatMap({ pid_t($0) }),
            let field = option("--field", in: arguments).flatMap(FixtureField.init(rawValue:))
        else {
            printUsage()
            exit(2)
        }
        let report = URL(fileURLWithPath: option("--report", in: arguments) ?? "build/dictation/fx")
        let pidText = (try? String(contentsOf: report.appendingPathComponent("fixture.pid"), encoding: .utf8)) ?? ""
        guard pid_t(pidText.trimmingCharacters(in: .whitespacesAndNewlines)) == pid else {
            emitLine("not the fixture of the report directory")
            exit(2)
        }
        options.fixture = (pid, field, report)
    } else {
        let app = FrontmostApp.current()
        if let app, app.bundleID.map(AppClass.terminalBundleIDs.contains) == true {
            // Never type into a terminal: the agent's own session may run in one.
            emitLine("frontmost app is a terminal")
            exit(3)
        }
        // `--expect-pid` closes the race between the caller's frontmost check and this launch:
        // another app that came to the front meanwhile is never typed into.
        if let expected = option("--expect-pid", in: arguments), pid_t(expected) != app?.pid {
            emitLine("frontmost app is not the expected one")
            exit(3)
        }
    }
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let run = InsertRun(options: options)
    Task { @MainActor in
        await run.run()
        exit(0)
    }
    app.run()
    exit(0)
}

@MainActor
final class InsertRun {
    private static let sentinelPrefix = "insbench-sentinel-"

    private let options: InsertOptions
    private let accessibility = LiveAccessibilityClient()
    private lazy var inserter = TextInserter.live(
        sourceBundleID: "io.github.camkeith.halo.insbench", accessibility: accessibility)
    private lazy var largeImage: Data = Self.makeLargeTIFF()
    /// With `--frontmost`, the pid at the start: a trial never inserts into another app.
    private var lockedPID: pid_t?

    init(options: InsertOptions) {
        self.options = options
    }

    func run() async {
        if options.fixture == nil { lockedPID = FrontmostApp.current()?.pid }
        for trial in 0..<options.trials { await runTrial(trial) }
    }

    private func runTrial(_ trial: Int) async {
        let nonce = String(UInt32.random(in: 0...UInt32.max), radix: 16)
        let sentinel = Self.sentinelPrefix + nonce
        let text = "Halo check \(nonce): café, déjà vu 42% done 🚀."
        var line: [(String, String)] = [
            ("trial", "\(trial)"), ("field", json(options.fixture?.field.rawValue ?? "frontmost")),
        ]

        seedClipboard(sentinel)
        let isFrontmost = await bringTargetToFront()
        line.append(("frontmost", "\(isFrontmost)"))
        guard isFrontmost, let app = FrontmostApp.current(),
            app.bundleID.map(AppClass.terminalBundleIDs.contains) != true
        else {
            line.append(("landed", "false"))
            emit(line)
            return
        }
        if let fixture = options.fixture {
            let focused = await focus(fixture)
            line.append(("focused", "\(focused)"))
            // A field that never took focus fails the trial without inserting into another field.
            guard focused else {
                line.append(("landed", "false"))
                emit(line)
                return
            }
        }

        var target = await InsertionTarget.capture(app: app, readFocus: true, accessibility: accessibility)
        if let hold = options.hold {
            let first = target
            try? await Task.sleep(for: .seconds(hold))
            guard FrontmostApp.current()?.pid == app.pid else {
                line.append(("frontmost", "false"))
                line.append(("landed", "false"))
                emit(line)
                return
            }
            target = await InsertionTarget.capture(app: app, readFocus: true, accessibility: accessibility)
            line.append(("sameElement", "\(first.element != nil && first.element?.token == target.element?.token)"))
            line.append(
                ("sameWindow", "\(first.element?.window != nil && first.element?.window == target.element?.window)"))
        }

        // `snapshotMs`: one full read of the seeded clipboard by the live snapshotter, off the
        // main actor; then the inserter starts its own snapshot just before the insertion (the
        // worst case of a live session, whose snapshot starts during speech) with its 100 ms limit.
        let (snapshotMs, snapshotOK) = await measureSnapshot(sentinel: sentinel)
        line.append(("snapshotMs", Self.format(snapshotMs)))
        line.append(("snapshotOK", "\(snapshotOK)"))

        let pending = inserter.beginSnapshot()
        let result = await inserter.insert(text, into: target, snapshot: pending)
        try? await Task.sleep(for: .milliseconds(1200))

        let codes = DictationController.codes(result.outcome)
        let fieldText = await currentText(target)
        line += [
            ("route", json(result.route.code)), ("class", json(result.appClass.rawValue)),
            ("verify", json(result.verify.rawValue)), ("restore", json(result.restore.rawValue)),
            ("outcome", json(codes.outcome)), ("reason", json(codes.reason)),
            ("receipt", "\(result.receipt)"),
            ("dispatchToVerifyMs", Self.milliseconds(result.dispatchedAt, result.verifiedAt)),
            ("landed", "\(fieldText?.contains(text) ?? false)"),
            ("clipboardRestored", "\(clipboardHolds(sentinel))"),
            ("pastedSentinel", "\(fieldText?.contains(sentinel) ?? false)"),
        ]
        emit(line)
    }

    // MARK: Clipboard

    private func seedClipboard(_ sentinel: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        if options.largeClipboard {
            pasteboard.setData(largeImage, forType: .tiff)
        } else {
            pasteboard.setString(sentinel, forType: .string)
        }
    }

    private func clipboardHolds(_ sentinel: String) -> Bool {
        let pasteboard = NSPasteboard.general
        if options.largeClipboard { return pasteboard.data(forType: .tiff) == largeImage }
        return pasteboard.string(forType: .string) == sentinel
    }

    /// The time of one full snapshot and whether it holds exactly what was seeded.
    private func measureSnapshot(sentinel: String) async -> (Double, Bool) {
        let start = ContinuousClock.now
        let snapshot = await ClipboardSnapshotter().start().value(within: .seconds(5), clock: SystemInsertionClock())
        let elapsed = Self.milliseconds(ContinuousClock.now - start)
        guard let snapshot, snapshot.items.count == 1 else { return (elapsed, false) }
        let expected =
            options.largeClipboard
            ? (NSPasteboard.PasteboardType.tiff.rawValue, largeImage)
            : (NSPasteboard.PasteboardType.string.rawValue, Data(sentinel.utf8))
        let ok = snapshot.items[0].contains { $0.type == expected.0 && $0.data == expected.1 }
        return (elapsed, ok)
    }

    /// A 2560 by 2048 RGBA image with a pattern, about 20 MB as TIFF.
    private static func makeLargeTIFF() -> Data {
        let width = 2560
        let height = 2048
        guard
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: width * 4, bitsPerPixel: 32),
            let pixels = rep.bitmapData
        else { return Data() }
        for index in 0..<(width * height * 4) { pixels[index] = UInt8(truncatingIfNeeded: index &* 31 &+ index >> 11) }
        return rep.tiffRepresentation ?? Data()
    }

    // MARK: Target

    /// With `--pid`, activates the fixture and waits up to 1 s for it to be frontmost; with
    /// `--frontmost`, checks that the app at the start is still frontmost.
    private func bringTargetToFront() async -> Bool {
        guard let fixture = options.fixture else { return FrontmostApp.current()?.pid == lockedPID }
        if FrontmostApp.current()?.pid == fixture.pid { return true }
        NSRunningApplication(processIdentifier: fixture.pid)?.activate()
        for attempt in 0..<50 {
            if FrontmostApp.current()?.pid == fixture.pid { return true }
            // Cooperative activation can refuse the request from a background process.
            if attempt == 10 { activateThroughSystemEvents(fixture.pid) }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return FrontmostApp.current()?.pid == fixture.pid
    }

    private func activateThroughSystemEvents(_ pid: pid_t) {
        var error: NSDictionary?
        NSAppleScript(
            source:
                "tell application \"System Events\" to set frontmost of (first process whose unix id is \(pid)) to true"
        )?.executeAndReturnError(&error)
    }

    /// Focuses the fixture field through AX (`AXIdentifier` for the native views,
    /// `AXDOMIdentifier` for the web fields) and waits up to 1 s for the fixture to report it,
    /// asking again every 200 ms: right after an activation, AppKit restores the window's
    /// previous first responder and can undo the first request (task 12.2 record).
    private func focus(_ fixture: (pid: pid_t, field: FixtureField, report: URL)) async -> Bool {
        let pid = fixture.pid
        let identifier = fixture.field.rawValue
        let focusFile = fixture.report.appendingPathComponent("focus")
        for attempt in 0..<50 {
            if attempt % 10 == 0 {
                _ = await withCheckedContinuation { continuation in
                    DispatchQueue.global(qos: .userInitiated).async {
                        continuation.resume(returning: AXFieldFocus.focus(pid: pid, identifier: identifier))
                    }
                }
            }
            if (try? String(contentsOf: focusFile, encoding: .utf8)) == identifier { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    /// The field's text after the insertion: the fixture's ground truth, or AX for `--frontmost`.
    private func currentText(_ target: InsertionTarget) async -> String? {
        if let fixture = options.fixture {
            return try? String(
                contentsOf: fixture.report.appendingPathComponent("\(fixture.field.rawValue).txt"), encoding: .utf8)
        }
        guard let token = target.element?.token else { return nil }
        return await accessibility.readBack(token: token)?.value
    }

    // MARK: Output

    private func emit(_ fields: [(String, String)]) {
        emitLine("{" + fields.map { "\"\($0.0)\":\($0.1)" }.joined(separator: ",") + "}")
    }

    private func json(_ code: String) -> String { "\"\(code)\"" }

    private static func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
    }

    private static func milliseconds(_ from: Duration?, _ to: Duration?) -> String {
        guard let from, let to else { return "null" }
        return format(milliseconds(to - from))
    }

    private static func format(_ value: Double) -> String { String(format: "%.2f", value) }
}

/// The AX search that focuses a fixture field. Runs off the main thread.
enum AXFieldFocus {
    private static let nodeLimit = 4000

    static func focus(pid: pid_t, identifier: String) -> Bool {
        var queue = [AXUIElementCreateApplication(pid)]
        var visited = 0
        while !queue.isEmpty, visited < nodeLimit {
            let element = queue.removeFirst()
            visited += 1
            if string(element, "AXIdentifier") == identifier || string(element, "AXDOMIdentifier") == identifier {
                return AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
                    == .success
            }
            var children: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &children) == .success,
                let list = children as? [AXUIElement]
            {
                queue += list
            }
        }
        return false
    }

    private static func string(_ element: AXUIElement, _ name: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? String
    }
}
