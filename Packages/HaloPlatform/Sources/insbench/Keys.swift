// `insbench keys --synthetic --report <dir>` (add-dictation design.md D4 spike S1, D16):
// registers each session chord through the real `CarbonSessionHotkeys`, posts it at the
// HID level into the fixture, and judges from the fixture's key log whether the hotkey
// fired, whether the key leaked into the app, and whether it reaches the app again
// once unregistered. Output is codes only.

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

func emitLine(_ line: String) {
    print(line)
    fflush(stdout)
}
