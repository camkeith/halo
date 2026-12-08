import CryptoKit
import Foundation
import HaloCore
import Testing

/// Opt-in (`HALO_NETWORK_TESTS=1`): re-checks every `ModelRegistry` pin against the Hub (add-model-store design.md
/// D12). Never fetches a weight file: LFS and Xet files are checked by their linked SHA-256; only the small non-LFS
/// files, for which the Hub sends a git SHA-1, are fetched and hashed (about 3.3 MB with the language models and the
/// meeting models' three small files). Covers `ModelRegistry.all`, `ModelRegistry.meetings` and
/// `ModelRegistry.languageModels`. Never run by `make test` or CI.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["HALO_NETWORK_TESTS"] == "1"))
struct RegistryPinTests {
    /// Stops at the Hub's own response so the `X-Linked-*` headers are read before any CDN redirect.
    private final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest
        ) async -> URLRequest? { nil }
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration)
    }()

    private static let cases = (ModelRegistry.all + ModelRegistry.meetings + ModelRegistry.languageModels).flatMap {
        spec in
        spec.files.map { PinCase(spec: spec, file: $0) }
    }

    struct PinCase: Sendable, CustomTestStringConvertible {
        let spec: ModelSpec
        let file: ModelFile
        var testDescription: String { "\(spec.id) \(file.path)" }
    }

    @Test(arguments: cases)
    func fileMatchesItsPin(_ pin: PinCase) async throws {
        let url = URL(string: "https://huggingface.co/\(pin.spec.repo)/resolve/\(pin.spec.revision)/\(pin.file.path)")!
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        let (_, response) = try await Self.session.data(for: request, delegate: NoRedirects())
        let http = try #require(response as? HTTPURLResponse)

        #expect(http.value(forHTTPHeaderField: "X-Repo-Commit") == pin.spec.revision)
        #expect(http.value(forHTTPHeaderField: "X-Linked-Size") == String(pin.file.size))

        let etag = try #require(http.value(forHTTPHeaderField: "X-Linked-Etag"))
            .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        if etag.wholeMatch(of: /[0-9a-f]{64}/) != nil {
            #expect(etag == pin.file.sha256)
        } else if etag.wholeMatch(of: /[0-9a-f]{40}/) != nil {
            let (data, _) = try await Self.session.data(from: url)
            #expect(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == pin.file.sha256)
        } else {
            Issue.record("unexpected X-Linked-Etag \(etag)")
        }
    }
}
