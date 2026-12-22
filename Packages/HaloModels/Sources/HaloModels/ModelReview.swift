import CryptoKit
import Foundation
import HaloCore

/// Reads what a Hugging Face repository is, before Halo downloads anything large (add-model-browser D4).
///
/// Two kinds of request, both under one `ModelEgressPolicy` permit, so Offline cancels a review between them and a
/// permit that Offline revoked can never be revived:
///
/// 1. `GET /api/models/<repo>?blobs=true`: the current commit and, in the same reply, the file list with sizes and
///    LFS digests, the license, and the private and gated flags.
/// 2. `GET /<repo>/resolve/<commit>/<file>` for the small settings files, read and hashed in memory. No weight
///    address is ever requested, so no code from a repository reaches the Mac.
///
/// The weights come from the file list's LFS digests, so every downloaded file has a SHA-256 before the download
/// starts. A repository with a second copy of its weights keeps only the files its index names, because
/// `HaloLoader` merges every safetensors file in the spec.
public struct ModelReview: Sendable {
    /// Request 1's bound: the reply carries the file list as well as the model card's data.
    static let metadataLimit = 1_024 * 1_024
    /// A chat template over this is not made for chat (D4).
    static let templateLimit = 64 * 1_024
    /// What each settings file may weigh. `tokenizer_config.json` is generous because Gemma 3's is over 1 MB.
    static let settingsLimits = [
        "config.json": 256 * 1_024,
        "generation_config.json": 64 * 1_024,
        "tokenizer_config.json": 4 * 1_024 * 1_024,
        "chat_template.jinja": templateLimit,
        "chat_template.json": templateLimit,
        "model.safetensors.index.json": 4 * 1_024 * 1_024,
        "tokenizer.json": 64 * 1_024 * 1_024,
    ]
    /// The one weight file of a repository without an index.
    static let singleWeightFile = "model.safetensors"

    private let egress: ModelEgressPolicy
    private let fetch: @Sendable (URL, Int) async throws -> HubMetadataResponse

    public init(egress: ModelEgressPolicy) {
        self.init(egress: egress, protocolClasses: nil)
    }

    init(egress: ModelEgressPolicy, protocolClasses: [AnyClass]?) {
        let transport = HubMetadataHTTP(protocolClasses: protocolClasses, timeout: 60)
        self.init(egress: egress) { try await transport.fetch($0, maximumBytes: $1, readsPagination: false) }
    }

    init(egress: ModelEgressPolicy, fetch: @escaping @Sendable (URL, Int) async throws -> HubMetadataResponse) {
        self.egress = egress
        self.fetch = fetch
    }

    /// The model a repository names, pinned to its current commit. Throws `ModelReviewRefusal`.
    public func inspect(repository: String, addedAt: Date = .now) async throws -> AddedModel {
        guard HubRepository.isValid(repository) else { throw ModelReviewRefusal.notARepository }
        let permit = egress.permit()
        let snapshot = try await metadata(repository, permit: permit)
        let files = try await settings(repository, snapshot: snapshot, permit: permit)
        let spec = ModelSpec(
            id: HubRepository.modelID(repository: repository, revision: snapshot.sha), repo: repository,
            revision: snapshot.sha, files: files.all, license: snapshot.license,
            attribution: "Published by \(repository.prefix { $0 != "/" }) on Hugging Face.")
        return try AddedModel(spec: spec, config: files.config, addedAt: addedAt)
    }

    // MARK: Request 1

    private func metadata(_ repository: String, permit: ModelEgressPolicy.Permit) async throws -> Snapshot {
        var components = URLComponents(url: HubHost.url, resolvingAgainstBaseURL: false)!
        components.path = "/api/models/\(repository)"
        components.queryItems = [URLQueryItem(name: "blobs", value: "true")]
        guard let url = components.url else { throw ModelReviewRefusal.notARepository }
        let response = try await request(url, limit: Self.metadataLimit, permit: permit)
        // Without an account the Hub answers 401 for a name that does not exist as well as for a private model, so
        // a typing error must not ask for an account (D4, confirmed against the live API on 2026-12-21).
        switch response.status {
        case 200: break
        case 401, 404: throw ModelReviewRefusal.notFound
        case 403: throw ModelReviewRefusal.needsAccount
        case 429: throw ModelReviewRefusal.rateLimited
        // Here a redirect means the repository was renamed, so its old name is no longer a model Halo can pin.
        case let status where HubHost.isRedirect(status): throw ModelReviewRefusal.notFound
        default: throw ModelReviewRefusal.unreadable
        }
        guard let snapshot = try? JSONDecoder().decode(Snapshot.self, from: response.body) else {
            throw ModelReviewRefusal.unreadable
        }
        guard !snapshot.isRestricted else { throw ModelReviewRefusal.needsAccount }
        guard HubRepository.isLowerHex(snapshot.sha, length: 40) else { throw ModelReviewRefusal.unreadable }
        return snapshot
    }

    // MARK: Request 2

    private struct Settings {
        var all: [ModelFile]
        var config: Data
    }

    private func settings(
        _ repository: String, snapshot: Snapshot, permit: ModelEgressPolicy.Permit
    ) async throws -> Settings {
        let siblings = try Self.siblings(snapshot)
        guard siblings["config.json"] != nil, siblings["tokenizer.json"] != nil else {
            throw ModelReviewRefusal.notAnMLXModel
        }
        var read: [String: Data] = [:]
        var files: [ModelFile] = []
        for path in Self.settingsLimits.keys.sorted() {
            guard let entry = siblings[path] else { continue }
            guard let limit = Self.settingsLimits[path], entry.size <= Int64(limit) else {
                throw path.hasPrefix("chat_template") ? ModelReviewRefusal.notForChat : ModelReviewRefusal.unreadable
            }
            // A tokenizer the publisher keeps in LFS is already pinned by its digest, and it is the one large
            // settings file, so it is not read.
            if path == "tokenizer.json", let digest = entry.lfsSHA256 {
                files.append(ModelFile(path: path, size: entry.size, sha256: digest))
                continue
            }
            let bytes = try await body(repository, revision: snapshot.sha, path: path, limit: limit, permit: permit)
            guard bytes.count == Int(entry.size) else { throw ModelReviewRefusal.unreadable }
            read[path] = bytes
            files.append(ModelFile(path: path, size: entry.size, sha256: Self.digest(bytes)))
        }
        guard let config = read["config.json"] else { throw ModelReviewRefusal.unreadable }
        try Self.checkTokenizerConfig(read["tokenizer_config.json"], hasTemplateFile: Self.hasTemplateFile(read))
        try Self.checkTemplates(read)
        files += try Self.weights(siblings: siblings, index: read["model.safetensors.index.json"])
        return Settings(all: files, config: config)
    }

    private func body(
        _ repository: String, revision: String, path: String, limit: Int, permit: ModelEgressPolicy.Permit
    ) async throws -> Data {
        let url = HubHost.url.appending(path: "\(repository)/resolve/\(revision)").appending(path: path)
        var response = try await request(url, limit: limit, permit: permit)
        // The Hub answers a `resolve` address with one redirect to its own cache address (checked live on
        // 2026-12-21). Exactly one is followed, only back to huggingface.co, and the permit is asked again.
        if HubHost.isRedirect(response.status), let location = response.location,
            let next = HubHost.sameHostRedirect(location, from: url)
        {
            response = try await request(next, limit: limit, permit: permit)
        }
        switch response.status {
        case 200: return response.body
        case 401, 404: throw ModelReviewRefusal.notFound
        case 403: throw ModelReviewRefusal.needsAccount
        case 429: throw ModelReviewRefusal.rateLimited
        default: throw ModelReviewRefusal.unreadable
        }
    }

    private func request(
        _ url: URL, limit: Int, permit: ModelEgressPolicy.Permit
    ) async throws -> HubMetadataResponse {
        try Task.checkCancellation()
        do {
            return try await egress.request(permit) { try await fetch(url, limit) }
        } catch ModelEgressPolicy.Refusal.offline {
            throw ModelReviewRefusal.offline
        } catch is HubMetadataError {
            throw ModelReviewRefusal.unreadable
        } catch {
            // Offline revokes the permit, which ends the request like any other cancellation.
            if !Task.isCancelled, egress.isOffline { throw ModelReviewRefusal.offline }
            if let failure = error as? URLError, failure.code != .cancelled { throw ModelReviewRefusal.unreachable }
            throw error is URLError ? CancellationError() : error
        }
    }

    // MARK: Reading the reply

    /// One file of the repository as the file list states it.
    struct Sibling: Sendable {
        let size: Int64
        let lfsSHA256: String?
    }

    private static func siblings(_ snapshot: Snapshot) throws -> [String: Sibling] {
        guard let listed = snapshot.siblings, listed.count <= 4_096 else {
            throw ModelReviewRefusal.unverifiableFiles
        }
        var entries: [String: Sibling] = [:]
        for file in listed {
            guard file.rfilename.utf8.count <= 1_024 else { throw ModelReviewRefusal.unverifiableFiles }
            // Only a digest the file list pins at this commit, with a byte count that agrees, can stand for a file.
            if let lfs = file.lfs {
                guard HubRepository.isLowerHex(lfs.sha256, length: 64), (file.size ?? lfs.size) == lfs.size else {
                    throw ModelReviewRefusal.unverifiableFiles
                }
            }
            guard let size = file.size ?? file.lfs?.size, size >= 0 else { continue }
            guard entries.updateValue(Sibling(size: size, lfsSHA256: file.lfs?.sha256), forKey: file.rfilename) == nil
            else { throw ModelReviewRefusal.unverifiableFiles }
        }
        return entries
    }

    private static func hasTemplateFile(_ read: [String: Data]) -> Bool {
        read["chat_template.jinja"] != nil || read["chat_template.json"] != nil
    }

    private static func checkTokenizerConfig(_ bytes: Data?, hasTemplateFile: Bool) throws {
        guard let bytes else {
            guard hasTemplateFile else { throw ModelReviewRefusal.notForChat }
            return
        }
        guard let object = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any] else {
            throw ModelReviewRefusal.unreadable
        }
        guard object["auto_map"] == nil else { throw ModelReviewRefusal.ownCode }
        guard !hasTemplateFile else { return }
        // The tokenizer library reads a template from the file or from this key; one of the two must be there. The
        // key holds one template, or a list of named ones.
        let templates: [String] =
            if let template = object["chat_template"] as? String {
                [template]
            } else {
                (object["chat_template"] as? [[String: Any]] ?? []).compactMap { $0["template"] as? String }
            }
        guard !templates.isEmpty, templates.allSatisfy({ (1...templateLimit).contains($0.utf8.count) }) else {
            throw ModelReviewRefusal.notForChat
        }
    }

    private static func checkTemplates(_ read: [String: Data]) throws {
        for path in ["chat_template.jinja", "chat_template.json"] {
            guard let bytes = read[path] else { continue }
            guard let text = String(data: bytes, encoding: .utf8),
                !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { throw ModelReviewRefusal.notForChat }
        }
    }

    /// The weight files: the ones the index names, or `model.safetensors` alone. Every one needs an LFS digest the
    /// file list pins, so the download checks each against it.
    private static func weights(siblings: [String: Sibling], index: Data?) throws -> [ModelFile] {
        var names: Set<String>
        if let index {
            guard let object = (try? JSONSerialization.jsonObject(with: index)) as? [String: Any],
                let map = object["weight_map"] as? [String: String]
            else { throw ModelReviewRefusal.notAnMLXModel }
            names = Set(map.values)
            guard !names.isEmpty, names.allSatisfy({ $0.hasSuffix(".safetensors") }) else {
                throw ModelReviewRefusal.notAnMLXModel
            }
        } else {
            guard siblings[singleWeightFile] != nil else { throw ModelReviewRefusal.notAnMLXModel }
            names = [singleWeightFile]
        }
        return try names.sorted().map { name in
            // Converters often keep the original model's index, so this can be an MLX model all the same.
            guard let entry = siblings[name] else { throw ModelReviewRefusal.missingWeights }
            guard let digest = entry.lfsSHA256, entry.size > 0 else { throw ModelReviewRefusal.unverifiableFiles }
            return ModelFile(path: name, size: entry.size, sha256: digest)
        }
    }

    static func digest(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    /// `GET /api/models/<repo>?blobs=true`, decoded strictly and only as far as Halo needs it.
    struct Snapshot: Decodable, Sendable {
        let sha: String
        let isPrivate: Bool
        let gated: Bool
        /// The license as the publisher states it, empty when none is stated.
        let license: String
        let siblings: [File]?

        var isRestricted: Bool { isPrivate || gated }

        /// The publisher's words as one short line: Settings and About show them, so a card cannot fill the sheet or
        /// turn its text around.
        static func oneLine(_ text: String) -> String {
            let shown = text.unicodeScalars.filter {
                !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0)
            }
            let line = String(String.UnicodeScalarView(shown)).trimmingCharacters(in: .whitespaces)
            return line.count > 80 ? "\(line.prefix(79))\u{2026}" : line
        }

        struct File: Decodable, Sendable {
            struct LFS: Decodable, Sendable {
                let sha256: String
                let size: Int64
            }

            let rfilename: String
            let size: Int64?
            let lfs: LFS?
        }

        struct Card: Decodable, Sendable {
            let license: String
            let licenseName: String?

            enum CodingKeys: String, CodingKey {
                case license
                case licenseName = "license_name"
            }

            init(from decoder: any Decoder) throws {
                let box = try decoder.container(keyedBy: CodingKeys.self)
                licenseName = try? box.decodeIfPresent(String.self, forKey: .licenseName)
                // The card states one license, several, or none. An unexpected shape is never a refusal (D4).
                if let one = (try? box.decodeIfPresent(String.self, forKey: .license)) ?? nil {
                    license = one
                } else if let many = (try? box.decodeIfPresent([String].self, forKey: .license)) ?? nil {
                    license = many.joined(separator: ", ")
                } else {
                    license = ""
                }
            }
        }

        enum CodingKeys: String, CodingKey {
            case sha, gated, cardData, siblings
            case isPrivate = "private"
        }

        init(from decoder: any Decoder) throws {
            let box = try decoder.container(keyedBy: CodingKeys.self)
            sha = try box.decode(String.self, forKey: .sha)
            isPrivate = ((try? box.decodeIfPresent(Bool.self, forKey: .isPrivate)) ?? nil) ?? false
            // The Hub spells an access gate as false, as null, or as a mode string ("manual" on 2026-12-21).
            // An unknown mode is a gate too; a missing or null field is not.
            if let flag = (try? box.decodeIfPresent(Bool.self, forKey: .gated)) ?? nil {
                gated = flag
            } else {
                gated = box.contains(.gated) && (try? box.decodeNil(forKey: .gated)) != true
            }
            let card: Card? =
                isPrivate || gated ? nil : ((try? box.decodeIfPresent(Card.self, forKey: .cardData)) ?? nil)
            let stated = card?.license ?? ""
            // "other" says nothing; the publisher's own name for it does.
            license = Self.oneLine(stated == "other" ? (card?.licenseName ?? stated) : stated)
            siblings = isPrivate || gated ? nil : try box.decodeIfPresent([File].self, forKey: .siblings)
        }
    }
}
