import AppKit
import Darwin
import HaloCore
import HaloData
import HaloPlatform
import HaloUI
import ImageIO
import Observation
import UniformTypeIdentifiers

/// The App's paste and copy support for note editors (add-notes-editor D8, D12, D19): this launch's taint-runs proofs
/// (an HMAC of the copied text and its runs under a key made at launch and kept only in memory, a key of its own,
/// not the dictated marker's), the dictated marker check against the pasted text, Keep formatting, and attachments.
@MainActor final class NotePasteSupport: NotePasteboard {
    private let taintKey = DictationPasteMarker()
    private let dictated: DictationPasteMarker
    private let settings: NotesSettings
    let attachments: NoteAttachments

    init(settings: NotesSettings, attachments: NoteAttachments, dictated: DictationPasteMarker = .current) {
        self.settings = settings
        self.attachments = attachments
        self.dictated = dictated
    }

    func taintRunsToken(for text: String, runs: [EditorTaintRun]) -> String {
        taintKey.token(for: NotePaste.proofInput(text: text, runs: runs))
    }

    func isTaintRunsToken(_ token: String, for text: String, runs: [EditorTaintRun]) -> Bool {
        taintKey.matches(token, for: NotePaste.proofInput(text: text, runs: runs))
    }

    func isDictatedToken(_ token: String, for text: String) -> Bool { dictated.matches(token, for: text) }

    var keepsFormatting: Bool { settings.keepsFormatting }

    func pasteAttachments(from pasteboard: any NotePasteboardReading, into view: HaloTextView) -> Bool {
        attachments.paste(from: pasteboard, into: view)
    }
}

/// Pasted and dropped images and PDFs (D12): each is stored encrypted for the note and embedded as `![[name]]` at the
/// caret, as text from outside Halo. Another type, or a file over 100 MB, is refused with an inline caption under
/// the editor that the next edit or its close button dismisses.
@MainActor @Observable final class NoteAttachments {
    static let typeRefusal = "Halo keeps images and PDFs in notes. This file wasn't added."
    static let sizeRefusal = "That file is over 100 MB, so Halo didn't add it."
    static let readRefusal = "Halo couldn't read this file. It wasn't added."
    static let insertRefusal = "Halo couldn't add the attachment to the note. Paste it again."
    /// An edit removed the place a file chosen from a menu was going (add-notes-live-editing D2).
    static let placementRefusal = "The note changed where the file was going, so Halo didn't add it. Choose it again."

    /// The refusal caption showing, if any.
    var caption: String?

    @ObservationIgnored private let store: LocalStore
    /// The note a view shows (the coordinator's sessions).
    @ObservationIgnored private let noteID: @MainActor (HaloTextView) -> String?
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private var captionObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var lastPasteByView: [ObjectIdentifier: AnyObject] = [:]
    /// The adds started by pastes, for tests.
    @ObservationIgnored private(set) var pending: Task<Void, Never>?

    init(
        store: LocalStore, noteID: @escaping @MainActor (HaloTextView) -> String?,
        now: @escaping @MainActor () -> Date = Date.init
    ) {
        self.store = store
        self.noteID = noteID
        self.now = now
    }

    /// One file or image to add.
    struct Item: Sendable {
        var name: String
        var contentType: String
        var data: Data
    }

    enum Input: Sendable {
        case file(URL, contentType: String)
        case image(Item)

        @concurrent func read() async throws -> Item {
            switch self {
            case .file(let url, let type):
                let data = try Self.readFile(url)
                guard Self.matchesFileType(type, data: data) else { throw Refusal.type }
                return Item(name: url.lastPathComponent, contentType: type, data: data)
            case .image(let item): return item
            }
        }

        /// Refuse a symlink at the file URL. Check the opened file, then bound reads even if it grows.
        nonisolated static func readFile(
            _ url: URL, limit: Int = LocalStore.attachmentByteLimit, afterSizeCheck: () throws -> Void = {}
        ) throws -> Data {
            let descriptor = url.withUnsafeFileSystemRepresentation { path in
                path.map { Darwin.open($0, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW) } ?? -1
            }
            guard descriptor >= 0 else { throw Refusal.unreadable }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            defer { try? handle.close() }
            var info = stat()
            guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size >= 0 else {
                throw Refusal.unreadable
            }
            guard info.st_size <= limit else { throw Refusal.size }
            try afterSizeCheck()
            return try readBounded(limit: limit) { try handle.read(upToCount: $0) }
        }

        /// Inspect the bytes we will store, not metadata derived from the file name. Do not decode pixels.
        private nonisolated static func matchesFileType(_ type: String, data: Data) -> Bool {
            if type == "application/pdf" { return data.starts(with: "%PDF-".utf8) }
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                let identifier = CGImageSourceGetType(source)
            else { return false }
            return UTType(identifier as String)?.preferredMIMEType?.lowercased() == type
        }

        nonisolated static func readBounded(limit: Int, read: (Int) throws -> Data?) throws -> Data {
            var data = Data()
            while data.count <= limit {
                let count = min(1_048_576, limit + 1 - data.count)
                do {
                    guard let chunk = try read(count), !chunk.isEmpty else { return data }
                    data.append(chunk)
                } catch {
                    throw Refusal.unreadable
                }
            }
            throw Refusal.size
        }
    }

    /// Reads the pasteboard's file or image and adds it; true when the paste was taken (added or refused).
    func paste(from pasteboard: any NotePasteboardReading, into view: HaloTextView) -> Bool {
        guard let id = noteID(view) else { return false }
        let input: Input
        switch Self.input(from: pasteboard, at: now()) {
        case .success(let read): input = read
        case .failure(let refusal):
            show(refusal, in: view)
            return true
        }
        return add(input, noteID: id, into: view)
    }

    /// Choose Image or PDF… in the insert picker: the file as a paste of it would add it (add-small-requests D3).
    @discardableResult func add(_ url: URL, into view: HaloTextView) -> Bool {
        guard let id = noteID(view) else { return false }
        guard let type = Self.contentType(forExtension: url.pathExtension) else {
            show(.type, in: view)
            return true
        }
        return add(.file(url, contentType: type), noteID: id, into: view)
    }

    /// Image or PDF… from a menu, "/", the "+" or the picker (add-notes-live-editing D2): the file is stored as a
    /// paste's is, then written as a block where `placement` is by then, or refused with `placementRefusal` when an
    /// edit removed that place.
    @discardableResult func add(_ url: URL, into view: HaloTextView, placement: EmbedPlacement) -> Bool {
        guard let id = noteID(view) else {
            placement.stop()
            return false
        }
        guard let type = Self.contentType(forExtension: url.pathExtension) else {
            placement.stop()
            show(.type, in: view)
            return true
        }
        return add(.file(url, contentType: type), noteID: id, into: view, place: .chosen(placement))
    }

    /// Where a stored file goes: inline at a paste's place, or as a block at a chosen file's place.
    @MainActor private enum Place {
        case pasted(PasteAnchor)
        case chosen(EmbedPlacement)

        var anchor: AnyObject {
            switch self {
            case .pasted(let anchor): anchor
            case .chosen(let placement): placement
            }
        }

        /// The caption when the embed could not be written.
        var refusal: Refusal {
            switch self {
            case .pasted: .insertion
            case .chosen: .placement
            }
        }

        func stop() {
            switch self {
            case .pasted(let anchor): anchor.stop()
            case .chosen(let placement): placement.stop()
            }
        }
    }

    private func add(_ input: Input, noteID id: String, into view: HaloTextView) -> Bool {
        guard let anchor = PasteAnchor(view) else { return false }
        return add(input, noteID: id, into: view, place: .pasted(anchor))
    }

    private func add(_ input: Input, noteID id: String, into view: HaloTextView, place: Place) -> Bool {
        let anchor = place.anchor
        let viewID = ObjectIdentifier(view)
        lastPasteByView[viewID] = anchor
        let store = self.store
        let instant = now()
        let previous = pending
        let task = Task {
            defer {
                place.stop()
                if self.lastPasteByView[viewID] === anchor {
                    self.lastPasteByView[viewID] = nil
                    view.pendingAttachmentPaste = nil
                }
            }
            await previous?.value
            guard self.noteID(view) == id else {
                self.show(place.refusal, in: view)
                return
            }
            do {
                let item = try await input.read()
                guard self.noteID(view) == id else {
                    self.show(place.refusal, in: view)
                    return
                }
                let name = try await store.addAttachment(
                    noteID: id, name: item.name, contentType: item.contentType, data: item.data, taint: .thirdParty,
                    at: instant)
                await view.waitUntilNotBusy()
                if self.noteID(view) != id || !self.write(name, of: item, at: place, in: view) {
                    self.show(place.refusal, in: view)
                    try await store.discardUnreferencedAttachment(noteID: id, name: name)
                }
            } catch let refusal as Refusal {
                self.show(refusal, in: view)
            } catch StoreError.attachmentTooLarge {
                self.show(.size, in: view)
            } catch StoreError.attachmentType {
                self.show(.type, in: view)
            } catch {
                self.show(.insertion, in: view)
                HaloLog.notes.notice(
                    "notes attachment failed reason=\(DictationHistory.reason(error), privacy: .public)")
            }
        }
        pending = task
        view.pendingAttachmentPaste = task
        return true
    }

    enum Refusal: Error {
        case type
        case size
        case unreadable
        case insertion
        case placement
    }

    /// Capture the file URL or image data while the pasteboard still represents this paste.
    static func input(from pasteboard: any NotePasteboardReading, at time: Date) -> Result<Input, Refusal> {
        let types = pasteboard.types ?? []
        if types.contains(.fileURL), let string = pasteboard.string(forType: .fileURL),
            let url = URL(string: string), url.isFileURL
        {
            guard let type = contentType(forExtension: url.pathExtension) else { return .failure(.type) }
            return .success(.file(url, contentType: type))
        }
        for (pasteType, contentType, fileExtension) in NotePaste.attachmentFormats where types.contains(pasteType) {
            guard let data = pasteboard.data(forType: pasteType) else { continue }
            guard data.count <= LocalStore.attachmentByteLimit else { return .failure(.size) }
            let name = pastedName(at: time, fileExtension: fileExtension)
            return .success(.image(Item(name: name, contentType: contentType, data: data)))
        }
        return .failure(.type)
    }

    /// `Pasted image 20261207140200.png`: Obsidian's file name stamp, a fixed machine format in local time with ASCII
    /// digits, not a clock time shown to the owner, so it is built from calendar fields rather than a formatter.
    static func pastedName(at time: Date, fileExtension: String) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: time)
        let fields = [c.year, c.month, c.day, c.hour, c.minute, c.second].map { $0 ?? 0 }
        let stamp = String(
            format: "%04d%02d%02d%02d%02d%02d", fields[0], fields[1], fields[2], fields[3], fields[4], fields[5])
        return "Pasted image \(stamp).\(fileExtension)"
    }

    /// The MIME type Halo keeps for a file extension, or nil for a type it does not keep.
    static func contentType(forExtension fileExtension: String) -> String? {
        guard let type = UTType(filenameExtension: fileExtension.lowercased())?.preferredMIMEType?.lowercased(),
            LocalStore.attachmentContentTypes.contains(type)
        else { return nil }
        return type
    }

    private func write(_ name: String, of item: Item, at place: Place, in view: HaloTextView) -> Bool {
        switch place {
        case .pasted(let anchor):
            insertEmbed(name, at: anchor.location, in: view)
        case .chosen(let placement):
            view.writeEmbed(name: name, isPDF: item.contentType == "application/pdf", at: placement)
        }
    }

    private func insertEmbed(_ name: String, at location: Int?, in view: HaloTextView) -> Bool {
        let embed = "![[\(name)]]"
        let length = view.string.utf16.count
        guard let location, location <= length else { return false }
        view.setSelectedRange(NSRange(location: location, length: 0))
        return view.insert(embed, runs: [EditorTaintRun(start: 0, end: embed.utf16.count, label: .thirdParty)])
    }

    private func show(_ refusal: Refusal, in view: HaloTextView) {
        switch refusal {
        case .size: caption = Self.sizeRefusal
        case .type: caption = Self.typeRefusal
        case .unreadable: caption = Self.readRefusal
        case .insertion: caption = Self.insertRefusal
        case .placement: caption = Self.placementRefusal
        }
        if let captionObserver { NotificationCenter.default.removeObserver(captionObserver) }
        captionObserver = NotificationCenter.default.addObserver(
            forName: NSText.didChangeNotification, object: view, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismissCaption() }
        }
    }

    /// The caption's close button, or the next edit.
    func dismissCaption() {
        caption = nil
        if let captionObserver { NotificationCenter.default.removeObserver(captionObserver) }
        captionObserver = nil
    }
}

/// Follows edits in the original storage, including coordinator reloads, without changing its selection.
@MainActor private final class PasteAnchor {
    private(set) var location: Int?
    private var observer: (any NSObjectProtocol)?
    private weak var storage: NSTextStorage?

    init?(_ view: HaloTextView) {
        let offset = view.selectedRange().location
        guard let storage = view.textStorage, offset <= storage.length else { return nil }
        location = offset
        self.storage = storage
        observer = NotificationCenter.default.addObserver(
            forName: NSTextStorage.didProcessEditingNotification, object: storage, queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let storage = self?.storage, storage.editedMask.contains(.editedCharacters)
                else { return }
                self?.track(storage.editedRange, delta: storage.changeInLength)
            }
        }
    }

    private func track(_ range: NSRange, delta: Int) {
        guard let location, range.location <= location else { return }
        let oldEnd = NSMaxRange(range) - delta
        self.location = oldEnd <= location ? location + delta : nil
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }
}

/// Loads one remote image when the owner clicks Load or Load All (D12, synthesis section 8 item 10): `https` only,
/// redirects only to `https`, 15 s, at most 20 MB, through a session built from the configuration it is given
/// (production: ephemeral, no cookies, no cache, no referrer), so nothing about the owner reaches the host but the
/// request itself. The image stays in memory for that view.
final class RemoteImageLoader: Sendable {
    static let timeout: TimeInterval = 15
    static let byteLimit = 20_000_000

    enum Failure: Error, Equatable {
        case notHTTPS
        case redirectRefused
        case tooLarge
        case status
        case network
    }

    private let configuration: URLSessionConfiguration

    init(configuration: URLSessionConfiguration = RemoteImageLoader.productionConfiguration()) {
        self.configuration = configuration
    }

    /// Ephemeral, with cookies, the cache and stored credentials off.
    static func productionConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        return configuration
    }

    /// The image's bytes, or nil when it was refused or failed. The log names no host.
    func load(_ url: URL) async -> Data? {
        do {
            let data = try await fetch(url)
            HaloLog.notes.notice("notes remote load host=redacted ok=1")
            return data
        } catch {
            HaloLog.notes.notice("notes remote load host=redacted ok=0")
            return nil
        }
    }

    func fetch(_ url: URL) async throws -> Data {
        guard url.scheme?.lowercased() == "https" else { throw Failure.notHTTPS }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: Self.timeout)
        request.httpShouldHandleCookies = false
        let loading = CappedLoad(limit: Self.byteLimit)
        let session = URLSession(configuration: configuration, delegate: loading, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                loading.start(session.dataTask(with: request), continuation: continuation)
            }
        } onCancel: {
            loading.cancel()
        }
    }
}

/// One capped download: refuses a redirect to anything but `https`, a status outside 2xx and a body over the limit
/// (stopping as soon as it passes it).
private final class CappedLoad: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let limit: Int
    private let lock = NSLock()
    private var data = Data()
    private var failure: RemoteImageLoader.Failure?
    private var continuation: CheckedContinuation<Data, any Error>?
    private var task: URLSessionDataTask?

    init(limit: Int) {
        self.limit = limit
    }

    func start(_ task: URLSessionDataTask, continuation: CheckedContinuation<Data, any Error>) {
        lock.withLock {
            self.task = task
            self.continuation = continuation
        }
        task.resume()
    }

    func cancel() {
        lock.withLock { task }?.cancel()
    }

    private func fail(_ failure: RemoteImageLoader.Failure, _ task: URLSessionTask) {
        lock.withLock { if self.failure == nil { self.failure = failure } }
        task.cancel()
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guard request.url?.scheme?.lowercased() == "https" else {
            fail(.redirectRefused, task)
            completionHandler(nil)
            return
        }
        var redirected = request
        // Treat Foundation's proposed request as untrusted, even for a same-origin redirect.
        redirected.httpShouldHandleCookies = false
        for header in ["Referer", "Cookie", "Authorization"] {
            redirected.setValue(nil, forHTTPHeaderField: header)
        }
        completionHandler(redirected)
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            fail(.status, dataTask)
            completionHandler(.cancel)
            return
        }
        guard response.expectedContentLength <= Int64(limit) else {
            fail(.tooLarge, dataTask)
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let over = lock.withLock {
            self.data.append(data)
            return self.data.count > limit
        }
        if over { fail(.tooLarge, dataTask) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let (continuation, failure, data) = lock.withLock {
            let pending = self.continuation
            self.continuation = nil
            return (pending, self.failure, self.data)
        }
        if let failure {
            continuation?.resume(throwing: failure)
        } else if error != nil {
            continuation?.resume(throwing: RemoteImageLoader.Failure.network)
        } else if let http = task.response as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
            continuation?.resume(returning: data)
        } else {
            continuation?.resume(throwing: RemoteImageLoader.Failure.status)
        }
    }
}

extension LinkOpener {
    /// The live opener (D12): `http`, `https` and `mailto:` open with `NSWorkspace` on a click; every other scheme
    /// opens only after the question `LinkPolicy` asks, shown as a sheet on `window` (or an app-modal alert); remote
    /// images load through `loader`, never while `isOffline` (Settings › Privacy). The PDF sheet's delegate uses the
    /// same opener.
    @MainActor static func live(
        loader: RemoteImageLoader, window: @escaping @MainActor () -> NSWindow? = { NSApp.keyWindow },
        isOffline: @escaping @MainActor () -> Bool = { false }
    ) -> LinkOpener {
        LinkOpener(
            openInBrowser: { NSWorkspace.shared.open($0) },
            openInMail: { NSWorkspace.shared.open($0) },
            openOutside: { NSWorkspace.shared.open($0) },
            confirm: { message, confirmTitle in
                let alert = NSAlert()
                alert.messageText = message
                alert.addButton(withTitle: confirmTitle)
                alert.addButton(withTitle: "Cancel")
                if let window = window() {
                    return await alert.beginSheetModal(for: window) == .alertFirstButtonReturn
                }
                return alert.runModal() == .alertFirstButtonReturn
            },
            loadImage: { await loader.load($0) }, isOffline: isOffline,
            say: { message in
                let alert = NSAlert()
                alert.messageText = message
                if let window = window() { await alert.beginSheetModal(for: window) } else { alert.runModal() }
            })
    }
}
