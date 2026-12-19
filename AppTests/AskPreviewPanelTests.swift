import AppKit
import Foundation
import PDFKit
import QuickLookThumbnailing
import Testing

/// The platform behavior the Ask preview panel relies on (add-ask design.md D10, task 1.3): a `PDFView` over
/// `PDFDocument(data:)` in an `NSPanel` that is a child of a non-activating panel becomes key there, and
/// `QLThumbnailGenerator` makes a thumbnail for an RTF file. Kept from the task 1.3 spike as a platform guard.
@Suite @MainActor struct AskPreviewPanelTests {
    @Test(.disabled(if: ProcessInfo.processInfo.environment["HALO_SKIP_CAPTURE_TESTS"] == "1"))
    func pdfPreviewBecomesKeyInAChildOfANonActivatingPanel() async throws {
        let host = SpikePanel(
            contentRect: NSRect(x: 200, y: 200, width: 480, height: 160),
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView], backing: .buffered, defer: false)
        host.level = .floating
        host.hidesOnDeactivate = false
        host.animationBehavior = .none
        defer { host.close() }
        host.makeKeyAndOrderFront(nil)

        let document = try #require(PDFDocument(data: Self.onePagePDF()))
        let preview = SpikePanel(
            contentRect: NSRect(x: 220, y: 220, width: 360, height: 420),
            styleMask: [.nonactivatingPanel, .titled, .closable, .fullSizeContentView, .utilityWindow],
            backing: .buffered, defer: false)
        preview.hidesOnDeactivate = false
        preview.animationBehavior = .none
        let pdfView = PDFView(frame: preview.contentLayoutRect)
        pdfView.document = document
        preview.contentView = pdfView
        host.addChildWindow(preview, ordered: .above)
        defer {
            host.removeChildWindow(preview)
            preview.close()
        }
        preview.makeKeyAndOrderFront(nil)
        try await waitUntil { preview.isKeyWindow }

        #expect(preview.isKeyWindow)
        #expect(preview.parent === host)
        #expect(pdfView.document?.pageCount == 1)
    }

    @Test func rtfFixtureGetsAThumbnail() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("fixture.rtf")
        let text = NSAttributedString(string: "A fixture paragraph.\nA second line.")
        let rtf = try #require(text.rtf(from: NSRange(location: 0, length: text.length), documentAttributes: [:]))
        try rtf.write(to: file)

        let request = QLThumbnailGenerator.Request(
            fileAt: file, size: CGSize(width: 48, height: 48), scale: 2, representationTypes: .thumbnail)
        let representation = try await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
        #expect(representation.type == .thumbnail)
        #expect(representation.cgImage.width > 0)
        #expect(representation.cgImage.height > 0)
    }

    private static func onePagePDF() -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 200, height: 200)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
            let context = CGContext(consumer: consumer, mediaBox: &box, nil)
        else { return Data() }
        context.beginPDFPage(nil)
        context.fill(CGRect(x: 20, y: 20, width: 60, height: 60))
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }
}

private final class SpikePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// Polls `condition` on the main actor for up to 5 s.
@MainActor private func waitUntil(_ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + waitLimit(.seconds(5))
    while !condition() {
        guard ContinuousClock.now < deadline else { return }
        try await Task.sleep(for: .milliseconds(10))
    }
}
