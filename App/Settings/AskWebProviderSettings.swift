import Foundation
import HaloCore
import Observation
import os

@MainActor @Observable final class AskWebProviderSettings {
    enum Provider: String, CaseIterable {
        case none, searxng, exa

        var title: String {
            switch self {
            case .none: "None"
            case .searxng: "SearXNG"
            case .exa: "Exa"
            }
        }
    }

    enum Failure: Error { case invalidInstance, invalidKey }

    private static let providerKey = "ask.web.provider"
    private static let instanceKey = "ask.web.searxng.instance"
    private let defaults: UserDefaults
    private let revision = AskWebProviderRevision()
    let credentials: any AskWebCredentialStore
    @ObservationIgnored var onChange: () -> Void = {}
    private(set) var provider: Provider
    private(set) var instanceURL: URL?

    init(defaults: UserDefaults, credentials: any AskWebCredentialStore) {
        self.defaults = defaults
        self.credentials = credentials
        provider = defaults.string(forKey: Self.providerKey).flatMap(Provider.init(rawValue:)) ?? .none
        instanceURL = defaults.string(forKey: Self.instanceKey).flatMap(Self.validInstance)
    }

    func configurationPermit() -> AskWebProviderRevision.Permit { revision.permit() }

    func select(_ value: Provider) {
        guard provider != value else { return }
        revision.write {
            defaults.set(value.rawValue, forKey: Self.providerKey)
            return true
        }
        provider = value
        onChange()
    }

    func saveInstance(_ text: String) throws {
        guard let url = Self.validInstance(text) else { throw Failure.invalidInstance }
        guard url != instanceURL else { return }
        revision.write {
            defaults.set(url.absoluteString, forKey: Self.instanceKey)
            return true
        }
        instanceURL = url
        onChange()
    }

    func removeInstance() {
        guard instanceURL != nil else { return }
        revision.write {
            defaults.removeObject(forKey: Self.instanceKey)
            return true
        }
        instanceURL = nil
        onChange()
    }

    /// Settings › Reset Settings: None, with no address and no key left behind. A Keychain that refuses keeps the key
    /// but not the provider, so nothing can be sent.
    func reset() {
        select(.none)
        removeInstance()
        do {
            try removeExaKey()
        } catch {
            HaloLog.llm.notice("ask web key removal failed")
        }
    }

    private static func validInstance(_ text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed, encodingInvalidCharacters: false),
            let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
            parts.scheme?.lowercased() == "https", parts.host?.isEmpty == false,
            parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil
        else { return nil }
        return url
    }

    func saveExaKey(_ text: String) throws {
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, key.utf8.allSatisfy({ (33...126).contains($0) }) else { throw Failure.invalidKey }
        try revision.write {
            try credentials.saveExaKey(key)
            return true
        }
        onChange()
    }

    func removeExaKey() throws {
        let changed = try revision.write { try credentials.removeExaKey() }
        if changed { onChange() }
    }
}
