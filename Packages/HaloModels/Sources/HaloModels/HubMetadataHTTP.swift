import Foundation

/// One bounded reply from Hugging Face's metadata endpoints.
struct HubMetadataResponse: Sendable {
    let status: Int
    let body: Data
    /// The next link isolated by the transport, not the entire Link header.
    let next: String?
    /// The `Location` header of a redirect, which the caller checks before it follows one (D4).
    let location: String?

    init(status: Int, body: Data, next: String? = nil, location: String? = nil) {
        self.status = status
        self.body = body
        self.next = next
        self.location = location
    }
}

/// Metadata only: no Hub credentials, stored cookies, cached replies or automatic redirects (add-model-browser D4).
///
/// `Accept-Language` is fixed to `en`, as `HubModelFileSource` fixes it, so a lookup does not carry the person's
/// preferred languages and region. Redirects are never followed here: the transport reports the `Location` header
/// and the caller decides, so a search or an API reply can treat one as "the model was renamed" while a settings
/// file may follow exactly one redirect back to `huggingface.co`.
struct HubMetadataHTTP: Sendable {
    private let session: URLSession

    /// `timeout` bounds one whole reply. A search is one small page; a settings file may be several megabytes.
    init(protocolClasses: [AnyClass]?, timeout: TimeInterval = 15) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForResource = timeout
        configuration.httpAdditionalHeaders = ["Accept-Language": "en"]
        configuration.protocolClasses = protocolClasses
        session = URLSession(configuration: configuration, delegate: MetadataDelegate(), delegateQueue: nil)
    }

    func fetch(_ url: URL, maximumBytes: Int, readsPagination: Bool = true) async throws -> HubMetadataResponse {
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await session.bytes(for: request)
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse else { throw HubMetadataError.invalidResponse }
        guard http.statusCode == 200 else {
            return .init(
                status: http.statusCode, body: Data(), next: nil, location: http.value(forHTTPHeaderField: "Location"))
        }
        guard response.expectedContentLength <= Int64(maximumBytes) else { throw HubMetadataError.invalidResponse }
        var body = Data()
        for try await byte in bytes {
            guard body.count < maximumBytes else { throw HubMetadataError.invalidResponse }
            body.append(byte)
        }
        let next = readsPagination ? try Self.nextLink(http.value(forHTTPHeaderField: "Link")) : nil
        return .init(status: http.statusCode, body: body, next: next)
    }

    private static func nextLink(_ header: String?) throws -> String? {
        guard let header else { return nil }
        guard header.utf8.count <= 16_384 else { throw HubMetadataError.invalidCursor }
        // Commas inside angle brackets belong to the URL, not to the list of links.
        let links = header.matches(of: /<([^<>]*)>([^<>]*)/)
        let next = links.filter { match in
            match.2.split(separator: ";").contains { part in
                let value = part.trimmingCharacters(in: .whitespacesAndNewlines)
                    .trimmingCharacters(in: CharacterSet(charactersIn: ","))
                    .trimmingCharacters(in: .whitespaces)
                return value == #"rel="next""# || value == "rel=next"
            }
        }
        guard next.count <= 1 else { throw HubMetadataError.invalidCursor }
        return next.first.map { String($0.1) }
    }

    private final class MetadataDelegate: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest
        ) async -> URLRequest? { nil }

        func urlSession(
            _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge
        ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
            if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
                return (.performDefaultHandling, nil)
            }
            return (.cancelAuthenticationChallenge, nil)
        }
    }
}

/// What the metadata transport itself can refuse. The search and the review turn these into their own words.
enum HubMetadataError: Error, Equatable {
    case invalidResponse
    case invalidCursor
}

/// The one host every lookup reaches, named in the Privacy Policy and in the sheet's cartouche.
enum HubHost {
    static let name = "huggingface.co"
    static let url = URL(string: "https://huggingface.co")!

    /// A redirect target that stays on `huggingface.co` over https, resolved against the request it answers; nil
    /// for any other host, scheme, port or credentials (D4).
    static func sameHostRedirect(_ location: String, from request: URL) -> URL? {
        guard location.utf8.count <= 4_096, let url = URL(string: location, relativeTo: request)?.absoluteURL,
            let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), parts.scheme == "https",
            parts.percentEncodedHost?.lowercased() == name, parts.port == nil || parts.port == 443,
            parts.user == nil, parts.password == nil
        else { return nil }
        return url
    }

    /// True for a status that asks the client to look somewhere else.
    static func isRedirect(_ status: Int) -> Bool { (300...399).contains(status) }
}
