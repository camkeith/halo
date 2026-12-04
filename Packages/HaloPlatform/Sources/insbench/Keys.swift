// `insbench keys` (add-dictation design.md D3, D4, D16). `--synthetic --report <dir>`
// (spike S1) registers each session chord through the real `CarbonSessionHotkeys`, posts it
// at the HID level into the fixture, and judges from the fixture's key log whether the
// hotkey fired, whether the key leaked into the app, and whether it reaches the app again
// once unregistered. `--seconds` runs the real listener and mapper; `--post-fn` holds Fn
// for a running Halo (task 12.5); `--tap-timing` times
// the key tap's creation (task 3.4). Output is codes only.

import AppKit
import Carbon.HIToolbox
import HaloPlatform

struct SyntheticCase {
    let name: String
    let hotkey: SessionHotkey
    let keyCode: CGKeyCode
    let flags: CGEventFlags
    /// The key log name the fixture writes for this key.
    let logName: String
    /// Posts Fn down before and Fn up after the key.
    var holdsFn = false
    /// Only unregisters and posts once (5 ms after the release).
    var releaseOnly = false
}

enum SyntheticCases {
    static let all: [SyntheticCase] = [
        SyntheticCase(
            name: "control",
            hotkey: SessionHotkey(
                keyCode: UInt32(kVK_F12), carbonModifiers: UInt32(controlKey | optionKey | cmdKey)),
            // A hardware F12 carries the Fn flag (NSEvent's `.function`), and Carbon matches it.
            keyCode: CGKeyCode(kVK_F12), flags: [.maskControl, .maskAlternate, .maskCommand, .maskSecondaryFn],
            logName: "f12"),
        SyntheticCase(
            name: "escape", hotkey: .escape, keyCode: CGKeyCode(kVK_Escape), flags: [], logName: "escape"),
        SyntheticCase(
            name: "fnSpace", hotkey: .fnSpace, keyCode: CGKeyCode(kVK_Space), flags: .maskSecondaryFn,
            logName: "space", holdsFn: true),
        SyntheticCase(
            name: "optionSpace",
            hotkey: SessionHotkey(keyCode: UInt32(kVK_Space), carbonModifiers: UInt32(optionKey)),
            keyCode: CGKeyCode(kVK_Space), flags: .maskAlternate, logName: "space"),
        SyntheticCase(
            name: "controlShiftSpace",
            hotkey: SessionHotkey(keyCode: UInt32(kVK_Space), carbonModifiers: UInt32(controlKey | shiftKey)),
            keyCode: CGKeyCode(kVK_Space), flags: [.maskControl, .maskShift], logName: "space"),
        SyntheticCase(
            name: "releaseSpace", hotkey: SessionHotkey(keyCode: UInt32(kVK_Space)), keyCode: CGKeyCode(kVK_Space),
            flags: [], logName: "space",
            releaseOnly: true),
    ]
}

@MainActor
final class SyntheticKeysRun {
    private let report: URL
    private let fixturePID: pid_t
    private var fired: Set<SessionHotkey> = []
    private lazy var hotkeys = CarbonSessionHotkeys { [weak self] key in self?.fired.insert(key) }

    init(report: URL, fixturePID: pid_t) {
        self.report = report
        self.fixturePID = fixturePID
    }

    func run() async {
        for item in SyntheticCases.all {
            if item.releaseOnly {
                hotkeys.register(item.hotkey)
                hotkeys.unregister(item.hotkey)
                try? await Task.sleep(for: .milliseconds(5))
                let before = keyCount(item.logName)
                post(item)
                try? await Task.sleep(for: .milliseconds(300))
                emit(case: item.name, afterRelease: keyCount(item.logName) > before)
                continue
            }
            fired.removeAll()
            guard hotkeys.register(item.hotkey) else {
                emitLine("{\"case\":\"\(item.name)\",\"registered\":false}")
                continue
            }
            var before = keyCount(item.logName)
            post(item)
            try? await Task.sleep(for: .milliseconds(300))
            let leaked = keyCount(item.logName) > before
            emitLine(
                "{\"case\":\"\(item.name)\",\"fired\":\(fired.contains(item.hotkey)),\"leaked\":\(leaked)}")
            hotkeys.unregister(item.hotkey)
            before = keyCount(item.logName)
            post(item)
            try? await Task.sleep(for: .milliseconds(300))
            emit(case: item.name, afterRelease: keyCount(item.logName) > before)
        }
    }

    private func emit(case name: String, afterRelease reached: Bool) {
        emitLine("{\"case\":\"\(name)\",\"afterRelease\":\"\(reached ? "reached" : "lost")\"}")
    }

    /// Posts the case's key (down and up) with its flags at the HID level. A synthetic key
    /// never leaves this process unless the fixture is frontmost.
    private func post(_ item: SyntheticCase) {
        requireFixtureFrontmost()
        let source = CGEventSource(stateID: .hidSystemState)
        var events: [CGEvent] = []
        if item.holdsFn,
            let fnDown = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Function), keyDown: true)
        {
            fnDown.type = .flagsChanged
            fnDown.flags = .maskSecondaryFn
            events.append(fnDown)
        }
        for down in [true, false] {
            if let event = CGEvent(keyboardEventSource: source, virtualKey: item.keyCode, keyDown: down) {
                event.flags = item.flags
                events.append(event)
            }
        }
        if item.holdsFn,
            let fnUp = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Function), keyDown: false)
        {
            fnUp.type = .flagsChanged
            fnUp.flags = []
            events.append(fnUp)
        }
        for event in events {
            event.post(tap: .cghidEventTap)
            usleep(4_000)
        }
    }

    private func requireFixtureFrontmost() {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == fixturePID,
            focusedField() == FixtureField.webTextarea.rawValue
        else {
            emitLine("fixture not frontmost")
            exit(3)
        }
    }

    func focusedField() -> String {
        (try? String(contentsOf: report.appendingPathComponent("focus"), encoding: .utf8)) ?? ""
    }

    private func keyCount(_ name: String) -> Int {
        let log = (try? String(contentsOf: report.appendingPathComponent("keys.log"), encoding: .utf8)) ?? ""
        return log.split(separator: "\n").filter { $0 == name }.count
    }
}

@MainActor
func runKeys(_ arguments: [String]) -> Never {
    if arguments.contains("--tap-timing") { runTapTiming() }
    if let text = option("--post-fn", in: arguments) {
        guard let milliseconds = Int(text), milliseconds > 0 else {
            printUsage()
            exit(2)
        }
        postFn(holdMilliseconds: milliseconds, report: option("--report", in: arguments) ?? "build/dictation/fx")
    }
    if let text = option("--seconds", in: arguments) {
        let keyName = option("--key", in: arguments) ?? DictationKey.fn.rawValue
        guard let seconds = Double(text), seconds > 0, let key = DictationKey(rawValue: keyName) else {
            printUsage()
            exit(2)
        }
        runListener(seconds: seconds, key: key, chord: arguments.contains("--chord"))
    }
    guard arguments.contains("--synthetic"), let reportPath = option("--report", in: arguments) else {
        printUsage()
        exit(2)
    }
    let report = URL(fileURLWithPath: reportPath)
    let pidText = (try? String(contentsOf: report.appendingPathComponent("fixture.pid"), encoding: .utf8)) ?? ""
    guard let fixturePID = pid_t(pidText.trimmingCharacters(in: .whitespacesAndNewlines)) else {
        emitLine("fixture not frontmost")
        exit(3)
    }
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let run = SyntheticKeysRun(report: report, fixturePID: fixturePID)
    Task { @MainActor in
        await run.run()
        exit(0)
    }
    app.run()
    exit(0)
}

/// `keys --seconds <n> [--key <fn|rightOption|rightCommand>] [--chord]` (task 3.4): runs the
/// real `KeyEventTap` and `KeyMapper` with the default settings (or the given key, and the
/// Control and Option chord on) for `n` seconds, starting the key tap on the key's down and stopping it
/// at the release like the controller, and reconciling on every event before mapping it. Prints one line
/// per mapped input, never a key code or character.
@MainActor
func runListener(seconds: Double, key: DictationKey, chord: Bool) -> Never {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let tap = KeyEventTap()
    do {
        try tap.start()
    } catch {
        emitLine("{\"tap\":\"unavailable\"}")
        exit(1)
    }
    emitLine("{\"tap\":\"created\"}")
    Task { @MainActor in
        var mapper = KeyMapper(key: key, controlOption: chord)
        for await event in tap.events {
            var inputs = mapper.reconcile(flags: tap.currentFlags(), at: event.machTime ?? mach_absolute_time())
            switch mapper.map(event) {
            case .input(let input): inputs.append(input)
            case .reconcile: inputs += mapper.reconcile(flags: tap.currentFlags(), at: mach_absolute_time())
            case .none: break
            }
            for input in inputs {
                switch input {
                case .keyDown:
                    tap.startKeyTap()
                    emitLine("{\"input\":\"keyDown\"}")
                case .keyUp:
                    tap.stopKeyTap()
                    emitLine("{\"input\":\"keyUp\"}")
                case .otherKey:
                    emitLine("{\"input\":\"otherKey\"}")
                default:
                    break
                }
            }
        }
    }
    Task { @MainActor in
        try? await Task.sleep(for: .seconds(seconds))
        tap.stop()
        exit(0)
    }
    app.run()
    exit(0)
}

/// `keys --post-fn <ms> [--report <dir>]` (task 12.5): posts Fn down, waits, then Fn up at the
/// HID level, so a running Halo's listener sees a push-to-talk hold. Exits 3 unless the fixture
/// of `<dir>` is frontmost, so the key never reaches another app.
func postFn(holdMilliseconds: Int, report: String) -> Never {
    let pidText = (try? String(contentsOfFile: report + "/fixture.pid", encoding: .utf8)) ?? ""
    guard let fixturePID = pid_t(pidText.trimmingCharacters(in: .whitespacesAndNewlines)),
        NSWorkspace.shared.frontmostApplication?.processIdentifier == fixturePID
    else {
        emitLine("fixture not frontmost")
        exit(3)
    }
    let source = CGEventSource(stateID: .hidSystemState)
    func post(down: Bool) -> Bool {
        // 63 is kVK_Function; a modifier key is a flagsChanged event.
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: 63, keyDown: down) else { return false }
        event.type = .flagsChanged
        event.flags = down ? .maskSecondaryFn : []
        event.post(tap: .cghidEventTap)
        return true
    }
    guard post(down: true) else {
        emitLine("{\"postFn\":\"failed\"}")
        exit(1)
    }
    emitLine("{\"postFn\":\"down\"}")
    usleep(useconds_t(holdMilliseconds) * 1000)
    _ = post(down: false)
    emitLine("{\"postFn\":\"up\"}")
    exit(0)
}

/// `keys --tap-timing` (task 3.4, D3, K21): creates and removes the key tap 20 times and
/// prints each creation time and the p50 and p95.
func runTapTiming() -> Never {
    let tap = KeyEventTap()
    do {
        try tap.start()
    } catch {
        emitLine("{\"tap\":\"unavailable\"}")
        exit(1)
    }
    var times: [Double] = []
    for _ in 0..<20 {
        let start = ContinuousClock.now
        tap.startKeyTap()
        let elapsed = ContinuousClock.now - start
        tap.stopKeyTap()
        let ms = Double(elapsed.components.attoseconds) / 1e15 + Double(elapsed.components.seconds) * 1000
        times.append(ms)
        emitLine("{\"keyTapMs\":\(String(format: "%.2f", ms))}")
    }
    tap.stop()
    let sorted = times.sorted()
    func percentile(_ p: Double) -> Double {
        sorted[min(sorted.count - 1, Int((p * Double(sorted.count)).rounded(.up)) - 1)]
    }
    emitLine("p50=\(String(format: "%.2f", percentile(0.5))) p95=\(String(format: "%.2f", percentile(0.95)))")
    exit(0)
}

func emitLine(_ line: String) {
    print(line)
    fflush(stdout)
}
