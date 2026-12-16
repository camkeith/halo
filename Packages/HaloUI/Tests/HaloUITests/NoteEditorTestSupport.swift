import AppKit
import Foundation

@testable import HaloUI

/// A window holding one `HaloTextView` in a scroll view, as the note editor hosts it.
@MainActor struct EditorHarness {
    let window: NSWindow
    let scrollView: NSScrollView
    let textView: HaloTextView

    init(text: String = "", runs: [EditorTaintRun] = [], width: CGFloat = 760, height: CGFloat = 600) {
        try? HaloFonts.registerBundledFonts()
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled, .resizable],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        scrollView.hasVerticalScroller = true
        textView = HaloTextView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.minSize = NSSize(width: 0, height: height)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        scrollView.documentView = textView
        window.contentView = scrollView
        textView.load(text, runs: runs)
        window.makeFirstResponder(textView)
    }

    /// Lets the main run loop close the undo manager's event group.
    func endEvent() {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
    }
}

/// The HaloNotes fixtures, read by a source-relative path (design D3).
enum NoteFixtures {
    static let directory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("HaloNotes/Tests/HaloNotesTests/Fixtures")

    static var names: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).filter { $0.hasSuffix(".md") }
            .sorted()
    }

    static func text(_ name: String) throws -> String {
        let data = try Data(contentsOf: directory.appendingPathComponent(name))
        return String(decoding: data, as: UTF8.self)
    }
}

/// A pasteboard with fixed contents.
struct FakePasteboard: NotePasteboardReading {
    var strings: [NSPasteboard.PasteboardType: String] = [:]
    var datas: [NSPasteboard.PasteboardType: Data] = [:]

    var types: [NSPasteboard.PasteboardType]? { Array(strings.keys) + Array(datas.keys) }
    func data(forType dataType: NSPasteboard.PasteboardType) -> Data? {
        datas[dataType] ?? strings[dataType].map { Data($0.utf8) }
    }
    func string(forType dataType: NSPasteboard.PasteboardType) -> String? { strings[dataType] }
}

/// The App's side of pasting, with fixed launch keys: a proof is the key, then the text (and runs) it covers.
@MainActor final class FakeNotePasteboard: NotePasteboard {
    var taintRunsKey = "launch-key-1"
    var dictatedKey = "dictated-key-1"
    var keepsFormatting = true
    var attachmentPastes = 0

    func dictatedToken(for text: String) -> String { "\(dictatedKey)#\(text)" }

    func taintRunsToken(for text: String, runs: [EditorTaintRun]) -> String {
        "\(taintRunsKey)#\(NotePaste.proofInput(text: text, runs: runs))"
    }

    func isTaintRunsToken(_ token: String, for text: String, runs: [EditorTaintRun]) -> Bool {
        token == taintRunsToken(for: text, runs: runs)
    }

    func isDictatedToken(_ token: String, for text: String) -> Bool { token == dictatedToken(for: text) }

    func pasteAttachments(from pasteboard: any NotePasteboardReading, into view: HaloTextView) -> Bool {
        attachmentPastes += 1
        return true
    }
}

/// sRGB components of a color under an appearance, for comparing with a token.
@MainActor func srgb(_ color: NSColor?, dark: Bool = false) -> UInt32? {
    guard let color else { return nil }
    var value: UInt32?
    NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
        guard let resolved = color.usingColorSpace(.sRGB) else { return }
        let red = UInt32((resolved.redComponent * 255).rounded())
        let green = UInt32((resolved.greenComponent * 255).rounded())
        let blue = UInt32((resolved.blueComponent * 255).rounded())
        value = red << 16 | green << 8 | blue
    }
    return value
}
