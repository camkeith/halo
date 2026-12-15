#if DEBUG
    import Foundation
    import HaloModels
    import Synchronization
    import Testing
    @testable import Halo

    @MainActor final class AskWebSearchBoundaryTests {
        private let endpoint = URL(string: "https://fixture.invalid/public-search")!

        private let suite = UUID().uuidString

        deinit { UserDefaults.standard.removePersistentDomain(forName: suite) }

        private func settings(offline: Bool = false) -> ModelEgressSettings {
            let defaults = UserDefaults(suiteName: suite)!
            defaults.set(offline, forKey: "network.offline")
            return ModelEgressSettings(defaults: defaults)
        }

        private func boundary(
            _ policy: ModelEgressPolicy, endpoint url: URL? = nil, transport: @escaping AskWebSearch.Transport
        ) throws -> AskWebSearch {
            try #require(
                AskWebSearch(
                    provider: "Synthetic Search", endpoint: url ?? endpoint, maximumQueryBytes: 8, egress: policy,
                    transport: transport))
        }

        @Test func disclosesAndSendsOnlyTheExactApprovedPublicQueryOnce() async throws {
            let requests = Mutex<[URLRequest]>([])
            let web = try boundary(settings().policy) { request in
                requests.withLock { $0.append(request.http) }
                return .results([
                    .init(title: "Public fact", url: "https://source.invalid/fact", excerpt: "Untrusted excerpt"),
                    .init(title: "Unsafe", url: "file:///private"),
                ])
            }
            let query = " cafe\u{301} "
            let review = try #require(web.review(query: query))
            #expect(review.query.utf8.elementsEqual(query.utf8))
            #expect(review.destination.provider == "Synthetic Search")
            #expect(review.destination.endpoint == endpoint)
            let approval = review.approve()
            #expect(requests.withLock { $0.isEmpty })
            #expect(!web.canPublish(approval))
            let citations = try await web.search(approval)
            #expect(web.canPublish(approval))
            #expect(citations.map(\.provider) == ["Synthetic Search", "Synthetic Search"])
            #expect(citations.map(\.title) == ["Public fact", "Unsafe"])
            #expect(citations.map(\.url) == [URL(string: "https://source.invalid/fact"), nil])
            #expect(citations.first?.excerpt == "Untrusted excerpt")
            await #expect(throws: CancellationError.self) { try await web.search(approval) }
            await #expect(throws: CancellationError.self) { try await web.search(review.approve()) }
            let recorded = requests.withLock { $0 }
            try #require(recorded.count == 1)
            let request = recorded[0]
            #expect(request.url == endpoint)
            #expect(request.httpMethod == "POST")
            #expect(request.allHTTPHeaderFields == ["Content-Type": "application/json"])
            #expect(!request.httpShouldHandleCookies)
            let body = try #require(request.httpBody)
            let decoded = try JSONDecoder().decode([String: String].self, from: body)
            #expect(decoded.count == 1)
            #expect(decoded["query"]?.utf8.elementsEqual(query.utf8) == true)
            var committed = false
            #expect(web.commitIfApproved(approval) { committed = true })
            #expect(committed)
            approval.cancel()
            #expect(!web.commitIfApproved(approval) { Issue.record("Ran after revocation") })
        }

        @Test func refusesInvalidInputsForeignRecipientsAndCancelledApprovalsBeforeDispatch() async throws {
            let transport: AskWebSearch.Transport = { _ in
                Issue.record("Unexpected dispatch")
                return .results([])
            }
            let policy = settings().policy
            let web = try boundary(policy, transport: transport)
            for input in ["", " ", "a\nb", "a\u{2028}b", "a\u{2029}b", "ééééa"] {
                #expect(web.review(query: input) == nil)
            }
            for raw in [
                "http://fixture.invalid/", "https://a:b@fixture.invalid", "https://fixture.invalid/?a",
                "https://fixture.invalid/#fragment",
            ] {
                let url = try #require(URL(string: raw))
                #expect(
                    AskWebSearch(
                        provider: "Fixture", endpoint: url, maximumQueryBytes: 8, egress: policy,
                        transport: transport) == nil)
            }
            let approval = try #require(web.review(query: "public")).approve()
            let other = try boundary(policy, endpoint: URL(string: "https://other.invalid"), transport: transport)
            let foreignPolicy = try boundary(settings().policy, transport: transport)
            await #expect(throws: CancellationError.self) { try await other.search(approval) }
            await #expect(throws: CancellationError.self) { try await foreignPolicy.search(approval) }
            approval.cancel()
            await #expect(throws: CancellationError.self) { try await web.search(approval) }
        }

        @Test func offlineAtLaunchAndReviewGenerationAcrossReenable() async throws {
            let settings = settings(offline: true)
            let web = try boundary(settings.policy) { _ in
                Issue.record("Stale review reached transport")
                return .results([])
            }
            #expect(web.review(query: "weather") == nil)
            settings.setOffline(false)
            let review = try #require(web.review(query: "weather"))
            let approval = review.approve()
            settings.setOffline(true)
            settings.setOffline(false)
            await #expect(throws: CancellationError.self) { try await web.search(approval) }
            await #expect(throws: CancellationError.self) { try await web.search(review.approve()) }
        }

        @Test func refusesRedirectWithoutFollowingOrPublishing() async throws {
            let attempts = Mutex(0)
            let web = try boundary(settings().policy) { _ in
                attempts.withLock { $0 += 1 }
                return .redirect(URL(string: "https://other.invalid")!)
            }
            let approval = try #require(web.review(query: "public")).approve()
            await #expect(throws: URLError(.httpTooManyRedirects)) { try await web.search(approval) }
            #expect(attempts.withLock { $0 } == 1)
            #expect(!web.canPublish(approval))
        }

        @Test(arguments: [true, false])
        func revocationDuringHeldResponseRefusesContinuation(offline: Bool) async throws {
            let settings = settings()
            let (began, start) = AsyncStream<Void>.makeStream()
            let (held, release) = AsyncStream<Void>.makeStream()
            let cancelled = Mutex(false)
            let web = try boundary(settings.policy) { _ in
                start.yield()
                // Simulate a transport that ignores cancellation and still returns public results.
                let waiter = Task.detached { for await _ in held { break } }
                await waiter.value
                cancelled.withLock { $0 = Task.isCancelled }
                return .results([.init(title: "Late", url: "https://source.invalid/late")])
            }
            let approval = try #require(web.review(query: "public")).approve()
            let pending = Task { try await web.search(approval) }
            for await _ in began { break }
            if offline {
                settings.setOffline(true)
                settings.setOffline(false)
            } else {
                approval.cancel()
                pending.cancel()
            }
            release.finish()
            await #expect(throws: CancellationError.self) { try await pending.value }
            #expect(cancelled.withLock { $0 })
            #expect(!web.commitIfApproved(approval) { Issue.record("Committed late results") })
        }

        @Test func offlineAfterSuccessRefusesCommitEvenAfterReenable() async throws {
            let settings = settings()
            let web = try boundary(settings.policy) { _ in .results([]) }
            let approval = try #require(web.review(query: "public")).approve()
            _ = try await web.search(approval)
            settings.setOffline(true)
            settings.setOffline(false)
            #expect(!web.commitIfApproved(approval) { Issue.record("Committed after Offline") })
        }

        @Test func searxngPostsApprovedFormToReviewedInstanceAndLimitsResults() async throws {
            let title = String(repeating: "a", count: 255) + "é"
            let content = String(repeating: "é", count: 1_026)
            let rows =
                [
                    ["title": title, "content": content, "url": "https://source.invalid/article"],
                    ["title": "Unsafe", "url": "javascript:void(0)"],
                    ["title": "Long URL", "url": "https://source.invalid/" + String(repeating: "z", count: 2_048)],
                ] + Array(repeating: ["title": "More", "url": "https://more.invalid"], count: 4)
            let data = try JSONEncoder().encode(["results": rows])
            let requests = Mutex<[URLRequest]>([])
            let web = try #require(
                AskWebSearch(
                    provider: .searxng(instance: URL(string: "https://fixture.invalid/a%2Fb/%73earch/")!),
                    maximumQueryBytes: 64, egress: settings().policy
                ) { request in
                    guard request.start({ requests.withLock { $0.append(request.http) } }) else {
                        throw CancellationError()
                    }
                    #expect(!request.start { Issue.record("Resumed twice") })
                    return .body(data)
                })
            let query = "  café+&= "
            let review = try #require(web.review(query: query))
            #expect(web.publicationScope == .sessionOnly)
            #expect(review.query == query)
            #expect(review.destination.provider == "SearXNG")
            #expect(review.destination.endpoint.absoluteString == "https://fixture.invalid/a%2Fb/search")
            #expect(requests.withLock { $0.isEmpty })
            let citations = try await web.search(review.approve())
            let sent = requests.withLock { $0 }
            try #require(sent.count == 1)
            let request = sent[0]
            #expect(request.url == review.destination.endpoint)
            #expect(request.httpMethod == "POST")
            #expect(!request.httpShouldHandleCookies)
            #expect(request.allHTTPHeaderFields == ["Content-Type": "application/x-www-form-urlencoded"])
            #expect(request.httpBody == Data("q=++caf%C3%A9%2B%26%3D+&format=json".utf8))
            try #require(citations.count == 5)
            #expect(citations[0].title == String(repeating: "a", count: 255))
            #expect(citations[0].excerpt == String(repeating: "é", count: 1_024))
            #expect(citations[0].url?.absoluteString == "https://source.invalid/article")
            #expect(citations[1].url == nil)
            #expect(citations[2].url == nil)
        }

        @Test func providerDestinationsAndKeysAreValidatedBeforeReview() throws {
            let policy = settings().policy
            let transport: AskWebSearch.Transport = { _ in
                Issue.record("Validation dispatched a request")
                return .body(Data())
            }
            for base in ["", "/", "/prefix", "/prefix/", "/prefix/search", "/prefix/search/"] {
                let url = try #require(URL(string: "https://fixture.invalid" + base))
                let web = try #require(
                    AskWebSearch(
                        provider: .searxng(instance: url), maximumQueryBytes: 8,
                        egress: policy, transport: transport))
                let review = try #require(web.review(query: "news"))
                #expect(review.destination.endpoint.path == (base.contains("prefix") ? "/prefix/search" : "/search"))
            }
            for raw in [
                "http://fixture.invalid", "https://user@fixture.invalid", "https://fixture.invalid/?q=",
                "https://fixture.invalid/#fragment",
            ] {
                let url = try #require(URL(string: raw))
                #expect(
                    AskWebSearch(
                        provider: .searxng(instance: url), maximumQueryBytes: 8,
                        egress: policy, transport: transport) == nil)
            }
            for key in ["", " ", "abc\r\nX: y", "a\tb", "abc\u{7F}"] {
                #expect(
                    AskWebSearch(
                        provider: .exa(apiKey: key), maximumQueryBytes: 8,
                        egress: policy, transport: transport) == nil)
            }
            #expect(try boundary(policy, transport: transport).publicationScope == .recording)
        }

        @Test func exaBindsCredentialToConfigurationAndOnlyRequestsHighlights() async throws {
            let data = Data(
                #"{"results":[{"title":"News","url":"https://source.invalid","highlights":["one","two","three"],"text":"full page"}]}"#
                    .utf8)
            let requests = Mutex<[URLRequest]>([])
            let policy = settings().policy
            let transport: AskWebSearch.Transport = { request in
                guard request.start({ requests.withLock { $0.append(request.http) } }) else {
                    throw CancellationError()
                }
                return .body(data)
            }
            let key = "synthetic-example-key"
            let web = try #require(
                AskWebSearch(
                    provider: .exa(apiKey: key), maximumQueryBytes: 64,
                    egress: policy, transport: transport))
            let other = try #require(
                AskWebSearch(
                    provider: .exa(apiKey: "rotated"), maximumQueryBytes: 64,
                    egress: policy, transport: transport))
            let query = " exact public query "
            let review = try #require(web.review(query: query))
            #expect(review.destination.provider == "Exa")
            #expect(review.destination.endpoint.absoluteString == "https://api.exa.ai/search")
            #expect(review.query == query)
            #expect(web.publicationScope == .sessionOnly)
            let approval = review.approve()
            await #expect(throws: CancellationError.self) { try await other.search(approval) }
            #expect(requests.withLock { $0.isEmpty })
            let results = try await web.search(approval)
            #expect(
                results == [
                    .init(
                        title: "News", url: URL(string: "https://source.invalid"), provider: "Exa",
                        excerpt: "one two")
                ])
            #expect(!other.canPublish(approval))
            let sent = requests.withLock { $0 }
            try #require(sent.count == 1)
            let request = sent[0]
            #expect(request.url == review.destination.endpoint)
            #expect(request.httpMethod == "POST")
            #expect(!request.httpShouldHandleCookies)
            #expect(request.value(forHTTPHeaderField: "x-api-key") == key)
            #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
            #expect(request.allHTTPHeaderFields?.count == 2)
            let body = try #require(request.httpBody)
            let actual = try #require(JSONSerialization.jsonObject(with: body) as? NSDictionary)
            let expected: NSDictionary = [
                "query": query, "numResults": 5, "contents": ["highlights": ["maxCharacters": 2_048]],
            ]
            #expect(actual == expected)
        }

        @Test func malformedRowsDoNotDiscardOtherResultsOrExtendTheScan() async throws {
            let data = Data(
                """
                { "results": [
                    { "title": null, "url": "https://missing-title.invalid" },
                    { "title": "First", "url": "https://first.invalid" },
                    { "title": "Bad URL", "url": null },
                    123,
                    { "title": "Fifth", "url": "https://fifth.invalid" },
                    { "title": "Sixth", "url": "https://sixth.invalid" },
                    null
                ] }
                """.utf8)
            let web = try #require(
                AskWebSearch(
                    provider: .exa(apiKey: "fixture"), maximumQueryBytes: 8,
                    egress: settings().policy
                ) { request in
                    guard request.start({}) else { throw CancellationError() }
                    return .body(data)
                })
            let approval = try #require(web.review(query: "news")).approve()
            let citations = try await web.search(approval)
            #expect(citations.map(\.title) == ["First", "Fifth"])
        }

        @Test func providerFailureCannotPublishOrRepeatDispatch() async throws {
            for response: AskWebSearch.Response in [
                .redirect(URL(string: "https://other.invalid")!),
                .body(Data("invalid".utf8)),
                .body(Data(#"{"results":{}}"#.utf8)),
                .body(Data(repeating: 32, count: AskWebSearch.Provider.maximumResponseBytes + 1)),
                .results([]),
            ] {
                let attempts = Mutex(0)
                let web = try #require(
                    AskWebSearch(
                        provider: .exa(apiKey: "fixture"), maximumQueryBytes: 8,
                        egress: settings().policy
                    ) { request in
                        guard request.start({ attempts.withLock { $0 += 1 } }) else { throw CancellationError() }
                        return response
                    })
                let approval = try #require(web.review(query: "news")).approve()
                switch response {
                case .redirect:
                    await #expect(throws: URLError(.httpTooManyRedirects)) { try await web.search(approval) }
                case .body(let data) where data.count > AskWebSearch.Provider.maximumResponseBytes:
                    await #expect(throws: URLError(.dataLengthExceedsMaximum)) { try await web.search(approval) }
                default:
                    await #expect(throws: (any Error).self) { try await web.search(approval) }
                }
                #expect(!web.canPublish(approval))
                await #expect(throws: CancellationError.self) { try await web.search(approval) }
                #expect(attempts.withLock { $0 } == 1)
            }
        }

        @Test(arguments: [false, true])
        func revocationAfterPreparationRefusesActualTransportStart(offline: Bool) async throws {
            let settings = settings()
            let (prepare, prepared) = AsyncStream<Void>.makeStream()
            let (hold, release) = AsyncStream<Void>.makeStream()
            let resumed = Mutex(false)
            let web = try #require(
                AskWebSearch(provider: .exa(apiKey: "fixture"), maximumQueryBytes: 8, egress: settings.policy) {
                    request in
                    let waiter = Task.detached { for await _ in hold { break } }
                    prepared.yield()
                    await waiter.value
                    guard request.start({ resumed.withLock { $0 = true } }) else { throw CancellationError() }
                    return .body(Data(#"{"results":[]}"#.utf8))
                })
            let approval = try #require(web.review(query: "news")).approve()
            let task = Task { try await web.search(approval) }
            for await _ in prepare { break }
            if offline {
                settings.setOffline(true)
                settings.setOffline(false)
            } else {
                approval.cancel()
            }
            release.finish()
            await #expect(throws: CancellationError.self) { try await task.value }
            #expect(!resumed.withLock { $0 })
        }

        @Test func savedInstanceChangeRefusesPreparedStartEvenAfterRestoringInstance() async throws {
            let network = settings()
            let configuration = AskWebProviderSettings(
                defaults: try #require(UserDefaults(suiteName: suite)),
                credentials: AskWebKeychain(bundleIdentifier: suite))
            try configuration.saveInstance(endpoint.absoluteString)
            let (prepare, prepared) = AsyncStream<Void>.makeStream()
            let (hold, release) = AsyncStream<Void>.makeStream()
            defer { release.finish() }
            let resumed = Mutex(false)
            let web = try #require(
                AskWebSearch(
                    provider: .searxng(instance: endpoint), maximumQueryBytes: 8, egress: network.policy,
                    providerPermit: configuration.configurationPermit()
                ) { request in
                    let waiter = Task.detached { for await _ in hold { break } }
                    prepared.yield()
                    await waiter.value
                    guard request.start({ resumed.withLock { $0 = true } }) else { throw CancellationError() }
                    return .body(Data(#"{"results":[]}"#.utf8))
                })
            let approval = try #require(web.review(query: "news")).approve()
            let task = Task { try await web.search(approval) }
            for await _ in prepare { break }
            try configuration.saveInstance("https://other.invalid")
            try configuration.saveInstance(endpoint.absoluteString)
            #expect(web.review(query: "news") == nil)
            release.finish()
            await #expect(throws: CancellationError.self) { try await task.value }
            #expect(!resumed.withLock { $0 })
            #expect(!web.canPublish(approval))
        }

        @Test func successfulSettingsChangeRefusesPublicationOfAnAcceptedResponse() async throws {
            let network = settings()
            let configuration = AskWebProviderSettings(
                defaults: try #require(UserDefaults(suiteName: suite)),
                credentials: AskWebKeychain(bundleIdentifier: suite))
            configuration.select(.exa)
            let web = try #require(
                AskWebSearch(
                    provider: .exa(apiKey: "fixture"), maximumQueryBytes: 8, egress: network.policy,
                    providerPermit: configuration.configurationPermit()
                ) { request in
                    guard request.start({}) else { throw CancellationError() }
                    return .body(Data(#"{"results":[{"title":"Fact","url":"https://source.invalid"}]}"#.utf8))
                })
            let approval = try #require(web.review(query: "news")).approve()
            let results = try await web.search(approval)
            #expect(results.map(\.title) == ["Fact"])

            configuration.select(.exa)
            #expect(throws: AskWebProviderSettings.Failure.invalidInstance) {
                try configuration.saveInstance("invalid")
            }
            #expect(web.canPublish(approval))

            configuration.select(.searxng)
            configuration.select(.exa)
            #expect(!web.commitIfApproved(approval) { Issue.record("A retired provider response was published") })
        }
    }
#endif
