import CryptoKit
import Foundation
import HaloCore
import Synchronization
import Testing

@testable import HaloModels

/// The review of a repository before a download (add-model-browser D4). The three fixtures are what Hugging Face served
/// on 2026-12-21; see `Fixtures/hub/README.md`. No test here uses the network.
@Suite struct ModelReviewTests {
    // MARK: Real repositories

    @Test(arguments: [
        ("qwen3-4b", "qwen3", "apache-2.0", ["config.json", "model.safetensors", "model.safetensors.index.json"]),
        ("gemma3-1b", "gemma3_text", "gemma", ["config.json", "model.safetensors", "model.safetensors.index.json"]),
        (
            "lfm25-1b", "lfm2", "lfm1.0",
            [
                "chat_template.jinja", "config.json", "generation_config.json", "model.safetensors",
                "model.safetensors.index.json",
            ]
        ),
    ])
    func readsARealRepository(name: String, type: String, license: String, kept: [String]) async throws {
        let hub = try FakeHub(fixture: name)
        let added = Date(timeIntervalSince1970: 1_800_000_000)
        let model = try await hub.review.inspect(repository: hub.repository, addedAt: added)
        #expect(model.modelType == type)
        #expect(model.addedAt == added)
        #expect(model.id == "\(hub.repository)@\(hub.commit)")
        #expect(model.spec.repo == hub.repository)
        #expect(model.spec.revision == hub.commit)
        #expect(model.spec.license == license)
        #expect(model.spec.attribution == "Published by \(model.spec.org) on Hugging Face.")
        #expect(
            model.spec.files.map(\.path).sorted() == (kept + ["tokenizer.json", "tokenizer_config.json"]).sorted())
        #expect(AddedModel.isWellFormed(model.spec))
        // Every file is pinned by the publisher's digest or by the digest of the bytes read at that commit.
        for file in model.spec.files {
            let listed = try #require(hub.siblings[file.path])
            #expect(file.size == listed.size)
            let digest = try listed.lfs ?? FakeHub.digest(#require(hub.bodies[file.path]))
            #expect(file.sha256 == digest)
        }
        #expect(model.geometry.textWeightBytes == hub.siblings["model.safetensors"]?.size)
        #expect(model.geometry.kvBytesPerToken > 0)
    }

    /// The commit comes from the first reply, and every later request names it; a weight file is never asked for, nor is
    /// anything Halo does not keep.
    @Test func asksOnlyForTheListAndTheSettingsFiles() async throws {
        let hub = try FakeHub(fixture: "lfm25-1b")
        _ = try await hub.review.inspect(repository: hub.repository)
        let requests = hub.requests
        #expect(requests.first == "https://huggingface.co/api/models/\(hub.repository)?blobs=true")
        #expect(
            Set(requests.dropFirst())
                == Set(
                    [
                        "chat_template.jinja", "config.json", "generation_config.json", "model.safetensors.index.json",
                        // Outside LFS, so its digest is only known once it was read.
                        "tokenizer.json", "tokenizer_config.json",
                    ].map { "https://huggingface.co/\(hub.repository)/resolve/\(hub.commit)/\($0)" }))
        let tokenizerInLFS = try FakeHub(fixture: "qwen3-4b")
        _ = try await tokenizerInLFS.review.inspect(repository: tokenizerInLFS.repository)
        #expect(!tokenizerInLFS.requests.contains { $0.hasSuffix("/tokenizer.json") })
        #expect(!(requests + tokenizerInLFS.requests).contains { $0.hasSuffix(".safetensors") })
    }

    // MARK: Refusals

    @Test(arguments: [
        "Example", "example-labs/", "../Example", "https://huggingface.co/example-labs/Example", "a/b/c",
    ])
    func anythingButANameAsksNothing(typed: String) async throws {
        let hub = FakeHub()
        await #expect(throws: ModelReviewRefusal.notARepository) { try await hub.review.inspect(repository: typed) }
        #expect(hub.requests.isEmpty)
    }

    @Test(arguments: [
        (401, ModelReviewRefusal.notFound), (404, .notFound), (307, .notFound), (403, .needsAccount),
        (429, .rateLimited), (500, .unreadable),
    ])
    func readsTheListsStatus(status: Int, refusal: ModelReviewRefusal) async throws {
        let hub = FakeHub()
        hub.listStatus = status
        await #expect(throws: refusal) { try await hub.review.inspect(repository: hub.repository) }
        #expect(hub.requests.count == 1)
    }

    @Test(arguments: [
        #""private":true,"gated":false"#, #""private":false,"gated":"manual""#, #""private":false,"gated":"auto""#,
        #""private":false,"gated":true"#, #""private":false,"gated":{"mode":"later"}"#,
    ])
    func aRestrictedModelNeedsAnAccount(flags: String) async throws {
        let hub = FakeHub()
        hub.list = Data(#"{"sha":"\#(hub.commit)",\#(flags),"siblings":"not read"}"#.utf8)
        await #expect(throws: ModelReviewRefusal.needsAccount) {
            try await hub.review.inspect(repository: hub.repository)
        }
        #expect(hub.requests.count == 1)
    }

    @Test func theLiveReplyForAGatedModelIsRefused() async throws {
        let hub = FakeHub()
        hub.list = try FakeHub.file("gated.json")
        await #expect(throws: ModelReviewRefusal.needsAccount) {
            try await hub.review.inspect(repository: "meta-llama/Llama-3.2-3B-Instruct")
        }
    }

    @Test(arguments: [#""private":false"#, #""private":false,"gated":null"#, #""gated":false"#, #""author":"x""#])
    func aMissingFlagIsNotAGate(flags: String) async throws {
        let hub = FakeHub()
        hub.listFlags = flags
        _ = try await hub.review.inspect(repository: hub.repository)
    }

    @Test(arguments: ["config.json", "tokenizer.json", "model.safetensors"])
    func aMissingFileIsNotAnMLXModel(path: String) async throws {
        let hub = FakeHub()
        hub.siblings[path] = nil
        await #expect(throws: ModelReviewRefusal.notAnMLXModel) {
            try await hub.review.inspect(repository: hub.repository)
        }
    }

    /// Popular MLX builds of picture models keep the index of the model they were made from (seen live on 2026-12-22),
    /// so the reason is the file list, not the format.
    @Test func aWeightTheIndexNamesMustBeThere() async throws {
        let hub = FakeHub()
        hub.serve("model.safetensors.index.json", #"{"weight_map":{"a":"model-00001-of-00002.safetensors"}}"#)
        await #expect(throws: ModelReviewRefusal.missingWeights) {
            try await hub.review.inspect(repository: hub.repository)
        }
    }

    @Test func anEmptyWeightFileIsRefused() async throws {
        let hub = FakeHub()
        hub.siblings["model.safetensors"] = .init(size: 0, lfs: FakeHub.fileDigest)
        await #expect(throws: ModelReviewRefusal.unverifiableFiles) {
            try await hub.review.inspect(repository: hub.repository)
        }
    }

    @Test(arguments: [4_096, 4_097]) func boundsTheFileList(count: Int) async throws {
        let hub = FakeHub()
        for index in hub.siblings.count..<count { hub.siblings["extra/\(index).txt"] = .init(size: 1) }
        if count == 4_096 {
            _ = try await hub.review.inspect(repository: hub.repository)
        } else {
            await #expect(throws: ModelReviewRefusal.unverifiableFiles) {
                try await hub.review.inspect(repository: hub.repository)
            }
        }
    }

    @Test(arguments: ["{", "[]", "{}", #"{"weight_map":{}}"#, #"{"weight_map":{"a":"weights.npz"}}"#])
    func anIndexWithoutSafetensorsIsNotAnMLXModel(index: String) async throws {
        let hub = FakeHub()
        hub.siblings["weights.npz"] = .init(size: 9, lfs: FakeHub.fileDigest)
        hub.serve("model.safetensors.index.json", index)
        await #expect(throws: ModelReviewRefusal.notAnMLXModel) {
            try await hub.review.inspect(repository: hub.repository)
        }
    }

    /// Some publishers keep a second copy of the weights. `HaloLoader` merges every safetensors file in the spec, so a
    /// second copy would double the download and break the load.
    @Test func keepsOnlyTheWeightsTheIndexNames() async throws {
        let hub = FakeHub()
        for path in ["model-1.safetensors", "model-2.safetensors", "original/consolidated.safetensors"] {
            hub.siblings[path] = .init(size: 700, lfs: FakeHub.fileDigest)
        }
        hub.serve(
            "model.safetensors.index.json",
            #"{"weight_map":{"a":"model-1.safetensors","b":"model-2.safetensors","c":"model-1.safetensors"}}"#)
        let model = try await hub.review.inspect(repository: hub.repository)
        let weights = model.spec.files.map(\.path).filter { $0.hasSuffix(".safetensors") }
        #expect(weights == ["model-1.safetensors", "model-2.safetensors"])
        #expect(model.geometry.textWeightBytes == 1_400)
    }

    @Test func aWeightWithoutADigestCannotBeChecked() async throws {
        let hub = FakeHub()
        hub.siblings["model.safetensors"]?.lfs = nil
        await #expect(throws: ModelReviewRefusal.unverifiableFiles) {
            try await hub.review.inspect(repository: hub.repository)
        }
        #expect(!hub.requests.contains { $0.hasSuffix(".safetensors") })
    }

    @Test(arguments: [
        #"{"rfilename":"a","size":3,"lfs":{"sha256":"abc","size":3}}"#,
        #"{"rfilename":"a","size":4,"lfs":{"sha256":"\#(FakeHub.fileDigest)","size":3}}"#,
        #"{"rfilename":"config.json","size":3},{"rfilename":"config.json","size":3}"#,
    ])
    func aMalformedListIsRefused(entries: String) async throws {
        let hub = FakeHub()
        hub.list = Data(#"{"sha":"\#(hub.commit)","private":false,"gated":false,"siblings":[\#(entries)]}"#.utf8)
        await #expect(throws: ModelReviewRefusal.unverifiableFiles) {
            try await hub.review.inspect(repository: hub.repository)
        }
        #expect(hub.requests.count == 1)
    }

    @Test(arguments: ["not json", "{}", #"{"sha":"main"}"#, #"{"sha":7}"#])
    func anUnreadableListIsRefused(list: String) async throws {
        let hub = FakeHub()
        hub.list = Data(list.utf8)
        await #expect(throws: ModelReviewRefusal.unreadable) {
            try await hub.review.inspect(repository: hub.repository)
        }
    }

    /// A weight name that would leave the install directory is refused even when the list holds it.
    @Test func aPathThatLeavesTheInstallIsRefused() async throws {
        let hub = FakeHub()
        hub.siblings["../../escape.safetensors"] = .init(size: 700, lfs: FakeHub.fileDigest)
        hub.serve("model.safetensors.index.json", #"{"weight_map":{"a":"../../escape.safetensors"}}"#)
        await #expect(throws: ModelReviewRefusal.unverifiableFiles) {
            try await hub.review.inspect(repository: hub.repository)
        }
    }

    @Test func itsOwnCodeIsRefused() async throws {
        let inTokenizer = FakeHub()
        inTokenizer.serve("tokenizer_config.json", #"{"chat_template":"x","auto_map":{"AutoTokenizer":["t.T",null]}}"#)
        await #expect(throws: ModelReviewRefusal.ownCode) {
            try await inTokenizer.review.inspect(repository: inTokenizer.repository)
        }
        let inConfig = FakeHub()
        inConfig.serve(
            "config.json", FakeHub.config.replacingOccurrences(of: "{\"model", with: "{\"auto_map\":{},\"model"))
        await #expect(throws: ModelReviewRefusal.ownCode) {
            try await inConfig.review.inspect(repository: inConfig.repository)
        }
    }

    @Test(arguments: [
        "{}", #"{"chat_template":""}"#, #"{"chat_template":[]}"#, #"{"chat_template":[{"name":"default"}]}"#,
        #"{"chat_template":7}"#,
    ])
    func noTemplateIsNotForChat(tokenizerConfig: String) async throws {
        let hub = FakeHub()
        hub.serve("tokenizer_config.json", tokenizerConfig)
        await #expect(throws: ModelReviewRefusal.notForChat) {
            try await hub.review.inspect(repository: hub.repository)
        }
        hub.siblings["tokenizer_config.json"] = nil
        await #expect(throws: ModelReviewRefusal.notForChat) {
            try await hub.review.inspect(repository: hub.repository)
        }
    }

    @Test(arguments: ["chat_template.jinja", "chat_template.json"])
    func aTemplateInItsOwnFilePasses(path: String) async throws {
        let hub = FakeHub()
        hub.serve("tokenizer_config.json", "{}")
        hub.serve(path, #"{"chat_template":"{{ messages }}"}"#)
        let model = try await hub.review.inspect(repository: hub.repository)
        #expect(model.spec.files.contains { $0.path == path })
        hub.serve(path, "  \n")
        await #expect(throws: ModelReviewRefusal.notForChat) {
            try await hub.review.inspect(repository: hub.repository)
        }
    }

    @Test func aListOfNamedTemplatesPasses() async throws {
        let hub = FakeHub()
        hub.serve("tokenizer_config.json", #"{"chat_template":[{"name":"default","template":"{{ messages }}"}]}"#)
        _ = try await hub.review.inspect(repository: hub.repository)
    }

    @Test(arguments: [64 * 1_024, 64 * 1_024 + 1])
    func aTemplateOverTheLimitIsNotForChat(bytes: Int) async throws {
        let inFile = FakeHub()
        inFile.serve("chat_template.jinja", String(repeating: "x", count: bytes))
        let inKey = FakeHub()
        inKey.serve("tokenizer_config.json", #"{"chat_template":"\#(String(repeating: "x", count: bytes))"}"#)
        for hub in [inFile, inKey] {
            if bytes == 64 * 1_024 {
                _ = try await hub.review.inspect(repository: hub.repository)
            } else {
                await #expect(throws: ModelReviewRefusal.notForChat) {
                    try await hub.review.inspect(repository: hub.repository)
                }
            }
        }
    }

    @Test func aSettingsFileOfAnotherLengthIsNotTheListedOne() async throws {
        let hub = FakeHub()
        hub.siblings["config.json"]?.size += 1
        await #expect(throws: ModelReviewRefusal.unreadable) {
            try await hub.review.inspect(repository: hub.repository)
        }
    }

    @Test func aSettingsFileOverItsLimitIsNotRead() async throws {
        let hub = FakeHub()
        hub.siblings["config.json"]?.size = 256 * 1_024 + 1
        await #expect(throws: ModelReviewRefusal.unreadable) {
            try await hub.review.inspect(repository: hub.repository)
        }
        #expect(!hub.requests.contains { $0.hasSuffix("/config.json") })
    }

    // MARK: License

    @Test(arguments: [
        (#"{"license":"mit"}"#, "mit"), (#"{"license":["mit","apache-2.0"]}"#, "mit, apache-2.0"),
        (#"{"license":"other","license_name":"example-1.0"}"#, "example-1.0"), (#"{"license":"other"}"#, "other"),
        ("{}", ""), ("null", ""), (#"{"license":{"id":7}}"#, ""), (#""mit""#, ""),
        (#"{"license":"two\nlines\#u{202e}"}"#, "twolines"),
    ])
    func showsTheLicenseAsStatedAndNeverRefusesForIt(card: String, license: String) async throws {
        let hub = FakeHub()
        hub.card = card
        #expect(try await hub.review.inspect(repository: hub.repository).spec.license == license)
    }

    @Test func aLongLicenseIsShortened() async throws {
        let hub = FakeHub()
        hub.card = #"{"license":"\#(String(repeating: "m", count: 5_000))"}"#
        #expect(try await hub.review.inspect(repository: hub.repository).spec.license.count == 80)
    }

    // MARK: Redirects

    /// The live answer to a `resolve` address: one relative redirect to a cache address on the same host.
    @Test func followsOneRedirectToTheSameHost() async throws {
        let hub = FakeHub()
        hub.redirect = { "/api/resolve-cache/models\($0.path)?etag=x" }
        _ = try await hub.review.inspect(repository: hub.repository)
        #expect(hub.requests.contains { $0.hasPrefix("https://huggingface.co/api/resolve-cache/models/") })
        #expect(hub.requests.allSatisfy { $0.hasPrefix("https://huggingface.co/") })
    }

    @Test func refusesASecondRedirect() async throws {
        let hub = FakeHub()
        hub.redirect = { "/again\($0.path)" }
        hub.redirectsAgain = true
        await #expect(throws: ModelReviewRefusal.unreadable) {
            try await hub.review.inspect(repository: hub.repository)
        }
        #expect(hub.requests.count == 3)
    }

    @Test(arguments: [
        "https://elsewhere.invalid/x", "http://huggingface.co/x", "https://huggingface.co:8443/x",
        "https://someone@huggingface.co/x", "//elsewhere.invalid/x", "https://huggingface.co.elsewhere.invalid/x",
        "file:///etc/hosts",
    ])
    func refusesARedirectAnywhereElse(location: String) async throws {
        let hub = FakeHub()
        hub.redirect = { _ in location }
        await #expect(throws: ModelReviewRefusal.unreadable) {
            try await hub.review.inspect(repository: hub.repository)
        }
        #expect(hub.requests.count == 2)
    }

    // MARK: Offline

    @Test func offlineAsksNothing() async throws {
        let hub = FakeHub(offline: true)
        await #expect(throws: ModelReviewRefusal.offline) {
            try await hub.review.inspect(repository: hub.repository)
        }
        #expect(hub.requests.isEmpty)
    }

    /// Offline turned on between two requests ends the review there, and turning it off again cannot revive it.
    @Test(arguments: [false, true]) @MainActor func offlineEndsAReviewBetweenRequests(turnedOffAgain: Bool) async throws
    {
        let hub = FakeHub()
        hub.beforeSettings = {
            hub.egress.setOffline(true)
            if turnedOffAgain { hub.egress.setOffline(false) }
        }
        if turnedOffAgain {
            await #expect(throws: CancellationError.self) { try await hub.review.inspect(repository: hub.repository) }
        } else {
            await #expect(throws: ModelReviewRefusal.offline) {
                try await hub.review.inspect(repository: hub.repository)
            }
        }
        #expect(hub.requests.count == 2)
    }

    @Test func noConnectionIsNotAMissingModel() async throws {
        let hub = FakeHub()
        hub.failure = URLError(.notConnectedToInternet)
        await #expect(throws: ModelReviewRefusal.unreachable) {
            try await hub.review.inspect(repository: hub.repository)
        }
    }

    // MARK: What leaves the Mac

    /// URLSession offers a redirect to its delegate, which refuses it: the caller sees the status and the address, and
    /// nothing is asked of the other host.
    @Test func theTransportFollowsNoRedirectByItself() async throws {
        RedirectingStub.requests.withLock { $0.removeAll() }
        let transport = HubMetadataHTTP(protocolClasses: [RedirectingStub.self])
        let asked = try #require(URL(string: "https://huggingface.co/api/models/example-labs/Example"))
        let response = try await transport.fetch(asked, maximumBytes: 1_024)
        #expect(response.status == 307)
        #expect(response.location == RedirectingStub.target)
        #expect(response.body.isEmpty)
        #expect(RedirectingStub.requests.withLock { $0 } == [asked])
    }

    /// Over the real transport: https to one host, no cookie, no account and a fixed language.
    @Test func theRequestsCarryNothingAboutThePerson() async throws {
        let review = ModelReview(
            egress: ModelEgressPolicy(isOffline: false), protocolClasses: [ReviewHTTPStub.self])
        ReviewHTTPStub.requests.withLock { $0.removeAll() }
        let model = try await review.inspect(repository: ReviewHTTPStub.hub.repository)
        #expect(model.modelType == "qwen3")
        let requests = ReviewHTTPStub.requests.withLock { $0 }
        #expect(requests.count > 4)
        #expect(requests.contains { $0.url?.path.hasPrefix("/cache/") == true })
        for request in requests {
            #expect(request.url?.scheme == "https")
            #expect(request.url?.host == "huggingface.co")
            #expect(request.httpMethod == "GET")
            #expect(request.value(forHTTPHeaderField: "Accept-Language") == "en")
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
            #expect(request.httpShouldHandleCookies == false)
        }
    }
}

/// A Hub that serves one repository from memory and records every address asked for.
private final class FakeHub: @unchecked Sendable {
    struct Sibling {
        var size: Int64
        var lfs: String?
    }

    static let fileDigest = String(repeating: "b", count: 64)
    static let config =
        #"{"model_type":"qwen3","num_hidden_layers":4,"num_attention_heads":4,"head_dim":8,"quantization":{"bits":4},"#
        + #""quantization_config":{"bits":4}}"#

    let repository: String
    let commit: String
    let egress: ModelEgressPolicy
    private let log = Mutex<[String]>([])
    // Set up before the review starts and read by it one request at a time.
    var siblings: [String: Sibling] = [:]
    var bodies: [String: Data] = [:]
    var list: Data?
    var listStatus = 200
    var listFlags = #""private":false,"gated":false"#
    var card = #"{"license":"mit"}"#
    var redirect: ((URL) -> String)?
    var redirectsAgain = false
    var failure: URLError?
    var beforeSettings: (@MainActor @Sendable () -> Void)?

    var requests: [String] { log.withLock { $0 } }

    init(offline: Bool = false) {
        repository = "example-labs/Example-9B-4bit"
        commit = String(repeating: "a", count: 40)
        egress = ModelEgressPolicy(isOffline: offline)
        serve("config.json", Self.config)
        serve("tokenizer_config.json", #"{"chat_template":"{{ messages }}"}"#)
        siblings["tokenizer.json"] = Sibling(size: 900, lfs: Self.fileDigest)
        siblings["model.safetensors"] = Sibling(size: 4_000, lfs: Self.fileDigest)
        siblings["README.md"] = Sibling(size: 3)
        siblings["modeling_example.py"] = Sibling(size: 3)
    }

    /// A repository as it was on 2026-12-21. Settings files other than `config.json` get a stand-in of the listed size.
    init(fixture name: String) throws {
        let data = try Self.file("\(name).json")
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        repository = reply.id
        commit = reply.sha
        egress = ModelEgressPolicy(isOffline: false)
        list = data
        let standIns = [
            "tokenizer_config.json": #"{"chat_template":"{{ messages }}"}"#, "generation_config.json": "{}",
            "model.safetensors.index.json": #"{"weight_map":{"a":"model.safetensors"}}"#,
        ]
        for file in reply.siblings {
            siblings[file.rfilename] = Sibling(size: file.size, lfs: file.lfs?.sha256)
            guard file.lfs == nil else { continue }
            var body = Data((standIns[file.rfilename] ?? "x").utf8)
            body.append(Data(repeating: 0x20, count: Int(file.size) - body.count))
            bodies[file.rfilename] = body
        }
        bodies["config.json"] = try Self.file("\(name)-config.json")
    }

    private struct Reply: Decodable {
        struct File: Decodable {
            struct LFS: Decodable { let sha256: String }
            let rfilename: String
            let size: Int64
            let lfs: LFS?
        }
        let id: String
        let sha: String
        let siblings: [File]
    }

    static func file(_ name: String) throws -> Data {
        try Data(
            contentsOf: URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/hub/\(name)"))
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func serve(_ path: String, _ text: String) {
        bodies[path] = Data(text.utf8)
        siblings[path] = Sibling(size: Int64(text.utf8.count))
    }

    var review: ModelReview {
        ModelReview(egress: egress) { [self] url, limit in try await answer(url, limit: limit) }
    }

    private var listed: Data {
        if let list { return list }
        let files = siblings.map { path, file in
            let lfs = file.lfs.map { #","lfs":{"sha256":"\#($0)","size":\#(file.size)}"# } ?? ""
            return #"{"rfilename":"\#(path)","size":\#(file.size)\#(lfs)}"#
        }
        return Data(
            #"{"sha":"\#(commit)",\#(listFlags),"cardData":\#(card),"siblings":[\#(files.joined(separator: ","))]}"#
                .utf8)
    }

    func answer(_ url: URL, limit: Int) async throws -> HubMetadataResponse {
        log.withLock { $0.append(url.absoluteString) }
        if let failure { throw failure }
        if url.path.hasPrefix("/api/models/") {
            return .init(status: listStatus, body: listStatus == 200 ? listed : Data(), location: "/api/models/renamed")
        }
        if let beforeSettings {
            self.beforeSettings = nil
            await beforeSettings()
        }
        let direct = url.path.hasPrefix("/\(repository)/resolve/\(commit)/")
        if let redirect, direct || redirectsAgain {
            return .init(status: 307, body: Data(), location: redirect(url))
        }
        guard let range = url.path.range(of: "/resolve/\(commit)/"),
            let body = bodies[String(url.path[range.upperBound...])]
        else { return .init(status: 404, body: Data()) }
        guard body.count <= limit else { throw HubMetadataError.invalidResponse }
        return .init(status: 200, body: body)
    }
}

/// The same hub behind `URLSession`, with the live redirect of a settings file.
private final class ReviewHTTPStub: URLProtocol, @unchecked Sendable {
    static let requests = Mutex<[URLRequest]>([])
    static let hub = FakeHub()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        Self.requests.withLock { $0.append(request) }
        guard let url = request.url else { return }
        let sent = self
        Task { @Sendable in
            var status = 200
            var headers: [String: String] = [:]
            var body = Data()
            if url.path.contains("/resolve/"), !url.path.hasPrefix("/cache/") {
                status = 307
                headers["Location"] = "/cache\(url.path)?etag=x"
            } else {
                let path = url.path.hasPrefix("/cache/") ? String(url.path.dropFirst("/cache".count)) : url.path
                let asked = URL(string: "https://huggingface.co\(path)")!
                guard let reply = try? await Self.hub.answer(asked, limit: .max) else { return }
                status = reply.status
                body = reply.body
            }
            guard
                let response = HTTPURLResponse(
                    url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)
            else { return }
            sent.client?.urlProtocol(sent, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !body.isEmpty { sent.client?.urlProtocol(sent, didLoad: body) }
            sent.client?.urlProtocolDidFinishLoading(sent)
        }
    }
}

/// Answers every address on huggingface.co with a redirect to another host, reported the way URLSession's own loader
/// reports one, and any other address with a body.
private final class RedirectingStub: URLProtocol, @unchecked Sendable {
    static let requests = Mutex<[URL]>([])
    static let target = "https://elsewhere.invalid/x"

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, let target = URL(string: Self.target) else { return }
        Self.requests.withLock { $0.append(url) }
        let redirects = url.host == "huggingface.co"
        guard
            let response = HTTPURLResponse(
                url: url, statusCode: redirects ? 307 : 200, httpVersion: "HTTP/1.1",
                headerFields: redirects ? ["Location": Self.target] : [:])
        else { return }
        if redirects {
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
        }
        // A refused redirect ends with its own response; a followed one has moved on to the next address by now.
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
}
