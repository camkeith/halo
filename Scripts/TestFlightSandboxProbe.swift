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
            emit(["event": "sample_received", "uptime": ProcessInfo.processInfo.systemUptime])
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
        let physical = args.count == 5 && args[4] == "physical"
        guard args.count == 4 || physical, args[1] == "probe", let pid = pid_t(args[2]) else { exit(2) }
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
        if physical {
            let press = PhysicalShortcutProbe()
            result.merge(press.wait()) { _, new in new }
            if press.delivered { insertSample(into: pid, frontmostOnly: true, result: &result) }
        } else if fixtureBundleID == peerID {
            insertSample(into: pid, frontmostOnly: false, result: &result)
        }
        emit(result)
    }

    @MainActor private static func insertSample(
        into pid: pid_t, frontmostOnly: Bool, result: inout [String: Any]
    ) {
        func fixtureIsEligible() -> Bool {
            guard NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == peerID else { return false }
            if !frontmostOnly { return true }
            let frontmost = NSWorkspace.shared.frontmostApplication
            return frontmost?.processIdentifier == pid && frontmost?.bundleIdentifier == peerID
        }

        if fixtureIsEligible() {
            let trusted = AXIsProcessTrusted()
            let canPost = CGPreflightPostEventAccess()
            result["accessibility_trusted"] = trusted
            result["posting_preflight"] = canPost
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
                if status == .success, settable.boolValue, fixtureIsEligible() {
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
                guard fixtureIsEligible() else { return }
                down.postToPid(pid)
                up.postToPid(pid)
                result["fixture_pid_post_attempted"] = true
            }
        }
    }
}

@MainActor private final class PhysicalShortcutProbe {
    private static let signature: OSType = 0x484c_5052
    private static let id: UInt32 = 2
    private static let timeout: TimeInterval = 10
    private var callbackUptime: TimeInterval?
    var delivered: Bool { callbackUptime != nil }

    func wait() -> [String: Any] {
        let target = GetEventDispatcherTarget()
        var handler: EventHandlerRef?
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(
            target, physicalShortcutHandler, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
        var receipt: [String: Any] = [
            "physical_hotkey_handler_status": status,
            "physical_hotkey_delivered": false,
        ]
        guard status == noErr, let handler else { return receipt }
        defer { RemoveEventHandler(handler) }

        let hotkeyID = EventHotKeyID(signature: Self.signature, id: Self.id)
        for (key, name) in [(kVK_ANSI_K, "K"), (kVK_ANSI_J, "J"), (kVK_ANSI_L, "L")] {
            var registration: EventHotKeyRef?
            let registrationStatus = RegisterEventHotKey(
                UInt32(key), UInt32(cmdKey | optionKey | shiftKey), hotkeyID, target, 0, &registration)
            receipt["physical_hotkey_registration_status"] = registrationStatus
            guard registrationStatus == noErr, let registration else { continue }
            defer { UnregisterEventHotKey(registration) }

            let timer = Timer(timeInterval: Self.timeout, repeats: false) { _ in
                MainActor.assumeIsolated { Self.stopWaiting() }
            }
            RunLoop.main.add(timer, forMode: .common)
            defer { timer.invalidate() }
            let chord = "Option-Shift-Command-\(name)"
            emit(["event": "physical_hotkey_ready", "chord": chord, "timeout_seconds": Self.timeout])
            NSApp.run()
            receipt["physical_hotkey_chord"] = chord
            receipt["physical_hotkey_delivered"] = delivered
            receipt["physical_hotkey_callback_uptime"] = callbackUptime
            return receipt
        }
        return receipt
    }

    private static func stopWaiting() {
        NSApp.stop(nil)
        // A timer can stop the loop while it is waiting for an event.
        if let wake = NSEvent.otherEvent(
            with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0
        ) {
            NSApp.postEvent(wake, atStart: true)
        }
    }

    fileprivate func receive(_ id: EventHotKeyID) -> Bool {
        guard id.signature == Self.signature, id.id == Self.id else { return false }
        if callbackUptime == nil { callbackUptime = ProcessInfo.processInfo.systemUptime }
        Self.stopWaiting()
        return true
    }
}

private func physicalShortcutHandler(
    _ next: EventHandlerCallRef?, _ event: EventRef?, _ userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let event, let userData else { return OSStatus(eventNotHandledErr) }
    var hotkeyID = EventHotKeyID()
    let status = GetEventParameter(
        event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
        MemoryLayout<EventHotKeyID>.size, nil, &hotkeyID)
    guard status == noErr else { return OSStatus(eventNotHandledErr) }
    let address = UInt(bitPattern: userData)
    let handled = MainActor.assumeIsolated {
        guard let pointer = UnsafeRawPointer(bitPattern: address) else { return false }
        return Unmanaged<PhysicalShortcutProbe>.fromOpaque(pointer).takeUnretainedValue().receive(hotkeyID)
    }
    return handled ? noErr : OSStatus(eventNotHandledErr)
}
