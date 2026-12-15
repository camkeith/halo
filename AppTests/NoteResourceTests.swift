import AppKit
import Foundation
import HaloData
import HaloUI
import Testing

@testable import Halo

/// Attachments and remote resources (add-notes-editor D12): pasted images are stored sealed and embedded; remote
/// images load only on a click, through an ephemeral, capped, `https`-only session. Every request here goes to a
/// `URLProtocol` stub given to the loader's own configuration; nothing reaches the network.
@Suite(.serialized) @MainActor struct NoteResourceTests {
    // MARK: Attachments

    private func attachments(_ rig: NotesRig) -> NoteAttachments {
        NoteAttachments(
            store: rig.store,
            noteID: { [coordinator = rig.coordinator] view in coordinator.session(for: view)?.noteID },
            now: { [unowned rig] in rig.instant })
    }

    @Test func pastedScreenshot() async throws {
        let rig = try await NotesRig(now: NotesRig.day(7, 14, 2))
        defer { rig.close() }
        let id = try await rig.store.createNote(title: "Shots", body: "Look: ", at: rig.instant)
        let session = try await rig.open(id)
        let attachments = attachments(rig)
        session.view.setSelectedRange(NSRange(location: 6, length: 0))
        let png = Self.png()
        let pasteboard = FakeNotePasteboard()
        pasteboard.datas[.png] = png

        #expect(attachments.paste(from: pasteboard, into: session.view))
        await attachments.pending?.value
        await session.flush()

        let name = "Pasted image \(Self.stamp(rig.instant)).png"
        #expect(try await rig.body(id) == "Look: ![[\(name)]]")
        #expect(try await rig.store.noteTaintRuns(id: id).map(\.label) == [.thirdParty])
        let files = try FileManager.default.contentsOfDirectory(
            at: rig.files.root.appending(path: "Attachments"), includingPropertiesForKeys: nil)
        #expect(files.count == 1)
        let sealed = try Data(contentsOf: try #require(files.first))
        #expect(!sealed.starts(with: png.prefix(8)))
        #expect(try await rig.store.attachmentData(name: name)?.data == png)

        let store = rig.store
        let source = await ReadingSource(text: try await rig.body(id)).resolvingEmbeds(
            using: EmbedSource(attachmentData: { try? await store.attachmentData(name: $0)?.data }, note: { _ in nil }))
        let plan = ReadingRenderer.plan(source)
        #expect(plan.text.contains("\u{FFFC}"))
        #expect(!plan.text.contains("Pasted image"))
    }

    struct RawImage: Sendable {
        let pasteboardType: String
        let fileExtension: String
        let mime: String
    }

    @Test(arguments: [
        RawImage(pasteboardType: "public.jpeg", fileExtension: "jpg", mime: "image/jpeg"),
        RawImage(pasteboardType: "public.heic", fileExtension: "heic", mime: "image/heic"),
        RawImage(pasteboardType: "com.compuserve.gif", fileExtension: "gif", mime: "image/gif"),
        RawImage(pasteboardType: "org.webmproject.webp", fileExtension: "webp", mime: "image/webp"),
    ]) func rawOnlyImageBecomesAnAttachment(_ format: RawImage) async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let id = try await rig.store.createNote(title: "Raw image", body: "Look: ", at: rig.instant)
        let session = try await rig.open(id)
        let attachments = attachments(rig)
        let provider = NotePasteSupport(settings: rig.settings, attachments: attachments)
        defer { withExtendedLifetime(provider) {} }
        session.view.pasteboardProvider = provider
        session.view.setSelectedRange(NSRange(location: 6, length: 0))
        let type = NSPasteboard.PasteboardType(format.pasteboardType)
        let bytes = Data("Unchanged \(format.mime) payload".utf8)
        let pasteboard = FakeNotePasteboard()
        pasteboard.datas[type] = bytes

        try #require(session.view.readPaste(from: pasteboard, matchStyle: false))
        await attachments.pending?.value
        await session.flush()

        let name = "Pasted image \(Self.stamp(rig.instant)).\(format.fileExtension)"
        let embed = "![[\(name)]]"
        #expect(try await rig.body(id) == "Look: \(embed)")
        #expect(
            try await rig.store.noteTaintRuns(id: id) == [
                TaintRun(start: 6, end: 6 + embed.utf16.count, label: .thirdParty)
            ])
        let saved = try #require(try await rig.store.attachmentData(name: name))
        #expect(saved.contentType == format.mime)
        #expect(saved.data == bytes)
    }

    @Test func purge() async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let id = try await rig.store.createNote(title: "Shots", at: rig.instant)
        let session = try await rig.open(id)
        let attachments = attachments(rig)
        let pasteboard = FakeNotePasteboard()
        pasteboard.datas[.png] = Self.png()
        #expect(attachments.paste(from: pasteboard, into: session.view))
        await attachments.pending?.value
        await rig.coordinator.close(session)
        #expect(try Self.attachmentFiles(rig).count == 1)

        try await rig.store.deleteNoteNow(id: id)

        #expect(try Self.attachmentFiles(rig).isEmpty)
        #expect(try await rig.store.attachmentData(name: "Pasted image \(Self.stamp(rig.instant)).png") == nil)
    }

    @Test func fileOverLimitWhenQueuedPasteOpensItIsRefused() async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let file = rig.files.support.appending(path: "Growing.pdf")
        try Data("%PDF-1.7\n".utf8).write(to: file)
        let id = try await rig.store.createNote(title: "Files", body: "Keep this", at: rig.instant)
        let session = try await rig.open(id)
        let attachments = attachments(rig)
        let pasteboard = FakeNotePasteboard()
        pasteboard.strings[.fileURL] = file.absoluteString

        #expect(attachments.paste(from: pasteboard, into: session.view))
        // The paste task cannot begin until this test yields the main actor.
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: UInt64(LocalStore.attachmentByteLimit) + 1)
        try handle.close()
        await attachments.pending?.value

        #expect(attachments.caption == NoteAttachments.sizeRefusal)
        #expect(session.view.string == "Keep this")
        #expect(try await rig.store.attachmentData(name: "Growing.pdf") == nil)
        #expect(try Self.attachmentFiles(rig).isEmpty)
    }

    @Test(arguments: [false, true]) func fileURLRequiresAReadableRegularFile(directory: Bool) async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let file = rig.files.support.appending(path: "Unreadable.pdf")
        if directory { try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false) }
        let id = try await rig.store.createNote(title: "Files", body: "Keep this", at: rig.instant)
        let session = try await rig.open(id)
        let attachments = attachments(rig)
        let pasteboard = FakeNotePasteboard()
        pasteboard.strings[.fileURL] = file.absoluteString

        #expect(attachments.paste(from: pasteboard, into: session.view))
        await attachments.pending?.value

        #expect(attachments.caption == NoteAttachments.readRefusal)
        #expect(session.view.string == "Keep this")
        #expect(try await rig.store.attachmentData(name: "Unreadable.pdf") == nil)
    }

    @Test(arguments: [false, true]) func fileURLRefusesSymbolicLinks(targetIsImage: Bool) async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let target = rig.files.support.appending(path: targetIsImage ? "Original.png" : "Original.txt")
        try (targetIsImage ? Self.png() : Data("Plain text".utf8)).write(to: target)
        let link = rig.files.support.appending(path: "Linked.png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        try await expectFilePasteRefused(link, in: rig, caption: NoteAttachments.readRefusal)
    }

    @Test(arguments: ["Fake.png", "Fake.pdf"]) func fileURLRefusesDisguisedText(name: String) async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let file = rig.files.support.appending(path: name)
        try Data("Not an image or a PDF".utf8).write(to: file)

        try await expectFilePasteRefused(file, in: rig, caption: NoteAttachments.typeRefusal)
    }

    /// The note attachment files on disk; none while the folder does not exist, since the store makes it with the
    /// first attachment (merge decision M21).
    private static func attachmentFiles(_ rig: NotesRig) throws -> [String] {
        let folder = rig.files.root.appending(path: "Attachments")
        guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(atPath: folder.path)
    }

    private func expectFilePasteRefused(_ url: URL, in rig: NotesRig, caption: String) async throws {
        let id = try await rig.store.createNote(title: "Files", body: "Keep this", at: rig.instant)
        let session = try await rig.open(id)
        let attachments = attachments(rig)
        let pasteboard = FakeNotePasteboard()
        pasteboard.strings[.fileURL] = url.absoluteString

        try #require(attachments.paste(from: pasteboard, into: session.view))
        await attachments.pending?.value
        await session.flush()

        #expect(attachments.caption == caption)
        #expect(try await rig.body(id) == "Keep this")
        #expect(try await rig.store.attachmentData(name: url.lastPathComponent) == nil)
        #expect(try Self.attachmentFiles(rig).isEmpty)
    }

    @Test func fileThatGrowsAfterSizeCheckIsRefused() async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let file = rig.files.support.appending(path: "Growing.pdf")
        try Data("%PDF-1.7\n".utf8).write(to: file)
        let writer = try FileHandle(forWritingTo: file)
        defer { try? writer.close() }

        #expect(throws: NoteAttachments.Refusal.size) {
            try NoteAttachments.Input.readFile(file, limit: 32) {
                try writer.truncate(atOffset: 33)
            }
        }
        #expect(try writer.seekToEnd() == 33)
    }

    @Test func readerStopsOneBytePastTheLimitEvenWithShortReads() {
        var consumed = 0
        #expect(throws: NoteAttachments.Refusal.size) {
            try NoteAttachments.Input.readBounded(limit: 8) { requested in
                let count = min(3, requested)
                consumed += count
                return Data(count: count)
            }
        }
        #expect(consumed == 9)
    }

    @Test(arguments: ["Image.png", "Document.pdf"]) func regularFilePasteKeepsItsBytes(name: String) async throws {
        let rig = try await NotesRig()
        defer { rig.close() }
        let file = rig.files.support.appending(path: name)
        let bounds = NSRect(x: 0, y: 0, width: 50, height: 50)
        let bytes = name == "Image.png" ? Self.png() : NSView(frame: bounds).dataWithPDF(inside: bounds)
        try bytes.write(to: file)
        let id = try await rig.store.createNote(title: "Files", at: rig.instant)
        let session = try await rig.open(id)
        let attachments = attachments(rig)
        let pasteboard = FakeNotePasteboard()
        pasteboard.strings[.fileURL] = file.absoluteString

        #expect(attachments.paste(from: pasteboard, into: session.view))
        await attachments.pending?.value
        await session.flush()

        #expect(attachments.caption == nil)
        #expect(try await rig.body(id) == "![[\(name)]]")
        #expect(try await rig.store.attachmentData(name: name)?.data == bytes)
    }

    @Test func refusalsShowTheirCaptions() throws {
        let text = FileManager.default.temporaryDirectory.appending(path: "halo-notes-\(UUID().uuidString).txt")
        try Data("plain".utf8).write(to: text)
        defer { try? FileManager.default.removeItem(at: text) }
        let pasteboard = FakeNotePasteboard()
        pasteboard.strings[.fileURL] = text.absoluteString
        guard case .failure(.type) = NoteAttachments.input(from: pasteboard, at: Date()) else {
            Issue.record("a text file is refused by type")
            return
        }
        let large = FakeNotePasteboard()
        large.datas[.png] = Data(count: LocalStore.attachmentByteLimit + 1)
        guard case .failure(.size) = NoteAttachments.input(from: large, at: Date()) else {
            Issue.record("an image over 100 MB is refused by size")
            return
        }
        #expect(NoteAttachments.typeRefusal == "Halo keeps images and PDFs in notes. This file wasn't added.")
        #expect(NoteAttachments.sizeRefusal == "That file is over 100 MB, so Halo didn't add it.")
    }

    // MARK: Remote images

    @Test func productionConfigurationIsEphemeral() {
        let configuration = RemoteImageLoader.productionConfiguration()
        #expect(configuration.httpCookieStorage == nil)
        #expect(!configuration.httpShouldSetCookies)
        #expect(configuration.urlCache == nil)
        #expect(configuration.urlCredentialStorage == nil)
        #expect(configuration.requestCachePolicy == .reloadIgnoringLocalCacheData)
        #expect(configuration.timeoutIntervalForRequest == 15)
        #expect(configuration.httpAdditionalHeaders?["Referer"] == nil)
    }

    @Test func loadsAnHTTPSImageWithoutCookiesOrReferrer() async throws {
        let stub = StubImageServer.install()
        defer { StubImageServer.reset() }
        let url = try #require(URL(string: "https://images.example/one.png"))
        stub.respond(url, status: 200, body: Self.png())
        HTTPCookieStorage.shared.setCookie(
            try #require(
                HTTPCookie(properties: [.domain: "images.example", .path: "/", .name: "id", .value: "secret"])))
        defer { HTTPCookieStorage.shared.cookies(for: url)?.forEach(HTTPCookieStorage.shared.deleteCookie) }

        let data = try await StubImageServer.loader().fetch(url)

        #expect(data == Self.png())
        let request = try #require(stub.requests.first)
        #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(request.value(forHTTPHeaderField: "Referer") == nil)
    }

    @Test func aResponseOver20MBIsRefused() async throws {
        let stub = StubImageServer.install()
        defer { StubImageServer.reset() }
        let url = try #require(URL(string: "https://images.example/huge.png"))
        stub.respond(url, status: 200, body: Data(count: 21_000_000))

        await #expect(throws: RemoteImageLoader.Failure.tooLarge) { try await StubImageServer.loader().fetch(url) }
    }

    @Test func redirectsToFileOrHTTPAreRefused() async throws {
        let stub = StubImageServer.install()
        defer { StubImageServer.reset() }
        for destination in ["file:///etc/hosts", "http://images.example/plain.png"] {
            let url = try #require(URL(string: "https://images.example/moved-\(destination.count).png"))
            stub.redirect(url, to: try #require(URL(string: destination)))
            await #expect(throws: RemoteImageLoader.Failure.redirectRefused) {
                try await StubImageServer.loader().fetch(url)
            }
        }
        #expect(stub.requests.allSatisfy { $0.url?.scheme == "https" })
    }

    @Test func httpsRedirectsDropPrivateHeadersAtEveryHop() async throws {
        let stub = StubImageServer.install()
        defer { StubImageServer.reset() }
        let first = try #require(URL(string: "https://images.example/start.png"))
        let sameOrigin = try #require(URL(string: "https://images.example/next.png"))
        let otherOrigin = try #require(URL(string: "https://cdn.example/final.png"))
        let headers = ["Referer": first.absoluteString, "Cookie": "id=synthetic", "Authorization": "Bearer synthetic"]
        stub.redirect(first, to: sameOrigin, headers: headers)
        stub.redirect(sameOrigin, to: otherOrigin, headers: headers)
        let bytes = Self.png()
        stub.respond(otherOrigin, status: 200, body: bytes)

        #expect(try await StubImageServer.loader().fetch(first) == bytes)
        let requests = stub.requests
        #expect(requests.map(\.url) == [first, sameOrigin, otherOrigin])
        for request in requests.dropFirst() {
            for header in headers.keys {
                #expect(request.value(forHTTPHeaderField: header) == nil)
            }
        }
    }

    @Test func anHTTPURLIsRefusedBeforeAnyRequest() async throws {
        let stub = StubImageServer.install()
        defer { StubImageServer.reset() }
        let url = try #require(URL(string: "http://images.example/plain.png"))
        await #expect(throws: RemoteImageLoader.Failure.notHTTPS) { try await StubImageServer.loader().fetch(url) }
        #expect(await StubImageServer.loader().load(url) == nil)
        #expect(stub.requests.isEmpty)
    }

    /// Rendering a note with remote images requests nothing; Load All loads each image once.
    @Test func nothingLoadsWithoutAClickAndLoadAllLoadsEachOnce() async throws {
        let stub = StubImageServer.install()
        defer { StubImageServer.reset() }
        var text = ""
        for index in 1...3 {
            let url = try #require(URL(string: "https://images.example/\(index).png"))
            stub.respond(url, status: 200, body: Self.png())
            text += "![](https://images.example/\(index).png)\n\n"
        }
        let loader = StubImageServer.loader()
        let calls = CallCount()
        var opener = LinkOpener.live(loader: loader)
        opener.loadImage = { url in
            calls.value += 1
            return await loader.load(url)
        }
        let renderer = ReadingRenderer(
            readingStyle: ReadingStyle(defaults: .init(suiteName: "halo-notes-\(UUID().uuidString)")!),
            actions: ReadingActions(openNote: { _ in }, toggleTask: { _ in }, links: opener))
        let view = HaloTextView(frame: NSRect(x: 0, y: 0, width: 700, height: 500))
        view.isEditable = false

        renderer.render(ReadingRenderer.plan(ReadingSource(text: text)), into: view)
        await renderer.waitUntilIdle()
        try await Task.sleep(for: .milliseconds(100))
        #expect(calls.value == 0)
        #expect(stub.requests.isEmpty)

        let group = try #require(renderer.remoteImages)
        await group.loadAll()

        #expect(calls.value == 3)
        #expect(stub.requests.count == 3)
        #expect(Set(stub.requests.compactMap(\.url?.lastPathComponent)) == ["1.png", "2.png", "3.png"])
        #expect(group.states == [.loaded, .loaded, .loaded])
    }

    // MARK: Helpers

    static func png() -> Data {
        let image = NSImage(size: NSSize(width: 4, height: 4), flipped: false) { rect in
            NSColor(srgbRed: 0.2, green: 0.4, blue: 0.6, alpha: 1).setFill()
            rect.fill()
            return true
        }
        let rep = NSBitmapImageRep(data: image.tiffRepresentation!)!
        return rep.representation(using: .png, properties: [:])!
    }

    static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMddHHmmss"
        return formatter.string(from: date)
    }
}

/// A `URLProtocol` stub given only to the loader's own configuration (never registered globally): answers each URL
/// with its scripted status and body, or a redirect, and records every request it saw.
final class StubImageServer: URLProtocol, @unchecked Sendable {
    enum Reply {
        case body(Int, Data)
        case redirect(URL, [String: String])
    }

    final class Script: @unchecked Sendable {
        private let lock = NSLock()
        private var replies: [URL: Reply] = [:]
        private var seen: [URLRequest] = []

        func respond(_ url: URL, status: Int, body: Data) { lock.withLock { replies[url] = .body(status, body) } }
        func redirect(_ url: URL, to destination: URL, headers: [String: String] = [:]) {
            lock.withLock { replies[url] = .redirect(destination, headers) }
        }
        var requests: [URLRequest] { lock.withLock { seen } }

        func reply(for request: URLRequest) -> Reply? {
            lock.withLock {
                seen.append(request)
                return request.url.flatMap { replies[$0] }
            }
        }
    }

    nonisolated(unsafe) private static var script = Script()

    static func install() -> Script {
        script = Script()
        return script
    }

    static func reset() {
        script = Script()
    }

    /// A loader whose session answers from this stub.
    @MainActor static func loader() -> RemoteImageLoader {
        let configuration = RemoteImageLoader.productionConfiguration()
        configuration.protocolClasses = [StubImageServer.self]
        return RemoteImageLoader(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let reply = Self.script.reply(for: request) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        switch reply {
        case .body(let status, let body):
            let response = HTTPURLResponse(
                url: url, statusCode: status, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Length": "\(body.count)", "Content-Type": "image/png"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        case .redirect(let destination, let headers):
            let response = HTTPURLResponse(
                url: url, statusCode: 302, httpVersion: "HTTP/1.1",
                headerFields: ["Location": destination.absoluteString])!
            var redirected = URLRequest(url: destination)
            redirected.allHTTPHeaderFields = headers
            client?.urlProtocol(self, wasRedirectedTo: redirected, redirectResponse: response)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}
