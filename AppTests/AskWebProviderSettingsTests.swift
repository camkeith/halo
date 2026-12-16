#if DEBUG
    import Foundation
    import HaloCore
    import HaloModels
    import Security
    import Synchronization
    import Testing
    @testable import Halo

    @MainActor struct AskWebProviderSettingsTests {
        final class MemoryCredentials: AskWebCredentialStore {
            struct State {
                var key: String?
                var reads = 0
                var writes = 0
                var refuse = false
            }
            let state = Mutex(State())
            func hasExaKey() throws -> Bool { state.withLock { $0.key != nil } }
            func readExaKey() throws -> String? {
                state.withLock {
                    $0.reads += 1
                    return $0.key
                }
            }
            func saveExaKey(_ key: String) throws {
                try state.withLock {
                    if $0.refuse { throw AskWebKeychain.Failure.keychain }
                    $0.writes += 1
                    $0.key = key
                }
            }
            func removeExaKey() throws -> Bool {
                try state.withLock {
                    if $0.refuse { throw AskWebKeychain.Failure.keychain }
                    let hadKey = $0.key != nil
                    $0.key = nil
                    return hadKey
                }
            }
        }

        @Test func savesOnlyProviderAndInstanceAndRetiresEachSavedChange() throws {
            let suite = UUID().uuidString
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let credentials = MemoryCredentials()
            let settings = AskWebProviderSettings(defaults: defaults, credentials: credentials)
            var changes = 0
            settings.onChange = { changes += 1 }
            #expect(settings.provider == .none && settings.instanceURL == nil)
            settings.select(.searxng)
            let instance = "https://search.example.org:8443/searx/"
            try settings.saveInstance(instance)
            let unchanged = settings.configurationPermit()
            settings.select(.searxng)
            try settings.saveInstance(instance)
            #expect(changes == 2 && unchanged.withCurrent { true } == true)
            for invalid in [
                "", "/search", "http://search.example.org", "https:///search", "https://user:password@example.org",
                "https://example.org?token=private", "https://example.org/#anchor",
            ] {
                #expect(throws: AskWebProviderSettings.Failure.invalidInstance) { try settings.saveInstance(invalid) }
            }
            #expect(changes == 2 && settings.instanceURL?.absoluteString == instance)
            settings.select(.exa)
            try settings.saveExaKey("fixture-first")
            try settings.saveExaKey("fixture-second")
            #expect(try credentials.hasExaKey() && changes == 5)
            let savedKey = settings.configurationPermit()
            try settings.saveExaKey("fixture-second")
            #expect(savedKey.withCurrent { true } == nil && changes == 6)
            #expect(credentials.state.withLock { $0.writes } == 3)
            #expect(credentials.state.withLock { $0.reads } == 0)
            let reopened = AskWebProviderSettings(defaults: defaults, credentials: credentials)
            #expect(reopened.provider == .exa && reopened.instanceURL?.absoluteString == instance)
            #expect(try reopened.credentials.readExaKey() == "fixture-second")
            #expect(
                defaults.persistentDomain(forName: suite) as? [String: String] == [
                    "ask.web.provider": "exa", "ask.web.searxng.instance": instance,
                ])
            try settings.removeExaKey()
            try settings.removeExaKey()
            #expect(try !credentials.hasExaKey() && changes == 7)
            settings.select(.none)
            #expect(AskWebProviderSettings(defaults: defaults, credentials: credentials).provider == .none)
        }

        /// Issue #194: Reset Settings leaves no provider, address, key or Ask model behind.
        @Test func resetSettingsClearsWebSearchAndTheAskModel() async throws {
            let fixture = try await TemporaryStore()
            defer { fixture.remove() }
            let suite = UUID().uuidString
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            defaults.set(ModelRegistry.qwen35_4B.id, forKey: "ask.model")
            let modelStore = ModelStore(
                root: fixture.support.appending(path: "Models"), source: CountingFileSource(),
                egress: ModelEgressSettings(defaults: defaults).policy, availableCapacity: { _ in 1 })
            let models = LanguageModelCoordinator(
                client: UnusedService(), installs: ResourceCoordinator(store: modelStore, models: []),
                defaults: defaults)
            #expect(models.askModelOverride?.id == ModelRegistry.qwen35_4B.id)
            let app = AppDelegate()
            app.configureLibrary(
                service: NoService(), tier: .essentials, languageModels: models, defaults: defaults,
                makeStore: { fixture.store })
            let credentials = MemoryCredentials()
            let web = AskWebProviderSettings(defaults: defaults, credentials: credentials)
            app.installAskWebProviderSettings(web) { _ in throw CancellationError() }
            try web.saveInstance("https://search.example.org")
            try web.saveExaKey("fixture")
            web.select(.exa)
            let permit = web.configurationPermit()

            app.resetAskSettings()
            #expect(web.provider == .none)
            #expect(web.instanceURL == nil)
            #expect(try !credentials.hasExaKey())
            #expect(permit.withCurrent { true } == nil)
            #expect(models.askModelOverride == nil && defaults.string(forKey: "ask.model") == nil)
            let reread = AskWebProviderSettings(defaults: defaults, credentials: credentials)
            #expect(reread.provider == .none && reread.instanceURL == nil)

            // A Keychain that refuses keeps the key, but nothing can be sent.
            try web.saveExaKey("fixture")
            web.select(.exa)
            credentials.state.withLock { $0.refuse = true }
            app.resetAskSettings()
            #expect(web.provider == .none)
        }

        @Test func theSavedInstanceCanBeRemoved() throws {
            let suite = UUID().uuidString
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let settings = AskWebProviderSettings(defaults: defaults, credentials: MemoryCredentials())
            settings.select(.searxng)
            try settings.saveInstance("https://search.example.org")
            let permit = settings.configurationPermit()
            var changes = 0
            settings.onChange = { changes += 1 }
            settings.removeInstance()
            settings.removeInstance()
            #expect(settings.instanceURL == nil && changes == 1)
            #expect(permit.withCurrent { true } == nil)
            #expect(defaults.string(forKey: "ask.web.searxng.instance") == nil)
        }

        private actor NoService: AskStreamingService {
            func streamAsk(_ request: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void)
                async throws -> LLMResult
            {
                throw LLMServiceError.cancelled
            }
            func cancel(requestID: UUID) async {}
        }

        @Test func invalidKeysAndRefusedKeychainWritesLeaveTheSavedKeyAndApprovalAlone() throws {
            let suite = UUID().uuidString
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let credentials = MemoryCredentials()
            let settings = AskWebProviderSettings(defaults: defaults, credentials: credentials)
            try settings.saveExaKey("original")
            let permit = settings.configurationPermit()
            var changes = 0
            settings.onChange = { changes += 1 }
            for invalid in ["  ", "a\nb", "a b", "a\u{7F}"] {
                #expect(throws: AskWebProviderSettings.Failure.invalidKey) { try settings.saveExaKey(invalid) }
            }
            credentials.state.withLock { $0.refuse = true }
            #expect(throws: AskWebKeychain.Failure.keychain) { try settings.saveExaKey("replacement") }
            #expect(throws: AskWebKeychain.Failure.keychain) { try settings.removeExaKey() }
            #expect(changes == 0 && credentials.state.withLock { $0.key } == "original")
            #expect(permit.withCurrent { true } == true)
            #expect(credentials.state.withLock { $0.reads } == 0)
        }

        @Test func eachWriteRetiresItsPermitBeforeTheConfigurationCallback() throws {
            let suite = UUID().uuidString
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let credentials = MemoryCredentials()
            let settings = AskWebProviderSettings(defaults: defaults, credentials: credentials)
            let initial = settings.configurationPermit()
            var previous = initial
            var providers: [AskWebProviderSettings.Provider] = []
            var addresses: [String?] = []
            var keys: [String?] = []
            settings.onChange = { [unowned settings] in
                #expect(previous.withCurrent { true } == nil)
                previous = settings.configurationPermit()
                #expect(previous.withCurrent { true } == true)
                providers.append(settings.provider)
                addresses.append(settings.instanceURL?.absoluteString)
                keys.append(try? credentials.readExaKey())
            }

            settings.select(.exa)
            let address = "https://search.example.org/searx/"
            try settings.saveInstance(address)
            try settings.saveExaKey("fixture-key")
            try settings.removeExaKey()
            let afterRemoval = settings.configurationPermit()
            try settings.removeExaKey()
            #expect(afterRemoval.withCurrent { true } == true)
            settings.select(.none)
            #expect(initial.withCurrent { true } == nil)
            #expect(providers == [.exa, .exa, .exa, .exa, .none])
            #expect(addresses == [nil, address, address, address, address])
            #expect(keys == [nil, nil, "fixture-key", nil, nil])
        }

        @Test func keychainIdentityIsSeparateAndNonSynchronizing() {
            let query = AskWebKeychain(bundleIdentifier: "test.halo").query
            #expect(query[kSecClass] as? String == kSecClassGenericPassword as String)
            #expect(query[kSecAttrService] as? String == "test.halo.ask-web")
            #expect(query[kSecAttrAccount] as? String == "exa-api-key")
            #expect(query[kSecAttrSynchronizable] as? Bool == false)
        }
    }
#endif
