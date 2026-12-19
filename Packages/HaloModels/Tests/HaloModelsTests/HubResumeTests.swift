import CryptoKit
import Foundation
import HaloCore
import HuggingFace
import Synchronization
import Testing

@testable import HaloModels

/// A stubbed Hub for one 1 MiB file. The first `GET` dies after 256 KiB; a `GET` with `Range` gets the rest.
/// `canInit(with:)` accepts every request, so nothing leaves the process.
private final class StubHub: URLProtocol, @unchecked Sendable {
    static let revision = "0123456789abcdef0123456789abcdef01234567"
    static let url = "https://huggingface.co/halo-test/stub/resolve/\(revision)/blob.bin"
    static let body = Data((0..<1_048_576).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8) })
    static let digest = SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
    static let cutOff = 262_144

    struct Seen: Sendable {
        let method: String
        let url: String
        let headers: [String: String]
    }

    struct State {
        var seen: [Seen] = []
        var bodyBytesServed = 0
        var getCount = 0
        /// The client's `.incomplete` blob. The first `GET` fails only once these bytes are on disk, because a
        /// failure sent right after the body makes `URLSession` drop the undelivered bytes.
        var partialFile: URL?
    }

    static let state = Mutex(State())

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let method = request.httpMethod ?? "GET"
        let isFirstGet = Self.state.withLock { state in
            state.seen.append(
                Seen(
                    method: method, url: request.url?.absoluteString ?? "", headers: request.allHTTPHeaderFields ?? [:])
            )
            guard method == "GET" else { return false }
            state.getCount += 1
            return state.getCount == 1
        }
        var headers = [
            "X-Repo-Commit": Self.revision,
            "X-Linked-Etag": "\"\(Self.digest)\"",
            "X-Linked-Size": "\(Self.body.count)",
        ]

        if method == "HEAD" {
            respond(status: 200, headers: headers, body: nil)
            finish(failing: false)
        } else if request.value(forHTTPHeaderField: "Range") == "bytes=\(Self.cutOff)-" {
            headers["Content-Range"] = "bytes \(Self.cutOff)-\(Self.body.count - 1)/\(Self.body.count)"
            headers["Content-Length"] = "\(Self.body.count - Self.cutOff)"
            respond(status: 206, headers: headers, body: Self.body.suffix(from: Self.cutOff))
            finish(failing: false)
        } else if isFirstGet {
            headers["Content-Length"] = "\(Self.body.count)"
            respond(status: 200, headers: headers, body: Self.body.prefix(Self.cutOff))
            waitForPartialFile()
            finish(failing: true)
        } else {
            respond(status: 416, headers: [:], body: nil)
            finish(failing: false)
        }
    }

    override func stopLoading() {}

    private func respond(status: Int, headers: [String: String], body: Data?) {
        guard let url = request.url,
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)
        else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if let body {
            Self.state.withLock { $0.bodyBytesServed += body.count }
            client?.urlProtocol(self, didLoad: body)
        }
    }

    private func finish(failing: Bool) {
        if failing {
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
        } else {
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    /// Waits up to 5 s for the client to write the first `cutOff` bytes.
    private func waitForPartialFile() {
        guard let file = Self.state.withLock({ $0.partialFile }) else { return }
        let deadline = ContinuousClock.now + waitLimit(.seconds(5))
        while ContinuousClock.now < deadline {
            let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
            if size >= Self.cutOff { return }
            Thread.sleep(forTimeInterval: 0.005)
        }
    }
}

@Suite struct HubResumeTests {
    @Test func interruptedDownloadResumesWithRangeAtThePinnedURL() async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appending(path: "halo-hub-resume-\(UUID().uuidString)")
        defer { try? manager.removeItem(at: root) }
        let destination = root.appending(path: "staged/blob.bin")
        let partialFile = try HubCache(cacheDirectory: ModelStoreLocation.hubCacheDirectory(root: root))
            .incompleteBlobPath(repo: Repo.ID(namespace: "halo-test", name: "stub"), kind: .model, etag: StubHub.digest)
        StubHub.state.withLock { $0.partialFile = partialFile }

        // `make test` sets `HF_TOKEN` and `HF_ENDPOINT` for the whole run (`project.yml`, scheme test action), so the
        // assertions below show both are ignored without changing the environment while other suites run.
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubHub.self]
        let source = HubModelFileSource(root: root, session: URLSession(configuration: configuration))
        let egress = ModelEgressPolicy(isOffline: false)

        await #expect(throws: (any Error).self) {
            try await source.download(
                repo: "halo-test/stub", revision: StubHub.revision, path: "blob.bin", to: destination,
                progress: Progress(), egress: egress, permit: egress.permit())
        }
        try await source.download(
            repo: "halo-test/stub", revision: StubHub.revision, path: "blob.bin", to: destination,
            progress: Progress(), egress: egress, permit: egress.permit())

        let state = StubHub.state.withLock { $0 }
        let gets = state.seen.filter { $0.method == "GET" }
        #expect(gets.count == 2)
        #expect(gets.first?.headers["Range"] == nil)
        #expect(gets.last?.headers["Range"] == "bytes=262144-")
        #expect(state.seen.contains { $0.method == "HEAD" })
        for request in state.seen {
            // URLProtocol sees the local attempt fragment, which is not part of the HTTP request target.
            #expect(request.url.split(separator: "#").first == Substring(StubHub.url))
            #expect(request.headers["Authorization"] == nil)
        }
        let staged = try Data(contentsOf: destination)
        #expect(SHA256.hash(data: staged).map { String(format: "%02x", $0) }.joined() == StubHub.digest)
        #expect(state.bodyBytesServed == 1_048_576)
    }
}
