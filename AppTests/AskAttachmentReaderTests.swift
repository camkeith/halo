import AppKit
import CoreText
import HaloCore
import HaloData
import ImageIO
import Testing
import UniformTypeIdentifiers
import Vision

@testable import Halo

@Suite @MainActor struct AskAttachmentReaderTests {
    @Test func extractsTextAndThumbnailsWithoutWritingToTheLibrary() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let before = try directoryEntries(fixture.root)
        let attachments = fixture.root.appending(path: "Attachments", directoryHint: .isDirectory)
        #expect(!FileManager.default.fileExists(atPath: attachments.path))

        let pdf = try input("Fixture.pdf", in: fixture, data: makePDF())
        let rtfText = NSAttributedString(string: "RTF paragraph\nSecond line")
        let rtf = try #require(rtfText.rtf(from: NSRange(location: 0, length: rtfText.length), documentAttributes: [:]))
        let rich = try input("Fixture.rtf", in: fixture, data: rtf)
        let image = try input("Fixture.png", in: fixture, data: makeImage())
        let markdown = try input("Fixture.md", in: fixture, data: Data("# Heading\nSecond line".utf8))
        let source = try input("Fixture.swift", in: fixture, data: Data("let fixture = true".utf8))
        let binary = try input("Fixture.bin", in: fixture, data: Data([0, 1, 2, 3]))
        let batch = await AskAttachmentReader.read([pdf, rich, image, markdown, source, binary], languages: ["en-US"])
        #expect(batch.failures.isEmpty)
        #expect(batch.notice == nil)
        #expect(
            batch.files.map(\.reference.name) == [
                "Fixture.pdf", "Fixture.rtf", "Fixture.png", "Fixture.md", "Fixture.swift", "Fixture.bin",
            ])
        try #require(batch.files.count == 6)
        let drafts = batch.files.map(\.draft)
        #expect(batch.files.allSatisfy { !$0.reference.ownWriting && $0.reference.blobHash == $0.draft.hash })
        #expect(drafts[0].pageCount == 2)
        #expect(drafts[0].extractedText?.contains("First PDF page") == true)
        #expect(drafts[0].extractedText?.contains("Second PDF page") == true)
        #expect(drafts[1].extractedText == rtfText.string)
        #expect(drafts[1].lineCount == 2)
        let recognized = drafts[2].extractedText
        if recognized == nil, let reason = await textRecognitionUnavailable(try makeImage()) {
            withKnownIssue(Comment(rawValue: reason)) {
                #expect(recognized?.localizedCaseInsensitiveContains("LIGHTHOUSE") == true)
            }
        } else {
            #expect(recognized?.localizedCaseInsensitiveContains("LIGHTHOUSE") == true)
        }
        #expect(drafts[3].extractedText == "# Heading\nSecond line")
        #expect(drafts[4].extractedText == "let fixture = true")
        #expect(drafts[5].extractedText == nil)
        #expect(batch.files[5].unreadableMessage == "Can't read this kind of file")
        for draft in drafts.prefix(5) {
            let png = try #require(draft.thumbnail)
            let thumbnail = try #require(CGImageSourceCreateWithData(png as CFData, nil))
            #expect(CGImageSourceGetType(thumbnail) as String? == UTType.png.identifier)
            let rendered = try #require(CGImageSourceCreateImageAtIndex(thumbnail, 0, nil))
            #expect((1...192).contains(rendered.width))
            #expect((1...192).contains(rendered.height))
        }
        #expect(try directoryEntries(fixture.root) == before)
        #expect(!FileManager.default.fileExists(atPath: attachments.path))
    }

    @Test func rejectsAnOversizedSparseFileAndRetainsALargeDraftByURL() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let oversized = try sparseFile("Oversized.bin", in: fixture, size: AskAttachmentLimits.maxFileBytes + 1)
        let large = try sparseFile("Large.bin", in: fixture, size: 9_000_000)
        let batch = await AskAttachmentReader.read([oversized, large])
        #expect(batch.failures.map(\.message) == ["Oversized.bin is larger than 50 MB."])
        let draft = try #require(batch.files.first?.draft)
        #expect(draft.byteCount == 9_000_000)
        guard case .file(let url) = draft.content else {
            Issue.record("A large draft should retain its source URL, not its bytes")
            return
        }
        #expect(url == large)
        #expect(draft.hash == (try AskDraftAttachment(fileURL: large, kind: draft.kind)).hash)
    }

    @Test func acceptsOnlyTheFirstTenFilesAndCapsExtractedCharacters() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let long = String(repeating: "é", count: AskAttachmentLimits.maxExtractedCharacters + 1)
        let files = try (0..<14).map { index in
            try input("Fixture-\(index).txt", in: fixture, data: Data((index == 0 ? long : "text").utf8))
        }
        let batch = await AskAttachmentReader.read(files)
        #expect(batch.failures.isEmpty)
        #expect(batch.files.map(\.reference.name) == files.prefix(10).map(\.lastPathComponent))
        #expect(batch.notice == "Attached 10 of 14 files. Add up to 10 at a time.")
        let first = try #require(batch.files.first)
        #expect(first.draft.extractedText == String(long.dropLast()))
        #expect(first.extractedTextWasTruncated)
        #expect(batch.files.last?.extractedTextWasTruncated == false)
        let besideEight = await AskAttachmentReader.read(Array(files.prefix(5)), existing: 8)
        #expect(besideEight.files.count == 2)
    }

    /// Nil when Vision recognizes text on this Mac; otherwise why it cannot (issue #209). The probe runs the reader's
    /// request directly, so it excuses only a Mac where no code could read the image: on a virtual Mac without the
    /// Neural Engine (the Xcode 27 canary runner) the recognizer fails to load with `CRImageReaderError`.
    private func textRecognitionUnavailable(_ data: Data) async -> String? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return nil }
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        do {
            _ = try await request.perform(on: image)
            return nil
        } catch {
            return "Vision text recognition cannot load on this Mac: \(error)"
        }
    }

    private func input(_ name: String, in fixture: TemporaryStore, data: Data) throws -> URL {
        let url = fixture.support.appending(path: name)
        try data.write(to: url)
        return url
    }

    private func sparseFile(_ name: String, in fixture: TemporaryStore, size: Int64) throws -> URL {
        let url = try input(name, in: fixture, data: Data())
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        try file.truncate(atOffset: UInt64(size))
        return url
    }

    private func directoryEntries(_ url: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: url.path).sorted()
    }

    private func makePDF() throws -> Data {
        let data = NSMutableData()
        var bounds = CGRect(x: 0, y: 0, width: 360, height: 180)
        let consumer = try #require(CGDataConsumer(data: data as CFMutableData))
        let context = try #require(CGContext(consumer: consumer, mediaBox: &bounds, nil))
        for text in ["First PDF page", "Second PDF page"] {
            context.beginPDFPage(nil)
            draw(text, in: context, size: 24, y: 90)
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    private func makeImage() throws -> Data {
        let context = try #require(
            CGContext(
                data: nil, width: 800, height: 240, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 800, height: 240))
        draw("LIGHTHOUSE", in: context, size: 80, y: 90)
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(
            CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        try #require(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private func draw(_ text: String, in context: CGContext, size: CGFloat, y: CGFloat) {
        let attributes: [NSAttributedString.Key: Any] = [
            .init(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, size, nil),
            .init(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1),
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        context.textPosition = CGPoint(x: 32, y: y)
        CTLineDraw(line, context)
    }
}
