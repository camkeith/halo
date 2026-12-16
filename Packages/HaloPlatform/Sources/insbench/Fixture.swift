// `insbench fixture` (add-dictation design.md D16): a window with native and web
// text fields. Each field's text goes to `<report>/<field>.txt` whenever it changes
// (ground truth that does not depend on AX), and every key press is named from a
// fixed set in `<report>/keys.log` (never characters). `<report>/fixture.pid` and
// `<report>/focus` let `insbench keys` check the fixture is frontmost and focused.

import AppKit
import WebKit

enum FixtureField: String, CaseIterable {
    case nativeTextView = "native-textview"
    case nativeField = "native-field"
    case nativeSecure = "native-secure"
    case webTextarea = "web-textarea"
    case webContentEditable = "web-contenteditable"

    var isWeb: Bool { self == .webTextarea || self == .webContentEditable }
}

/// The fixed key names of the key log: `escape`, `space`, `f12`, `a`, `v`, else `other`.
enum KeyLogName {
    /// From a macOS virtual key code (physical position, ANSI).
    static func name(keyCode: UInt16) -> String {
        switch keyCode {
        case 53: "escape"
        case 49: "space"
        case 111: "f12"
        case 0: "a"
        case 9: "v"
        default: "other"
        }
    }

    /// From a DOM `KeyboardEvent.code` (physical position).
    static func name(domCode: String) -> String {
        switch domCode {
        case "Escape": "escape"
        case "Space": "space"
        case "F12": "f12"
        case "KeyA": "a"
        case "KeyV": "v"
        default: "other"
        }
    }
}

@MainActor
final class Fixture: NSObject, NSApplicationDelegate, WKScriptMessageHandler, WKNavigationDelegate {
    private let reportDirectory: URL
    private let initialFocus: FixtureField?
    private var window: NSWindow?
    private let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 440, height: 80))
    private let field = NSTextField(string: "")
    private let secure = NSSecureTextField(string: "")
    private var webView: WKWebView?
    private var lastWritten: [FixtureField: String] = [:]
    private var lastFocus = ""
    private var keyLog: FileHandle?
    private var pollTimer: Timer?
    private var announcedReady = false
    private var announcedFrontmost = false
    private var webLoaded = false

    init(reportDirectory: URL, focus: FixtureField?) {
        self.reportDirectory = reportDirectory
        self.initialFocus = focus
    }

    static let html = """
        <!doctype html>
        <html><head><meta charset="utf-8">
        <style>body{font:13px -apple-system;margin:12px} textarea,div{display:block;width:400px;
        min-height:48px;margin:0 0 12px;border:1px solid #888;padding:4px}</style></head>
        <body>
        <textarea id="web-textarea"></textarea>
        <div id="web-contenteditable" contenteditable></div>
        <script>
        const post = (m) => window.webkit.messageHandlers.insbench.postMessage(m);
        for (const id of ["web-textarea", "web-contenteditable"]) {
          const el = document.getElementById(id);
          el.addEventListener("input", () => {
            post({kind: "text", id: id, value: id === "web-textarea" ? el.value : el.innerText});
          });
          el.addEventListener("focus", () => post({kind: "focus", id: id}));
        }
        document.addEventListener("keydown", (e) => post({kind: "key", code: e.code}), true);
        </script>
        </body></html>
        """

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            try FileManager.default.createDirectory(at: reportDirectory, withIntermediateDirectories: true)
            let keysURL = reportDirectory.appendingPathComponent("keys.log")
            FileManager.default.createFile(atPath: keysURL.path, contents: Data())
            keyLog = try FileHandle(forWritingTo: keysURL)
            try Data("\(ProcessInfo.processInfo.processIdentifier)\n".utf8)
                .write(to: reportDirectory.appendingPathComponent("fixture.pid"))
        } catch {
            FileHandle.standardError.write(Data("insbench: cannot write the report directory\n".utf8))
            exit(1)
        }
        for item in FixtureField.allCases { write(item, "") }
        buildWindow()
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.logNativeKey(event)
            return event
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(activationChanged),
            name: NSWorkspace.didActivateApplicationNotification, object: nil)
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
    }

    private func buildWindow() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 420),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "insbench fixture"
        window.isReleasedWhenClosed = false

        let scroll = NSScrollView(frame: NSRect(x: 20, y: 320, width: 440, height: 80))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        textView.isRichText = false
        textView.autoresizingMask = [.width]
        scroll.documentView = textView
        textView.setAccessibilityIdentifier(FixtureField.nativeTextView.rawValue)

        field.frame = NSRect(x: 20, y: 284, width: 440, height: 24)
        field.setAccessibilityIdentifier(FixtureField.nativeField.rawValue)
        secure.frame = NSRect(x: 20, y: 248, width: 440, height: 24)
        secure.setAccessibilityIdentifier(FixtureField.nativeSecure.rawValue)

        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(self, name: "insbench")
        let webView = WKWebView(frame: NSRect(x: 20, y: 20, width: 440, height: 212), configuration: configuration)
        webView.navigationDelegate = self
        webView.loadHTMLString(Self.html, baseURL: nil)
        self.webView = webView

        for view in [scroll, field, secure, webView] as [NSView] { window.contentView?.addSubview(view) }
        window.center()
        window.makeKeyAndOrderFront(nil)
        self.window = window
        if let initialFocus, !initialFocus.isWeb { focus(initialFocus) }
        NSApp.activate()
        if initialFocus?.isWeb != true { announceReady() }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        webLoaded = true
        if let initialFocus, initialFocus.isWeb {
            focus(initialFocus)
            announceReady()
        }
    }

    private func focus(_ target: FixtureField) {
        guard let window else { return }
        switch target {
        case .nativeTextView: window.makeFirstResponder(textView)
        case .nativeField: window.makeFirstResponder(field)
        case .nativeSecure: window.makeFirstResponder(secure)
        case .webTextarea, .webContentEditable:
            guard let webView else { return }
            window.makeFirstResponder(webView)
            webView.evaluateJavaScript("document.getElementById('\(target.rawValue)').focus()")
        }
    }

    private func announceReady() {
        guard !announcedReady else { return }
        announcedReady = true
        emit("fixture pid=\(ProcessInfo.processInfo.processIdentifier)")
        checkFrontmost()
        // macOS 14 and later refuse `NSApp.activate()` from a process launched by a shell
        // while another app is active (cooperative activation), so after 1 s the fixture
        // asks System Events to bring its own process to the front.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            MainActor.assumeIsolated { self?.activateThroughSystemEvents() }
        }
    }

    private func activateThroughSystemEvents() {
        guard !announcedFrontmost else { return }
        let pid = ProcessInfo.processInfo.processIdentifier
        let source =
            "tell application \"System Events\" to set frontmost of "
            + "(first process whose unix id is \(pid)) to true"
        var error: NSDictionary?
        NSAppleScript(source: source)?.executeAndReturnError(&error)
        if error != nil {
            FileHandle.standardError.write(Data("insbench: System Events activation failed\n".utf8))
        }
    }

    @objc private func activationChanged(_ notification: Notification) {
        checkFrontmost()
    }

    private func checkFrontmost() {
        guard announcedReady, !announcedFrontmost else { return }
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            announcedFrontmost = true
            emit("frontmost=true")
        }
    }

    private func poll() {
        write(.nativeTextView, textView.string)
        write(.nativeField, field.stringValue)
        write(.nativeSecure, secure.stringValue)
        checkFrontmost()
        writeFocus(currentNativeFocus() ?? (webHasFocus ? lastWebFocus : "none"))
    }

    private var lastWebFocus = "none"

    private var webHasFocus: Bool {
        guard let webView, let responder = window?.firstResponder as? NSView else { return false }
        return responder === webView || responder.isDescendant(of: webView)
    }

    private func currentNativeFocus() -> String? {
        guard let responder = window?.firstResponder else { return nil }
        if responder === textView { return FixtureField.nativeTextView.rawValue }
        // A focused NSTextField edits through the window's shared field editor.
        if let editor = responder as? NSTextView, editor.isFieldEditor,
            let owner = editor.delegate as? NSTextField
        {
            if owner === secure { return FixtureField.nativeSecure.rawValue }
            if owner === field { return FixtureField.nativeField.rawValue }
        }
        return nil
    }

    private func writeFocus(_ value: String) {
        guard value != lastFocus else { return }
        lastFocus = value
        try? Data(value.utf8).write(to: reportDirectory.appendingPathComponent("focus"))
    }

    private func write(_ target: FixtureField, _ text: String) {
        guard lastWritten[target] != text else { return }
        lastWritten[target] = text
        try? Data(text.utf8).write(to: reportDirectory.appendingPathComponent("\(target.rawValue).txt"))
    }

    private func logNativeKey(_ event: NSEvent) {
        // Keys typed into the web view are logged once, by its keydown listener.
        guard !webHasFocus else { return }
        logKey(KeyLogName.name(keyCode: event.keyCode))
    }

    private func logKey(_ name: String) {
        keyLog?.write(Data("\(name)\n".utf8))
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let kind = body["kind"] as? String else { return }
        switch kind {
        case "text":
            if let id = body["id"] as? String, let target = FixtureField(rawValue: id),
                let value = body["value"] as? String
            {
                write(target, value)
            }
        case "focus":
            if let id = body["id"] as? String { lastWebFocus = id }
        case "key":
            if let code = body["code"] as? String { logKey(KeyLogName.name(domCode: code)) }
        default:
            break
        }
    }

    private func emit(_ line: String) {
        print(line)
        fflush(stdout)
    }
}

@MainActor
func runFixture(_ arguments: [String]) -> Never {
    guard let report = option("--report", in: arguments) else {
        printUsage()
        exit(2)
    }
    var focus: FixtureField?
    if let name = option("--focus", in: arguments) {
        guard let field = FixtureField(rawValue: name) else {
            printUsage()
            exit(2)
        }
        focus = field
    }
    let fixture = Fixture(reportDirectory: URL(fileURLWithPath: report), focus: focus)
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    app.mainMenu = fixtureMenu()
    app.delegate = fixture
    app.run()
    exit(0)
}

/// An Edit menu like every real app's: without it Command-V reaches the web view as key presses only and
/// nothing pastes, because AppKit dispatches `paste:` through the menu's key equivalent.
@MainActor
func fixtureMenu() -> NSMenu {
    let edit = NSMenu(title: "Edit")
    edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    let appMenu = NSMenu(title: "insbench")
    appMenu.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    let menu = NSMenu()
    for submenu in [appMenu, edit] {
        let item = NSMenuItem(title: submenu.title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        menu.addItem(item)
    }
    return menu
}

/// The value after `name` in `arguments`, if any.
func option(_ name: String, in arguments: [String]) -> String? {
    guard let index = arguments.firstIndex(of: name), arguments.indices.contains(index + 1) else { return nil }
    return arguments[index + 1]
}
