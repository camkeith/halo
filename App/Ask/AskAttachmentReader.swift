import AppKit
import CoreText
import Darwin
import Foundation
import HaloCore
import HaloData
import HaloUI
import ImageIO
import PDFKit
import QuickLookThumbnailing
import UniformTypeIdentifiers
import Vision

/// Prepares local files for the composer (D10). No store is needed until the message is sent.
struct AskAttachmentReader {
    struct File: Sendable {
        let reference: AskAttachmentRef
        let draft: AskDraftAttachment
        let unreadableMessage: String?
        let extractedTextWasTruncated: Bool
    }

    struct Failure: Sendable {
        let message: String
    }

    struct Batch: Sendable {
        let files: [File]
        let failures: [Failure]
        let notice: String?
    }

    static func pastedText(_ text: String, ownWriting: Bool) -> File? {
        let name = "Pasted text"
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            text.utf8.count <= AskAttachmentLimits.maxFileBytes
        else { return nil }
        var excerpt = Excerpt()
        excerpt.append(text)
        let draft = AskDraftAttachment(
            data: Data(text.utf8), kind: "pasted", uti: UTType.utf8PlainText.identifier,
            extractedText: excerpt.value, lineCount: AskPaste.lineCount(text))
        return File(
            reference: AskAttachmentRef(blobHash: draft.hash, name: name, ownWriting: ownWriting), draft: draft,
            unreadableMessage: nil, extractedTextWasTruncated: excerpt.truncated)
    }

    private enum ReadError: Error { case unreadable, tooLarge }
    nonisolated private static let inlineByteLimit = 8_000_000
    nonisolated private static let thumbnailPixels = 192

    @concurrent static func read(
        _ urls: [URL], existing: Int = 0, languages: [String] = Locale.preferredLanguages
    ) async -> Batch {
        let limit = AskAttachmentLimits.accept(count: urls.count, existing: existing).accepted
        var files: [File] = []
        var failures: [Failure] = []
        var skipped = 0
        for url in urls {
            guard !Task.isCancelled else { break }
            guard files.count < limit else {
                skipped += 1
                continue
            }
            do {
                files.append(try await readFile(url, languages: languages))
            } catch ReadError.tooLarge {
                failures.append(.init(message: AskAttachmentLimits.tooLargeMessage(name: url.lastPathComponent)))
            } catch {
                failures.append(.init(message: "Couldn't attach \(url.lastPathComponent)."))
            }
        }
        let notice = AskAttachmentLimits.accept(count: files.count + skipped, existing: existing).message
        return Batch(files: files, failures: failures, notice: notice)
    }

    @concurrent private static func readFile(_ url: URL, languages: [String]) async throws -> File {
        let data = try loadBytes(url)
        let type = UTType(filenameExtension: url.pathExtension)
        var metadata = await inspect(data, as: type, languages: languages)
        if metadata.thumbnail == nil, metadata.kind == "file" {
            metadata.thumbnail = await quickLookThumbnail(url)
        }
        let text = metadata.text.value
        let draft = AskDraftAttachment(
            data: data, kind: metadata.kind, uti: type?.identifier, extractedText: text,
            pageCount: metadata.pageCount, lineCount: text.map(AskPaste.lineCount), thumbnail: metadata.thumbnail,
            retainingFileAt: data.count > inlineByteLimit ? url : nil)
        return File(
            reference: AskAttachmentRef(blobHash: draft.hash, name: url.lastPathComponent), draft: draft,
            unreadableMessage: metadata.kind == "file" ? "Can't read this kind of file" : nil,
            extractedTextWasTruncated: metadata.text.truncated)
    }

    /// Check the opened file and enforce the same limit during reads in case it grows.
    nonisolated private static func loadBytes(_ url: URL) throws -> Data {
        guard url.isFileURL else { throw ReadError.unreadable }
        let fd = url.withUnsafeFileSystemRepresentation { path in
            path.map { Darwin.open($0, O_RDONLY | O_NONBLOCK | O_CLOEXEC) } ?? -1
        }
        guard fd >= 0 else { throw ReadError.unreadable }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw ReadError.unreadable }
        let limit = Int(AskAttachmentLimits.maxFileBytes)
        guard info.st_size <= limit else { throw ReadError.tooLarge }
        var bytes = Data()
        bytes.reserveCapacity(Int(info.st_size))
        while let chunk = try handle.read(upToCount: min(1_048_576, limit - bytes.count + 1)), !chunk.isEmpty {
            guard chunk.count <= limit - bytes.count else { throw ReadError.tooLarge }
            bytes.append(chunk)
            try Task.checkCancellation()
        }
        return bytes
    }

    private struct Excerpt: Sendable {
        private(set) var value: String?
        private(set) var truncated = false
        private var remaining = AskAttachmentLimits.maxExtractedCharacters

        nonisolated mutating func append(_ text: String) {
            guard !text.isEmpty, !truncated else { return }
            let prefix = text.prefix(remaining + 1)
            truncated = prefix.count > remaining
            let kept = truncated ? prefix.dropLast() : prefix
            if value == nil { value = "" }
            value?.append(contentsOf: kept)
            remaining -= kept.count
        }
    }

    private struct Metadata: Sendable {
        var kind: String
        var text = Excerpt()
        var pageCount: Int?
        var thumbnail: Data?
    }

    @concurrent private static func inspect(_ data: Data, as type: UTType?, languages: [String]) async -> Metadata {
        if type?.conforms(to: .pdf) == true, let document = PDFDocument(data: data) {
            var result = Metadata(kind: "pdf", pageCount: document.pageCount)
            for index in 0..<document.pageCount {
                guard !result.text.truncated, !Task.isCancelled else { break }
                guard let page = document.page(at: index) else { continue }
                if index == 0 {
                    let size = CGSize(width: thumbnailPixels, height: thumbnailPixels)
                    let thumbnail = page.thumbnail(of: size, for: .cropBox)
                    var rect = CGRect(origin: .zero, size: size)
                    if let image = thumbnail.cgImage(forProposedRect: &rect, context: nil, hints: nil) {
                        result.thumbnail = downsampledPNG(image)
                    }
                }
                if let text = page.string, !text.isEmpty {
                    if result.text.value != nil { result.text.append("\n") }
                    result.text.append(text)
                }
            }
            return result
        }
        if type?.conforms(to: .image) == true, let source = CGImageSourceCreateWithData(data as CFData, nil) {
            var result = Metadata(kind: "image", thumbnail: thumbnail(source, pixels: thumbnailPixels).flatMap(png))
            if let image = thumbnail(source, pixels: 4096) {
                var request = RecognizeTextRequest()
                request.recognitionLevel = .accurate
                let supported = Set(request.supportedRecognitionLanguages.map { $0.minimalIdentifier })
                let preferred = languages.map { Locale.Language(identifier: $0) }
                    .filter { supported.contains($0.minimalIdentifier) }
                if !preferred.isEmpty { request.recognitionLanguages = preferred }
                if let observations = try? await request.perform(on: image) {
                    for observation in observations {
                        guard !result.text.truncated else { break }
                        if let text = observation.topCandidates(1).first?.string {
                            if result.text.value != nil { result.text.append("\n") }
                            result.text.append(text)
                        }
                    }
                }
            }
            return result
        }
        let isRTF = type?.conforms(to: .rtf) == true
        let isMarkdown = type?.identifier == "net.daringfireball.markdown"
        if isRTF || isMarkdown || type?.conforms(to: .text) == true {
            let text: String?
            if isRTF {
                text = NSAttributedString(rtf: data, documentAttributes: nil)?.string
            } else if data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff]) {
                text = String(data: data, encoding: .utf16)
            } else {
                text = String(data: data, encoding: .utf8).map { $0.first == "\u{FEFF}" ? String($0.dropFirst()) : $0 }
            }
            if let text {
                var result = Metadata(kind: isRTF ? "rtf" : isMarkdown ? "markdown" : "text")
                result.text.append(text)
                result.thumbnail = textThumbnail(result.text.value ?? "")
                return result
            }
        }
        return Metadata(kind: "file")
    }

    nonisolated private static func thumbnail(_ source: CGImageSource, pixels: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(
            source, 0,
            [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: pixels,
            ] as CFDictionary)
    }

    nonisolated private static func png(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let output = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(output, image, nil)
        return CGImageDestinationFinalize(output) ? data as Data : nil
    }

    nonisolated private static func downsampledPNG(_ image: CGImage) -> Data? {
        guard max(image.width, image.height) > thumbnailPixels else { return png(image) }
        let scale = CGFloat(thumbnailPixels) / CGFloat(max(image.width, image.height))
        let width = max(1, Int(CGFloat(image.width) * scale))
        let height = max(1, Int(CGFloat(image.height) * scale))
        guard let context = bitmap(width: width, height: height) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage().flatMap(png)
    }

    nonisolated private static func bitmap(width: Int, height: Int) -> CGContext? {
        CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    nonisolated private static func textThumbnail(_ text: String) -> Data? {
        let size = thumbnailPixels
        guard let context = bitmap(width: size, height: size) else { return nil }
        context.setFillColor(HaloTokens.Color.surface.nsColor.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: size, height: size))
        let attributes: [NSAttributedString.Key: Any] = [
            .init(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 14, nil),
            .init(kCTForegroundColorAttributeName as String): HaloTokens.Color.ink.nsColor.cgColor,
        ]
        let lines = text.split(maxSplits: 8, omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        for (index, line) in lines.prefix(8).enumerated() {
            let words = NSAttributedString(string: String(line.prefix(40)), attributes: attributes)
            context.textPosition = CGPoint(x: 12, y: size - 24 - index * 20)
            CTLineDraw(CTLineCreateWithAttributedString(words), context)
        }
        return context.makeImage().flatMap(png)
    }

    @concurrent private static func quickLookThumbnail(_ url: URL) async -> Data? {
        let request = QLThumbnailGenerator.Request(
            fileAt: url, size: CGSize(width: 96, height: 96), scale: 2, representationTypes: .thumbnail)
        let representation = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
        return representation.flatMap { downsampledPNG($0.cgImage) }
    }
}
