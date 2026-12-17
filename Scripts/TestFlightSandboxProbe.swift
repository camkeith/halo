import AVFoundation
import AppKit
import ApplicationServices
import Carbon

private let peerID = "io.github.camkeith.halo.probe.peer"
private let sample = "Halo sandbox fixture"

private func emit(_ result: [String: Any]) {
    guard let bytes = try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]) else { return }
    FileHandle.standardOutput.write(bytes + Data([10]))
}

@MainActor private final class TextFixture: NSObject, NSApplicationDelegate, NSTextViewDelegate {
    private var window: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let frame = NSRect(x: 0, y: 0, width: 360, height: 96)
        let window = NSWindow(contentRect: frame, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Halo Sandbox Test"
        let text = NSTextView(frame: frame)
        text.delegate = self
        window.contentView = text
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(text)
        NSApp.activate()
        self.window = window
        emit(["event": "ready", "pid": getpid(), "uptime": ProcessInfo.processInfo.systemUptime])
        Timer.scheduledTimer(withTimeInterval: 20, repeats: false) { _ in
            Task { @MainActor in NSApp.terminate(nil) }
        }
    }

    func textDidChange(_ notification: Notification) {
        // Never emit the contents of the field, including unrelated typing.
        if (notification.object as? NSTextView)?.string == sample {
            emit(["event": "sample_received"])
        }
    }
}

@main private struct TestFlightSandboxProbe {
    @MainActor static func main() {
        let args = CommandLine.arguments
        let app = NSApplication.shared
        if Bundle.main.bundleIdentifier == peerID, args.count == 2, args[1] == "peer" {
            app.setActivationPolicy(.regular)
            let fixture = TextFixture()
            app.delegate = fixture
            withExtendedLifetime(fixture) { app.run() }
            return
        }
        guard args.count == 4, args[1] == "probe", let pid = pid_t(args[2]) else { exit(2) }
        app.setActivationPolicy(.accessory)
        let outside = URL(fileURLWithPath: args[3], isDirectory: false)
        let writable = (try? Data([1]).write(to: outside)) != nil
        let trusted = AXIsProcessTrusted()
        let canListen = CGPreflightListenEventAccess()
        let canPost = CGPreflightPostEventAccess()
        let mask = CGEventMask(1) << CGEventType.flagsChanged.rawValue
        let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly, eventsOfInterest: mask,
            callback: { _, _, event, _ in Unmanaged.passUnretained(event) }, userInfo: nil)
        if let tap { CFMachPortInvalidate(tap) }
        var hotkey: EventHotKeyRef?
        let carbon = RegisterEventHotKey(
            UInt32(kVK_F18), UInt32(cmdKey | optionKey | shiftKey),
            EventHotKeyID(signature: 0x484c_5052, id: 1), GetEventDispatcherTarget(), 0, &hotkey)
        if let hotkey { UnregisterEventHotKey(hotkey) }
        let microphone =
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized: "authorized"
            case .notDetermined: "notDetermined"
            case .restricted: "restricted"
            case .denied: "denied"
            @unknown default: "unknown"
            }
        var result: [String: Any] = [
            "outside_scratch_write": writable, "accessibility_trusted": trusted, "input_monitoring": canListen,
            "posting_preflight": canPost, "modifier_tap_created": tap != nil, "carbon_registration_status": carbon,
            "microphone_permission": microphone,
        ]
        let fixtureBundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
        result["uptime"] = ProcessInfo.processInfo.systemUptime
        result["fixture_peer_identified"] = fixtureBundleID == peerID
        result["fixture_bundle_identifier_available"] = fixtureBundleID != nil
        if fixtureBundleID == peerID {
            let target = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(target, 0.25)
            var value: CFTypeRef?
            let read = AXUIElementCopyAttributeValue(target, kAXFocusedUIElementAttribute as CFString, &value)
            result["accessibility_read_status"] = read.rawValue
            if trusted, read == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() {
                let field = value as! AXUIElement
                var settable = DarwinBoolean(false)
                let status = AXUIElementIsAttributeSettable(field, kAXSelectedTextAttribute as CFString, &settable)
                result["accessibility_settable_status"] = status.rawValue
                if status == .success, settable.boolValue {
                    result["accessibility_write_status"] =
                        AXUIElementSetAttributeValue(
                            field, kAXSelectedTextAttribute as CFString, sample as CFString
                        ).rawValue
                }
            }
            if canPost, result["accessibility_write_status"] as? Int32 != AXError.success.rawValue,
                let source = CGEventSource(stateID: .privateState),
                let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
                let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false)
            {
                let units = Array(sample.utf16)
                down.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                down.postToPid(pid)
                up.postToPid(pid)
                result["fixture_pid_post_attempted"] = true
            }
        }
        emit(result)
    }
}
