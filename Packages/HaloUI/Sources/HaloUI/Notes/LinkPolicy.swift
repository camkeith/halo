import Foundation

/// The App's side of every link and remote image a note shows (design D12). HaloUI decides
/// what may happen and asks; it never opens a URL or makes a request itself.
public struct LinkOpener {
    /// Opens an `http` or `https` URL in the default browser.
    public var openInBrowser: @MainActor (URL) -> Void
    /// Opens a `mailto:` URL in Mail.
    public var openInMail: @MainActor (URL) -> Void
    /// Opens one of Halo's own `halo:` links, a meeting or a note (add-small-requests D3). False when it leads to
    /// neither.
    public var openInHalo: @MainActor (URL) -> Bool
    /// Tells the owner something with nothing to choose.
    public var say: @MainActor (_ message: String) async -> Void
    /// Opens any other URL (a file, an app, another scheme) after the owner agreed.
    public var openOutside: @MainActor (URL) -> Void
    /// Asks the owner; returns true when they chose `confirmTitle`.
    public var confirm: @MainActor (_ message: String, _ confirmTitle: String) async -> Bool
    /// Fetches a remote image once through the App's ephemeral session; nil when it failed.
    public var loadImage: @MainActor (URL) async -> Data?
    /// Offline in Settings › Privacy is on: no remote image loads, even on a click.
    public var isOffline: @MainActor () -> Bool

    public init(
        openInBrowser: @escaping @MainActor (URL) -> Void,
        openInMail: @escaping @MainActor (URL) -> Void,
        openOutside: @escaping @MainActor (URL) -> Void,
        confirm: @escaping @MainActor (_ message: String, _ confirmTitle: String) async -> Bool,
        loadImage: @escaping @MainActor (URL) async -> Data?,
        isOffline: @escaping @MainActor () -> Bool = { false },
        openInHalo: @escaping @MainActor (URL) -> Bool = { _ in false },
        say: @escaping @MainActor (_ message: String) async -> Void = { _ in }
    ) {
        self.openInBrowser = openInBrowser
        self.openInMail = openInMail
        self.openOutside = openOutside
        self.confirm = confirm
        self.loadImage = loadImage
        self.isOffline = isOffline
        self.openInHalo = openInHalo
        self.say = say
    }

    /// Does nothing and refuses every question: for previews and fixtures.
    public static var inert: LinkOpener {
        LinkOpener(
            openInBrowser: { _ in }, openInMail: { _ in }, openOutside: { _ in }, confirm: { _, _ in false },
            loadImage: { _ in nil })
    }
}

/// What a click on a link that leaves Halo does (design D12, the owner rule for off-Mac links):
/// `http` and `https` open the browser, `mailto:` opens Mail, Halo's own `halo:` links stay in Halo or say that
/// they can't be opened, everything else asks first.
@MainActor public struct LinkPolicy {
    public enum Action: Equatable, Sendable {
        case browser
        case mail
        case inHalo
        /// Ask with this sentence before opening.
        case ask(String)
    }

    public nonisolated static let browserHint = "Opens in your browser"
    public nonisolated static let mailHint = "Opens in Mail"
    public nonisolated static let inHaloHint = "Opens in Halo"
    public nonisolated static let outsideHint = "Opens outside Halo"

    public let opener: LinkOpener

    public init(opener: LinkOpener) {
        self.opener = opener
    }

    public nonisolated static func action(for url: URL) -> Action {
        switch url.scheme?.lowercased() {
        case "http", "https": return .browser
        case "mailto": return .mail
        case "halo": return .inHalo
        default:
            let target = url.isFileURL ? url.path : url.absoluteString
            return .ask("Open \(target)? It opens outside Halo.")
        }
    }

    nonisolated static func unknownLink(_ url: URL) -> String {
        "Halo can't open \(url.absoluteString). It doesn't lead to a note or a meeting."
    }

    /// The help tag and accessibility hint of a link to `url`.
    public nonisolated static func hint(for url: URL) -> String {
        switch action(for: url) {
        case .browser: browserHint
        case .mail: mailHint
        case .inHalo: inHaloHint
        case .ask: outsideHint
        }
    }

    /// Opens `url` by its scheme. Browser and Mail open at once; anything else opens only after
    /// the owner agrees, and the returned task finishes when they answered or read that it can't be opened.
    @discardableResult
    public func open(_ url: URL) -> Task<Void, Never>? {
        switch Self.action(for: url) {
        case .browser:
            opener.openInBrowser(url)
            return nil
        case .mail:
            opener.openInMail(url)
            return nil
        case .inHalo:
            if opener.openInHalo(url) { return nil }
            let opener = opener
            return Task { @MainActor in await opener.say(Self.unknownLink(url)) }
        case .ask(let message):
            let opener = opener
            return Task { @MainActor in
                if await opener.confirm(message, "Open") { opener.openOutside(url) }
            }
        }
    }

    // MARK: Remote images

    /// The question before loading an image inside text from outside Halo.
    public nonisolated static func loadQuestion(host: String) -> String {
        "Load an image from \(host)? This text came from outside Halo, and loading tells \(host) that this note was opened."
    }

    /// The one question before Load All when any image is inside text from outside Halo.
    public nonisolated static func loadAllQuestion(hosts: [String]) -> String {
        let named = ListFormatter.localizedString(byJoining: hosts)
        let sites = hosts.count == 1 ? named : "these sites"
        return
            "Load images from \(named)? Some of this text came from outside Halo, and loading tells \(sites) that this note was opened."
    }

    /// What pressing Load did.
    public enum ImageLoad: Equatable, Sendable {
        /// The owner said no to the question; nothing was requested.
        case declined
        /// Offline is on; nothing was requested and nothing was asked.
        case offline
        case failed
        case loaded(Data)
    }

    /// Loads one remote image: at once when the owner wrote the text around it, after a
    /// question naming the host when the text came from outside Halo. Only `https` loads.
    public func load(_ image: RemoteImage) async -> ImageLoad {
        guard image.url.scheme?.lowercased() == "https" else { return .declined }
        if opener.isOffline() { return .offline }
        if image.isTainted, !(await opener.confirm(Self.loadQuestion(host: image.host), "Load")) { return .declined }
        return await opener.loadImage(image.url).map(ImageLoad.loaded) ?? .failed
    }

    /// Load All: the owner's images load; when any image sits in text from outside Halo, one
    /// question names every host first, and only a yes loads those too.
    public func loadAll(_ images: [RemoteImage]) async -> [URL: ImageLoad] {
        let secure = images.filter { $0.url.scheme?.lowercased() == "https" }
        if opener.isOffline() {
            var results: [URL: ImageLoad] = [:]
            for image in images { results[image.url] = .declined }
            for image in secure { results[image.url] = .offline }
            return results
        }
        var allowed = secure.filter { !$0.isTainted }
        if secure.contains(where: \.isTainted) {
            var hosts: [String] = []
            for image in secure where !hosts.contains(image.host) { hosts.append(image.host) }
            if await opener.confirm(Self.loadAllQuestion(hosts: hosts), "Load All") { allowed = secure }
        }
        var results: [URL: ImageLoad] = [:]
        for image in images { results[image.url] = .declined }
        for image in allowed where results[image.url] == .declined {
            results[image.url] = await opener.loadImage(image.url).map(ImageLoad.loaded) ?? .failed
        }
        return results
    }
}
