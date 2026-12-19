import AppKit
import HaloCore
import HaloData
import HaloModels
import HaloUI
import Synchronization
import Testing

@testable import Halo

@Suite(.serialized) @MainActor struct AskReplyCopyTests {
    #if DEBUG
        enum ProviderChangeAt: CaseIterable { case review, transportStart, publication }

        @Test(arguments: [false, true], ProviderChangeAt.allCases)
        func savedProviderChangesRetireWebWorkInBothHosts(quick: Bool, phase: ProviderChangeAt) async throws {
            let fixture = try await TemporaryStore()
            defer { fixture.remove() }
            let suite = "halo-ask-provider-hosts-" + UUID().uuidString
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let settings = AskWebProviderSettings(
                defaults: defaults, credentials: AskWebProviderSettingsTests.MemoryCredentials())
            let egress = ModelEgressSettings(defaults: defaults).policy
            let (holdTransport, releaseTransport) = AsyncStream<Void>.makeStream()
            let (holdCommit, releaseCommit) = AsyncStream<Void>.makeStream()
            defer {
                releaseTransport.finish()
                releaseCommit.finish()
            }
            let prepared = Mutex<[URLRequest]>([])
            let requests = Mutex<[URLRequest]>([])
            let startResult = Mutex<Bool?>(nil)
            let committing = Mutex(false)
            let runner = AskRunner(
                store: fixture.store, service: NoGeneration(), tier: .essentials,
                beforeSavingReply: { write in
                    guard case .finish = write, phase == .publication else { return }
                    committing.withLock { $0 = true }
                    for await _ in holdCommit {}
                })
            let configuration = AskLiveWebConfiguration(
                runner: runner, egress: egress, openSettings: {}, openCitation: { _ in })
            configuration.bindProviderSettings(settings) { request in
                prepared.withLock { $0.append(request.http) }
                if phase == .transportStart { for await _ in holdTransport {} }
                let started = request.start { requests.withLock { $0.append(request.http) } }
                startResult.withLock { $0 = started }
                guard started else { throw CancellationError() }
                return .body(
                    Data(#"{"results":[{"title":"Public result","url":"https://fixture.invalid/public"}]}"#.utf8))
            }
            let session = AskSession(store: fixture.store, runner: runner, liveWebConfiguration: configuration)
            let sibling = AskSession(store: fixture.store, runner: runner, liveWebConfiguration: configuration)
            let host = try await mount(session, store: fixture.store, chatID: nil, quick: quick)
            defer { host.close() }
            let content = try #require(host.window.contentView)
            try await waitUntil {
                content.layoutSubtreeIfNeeded()
                return allViews(in: content).contains { $0 is AskComposerTextView }
            }
            #expect(session.needsWebSetup && sibling.needsWebSetup)
            try settings.saveInstance("https://search.fixture.invalid")
            settings.select(.exa)
            try settings.saveExaKey("fixture-initial")
            try await waitUntil { configuration.canReview }
            #expect(session.hasWebSearch && sibling.hasWebSearch)
            session.draft = "Private orchard question"
            let publicQuery = "Public weather"
            var review = try #require(session.reviewWeb(publicQuery, in: nil))
            #expect(review.query.destination.provider == "Exa")
            #expect(review.query.destination.endpoint.absoluteString == "https://api.exa.ai/search")
            #expect(prepared.withLock { $0.isEmpty })

            var openedChat: String?
            if phase == .review {
                try settings.saveExaKey("fixture-replacement")
                try await waitUntil { configuration.canReview }
                await session.sendFirst(webReview: review) { openedChat = $0 }
                #expect(openedChat == nil && session.draft == "Private orchard question")
                #expect(try await fixture.store.recentConversations(limit: 1).isEmpty)
                #expect(prepared.withLock { $0.isEmpty })
                review = try #require(session.reviewWeb(publicQuery, in: nil))
            }
            await session.sendFirst(webReview: review) { openedChat = $0 }
            let id = try #require(openedChat)
            switch phase {
            case .review: break
            case .transportStart:
                try await waitUntil { prepared.withLock { $0.count == 1 } }
                settings.select(.searxng)
                settings.select(.exa)
                releaseTransport.finish()
                try await waitUntil { startResult.withLock { $0 != nil } }
                #expect(startResult.withLock { $0 == false })
            case .publication:
                try await waitUntil { committing.withLock { $0 } }
                try settings.removeExaKey()
                #expect(session.needsWebSetup && sibling.needsWebSetup)
                releaseCommit.finish()
            }

            await runner.waitForReply(in: id)
            let stream = await runner.updates(in: id)
            var updates = stream.makeAsyncIterator()
            let reply = try #require(try await fixture.store.conversation(id: id)?.selectedPath().first?.reply)
            #expect(reply.state == .searchOnly && reply.text.isEmpty)
            #expect(try await fixture.store.search(.chat, query: "Public result").isEmpty)
            #expect(prepared.withLock { $0.count == 1 })
            let outbound = requests.withLock { $0 }
            let webReplies = await updates.next()?.sessionWebReplies
            if phase == .transportStart {
                #expect(outbound.isEmpty)
            } else {
                #expect(outbound.count == 1)
                let request = try #require(outbound.first)
                #expect(request.url?.absoluteString == "https://api.exa.ai/search" && request.httpMethod == "POST")
                #expect(
                    request.value(forHTTPHeaderField: "x-api-key")
                        == (phase == .review ? "fixture-replacement" : "fixture-initial"))
                let bodyData = try #require(request.httpBody)
                let body = try #require(try JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
                #expect(body["query"] as? String == publicQuery)
                #expect(Set(body.keys) == ["query", "numResults", "contents"])
            }
            if phase == .review {
                #expect(webReplies?.values.first?.citations.map(\.title) == ["Public result"])
            } else {
                #expect(webReplies?.isEmpty == true)
            }
        }

        enum ProviderHTTPOutcome: String, Sendable { case results, timeout, rateLimited }

        @Test(
            .timeLimit(.minutes(1)), arguments: [false, true],
            [
                (AskWebProviderSettings.Provider.searxng, ProviderHTTPOutcome.results), (.exa, .results),
                (.searxng, .timeout), (.exa, .timeout), (.searxng, .rateLimited), (.exa, .rateLimited),
            ]
        )
        func approvedSavedProvidersUseHTTPInBothHosts(
            quick: Bool, scenario: (AskWebProviderSettings.Provider, ProviderHTTPOutcome)
        ) async throws {
            let (provider, outcome) = scenario
            let fixture = try await TemporaryStore()
            defer { fixture.remove() }
            let suite = "halo-ask-mounted-http-" + UUID().uuidString
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let settings = AskWebProviderSettings(
                defaults: defaults, credentials: AskWebProviderSettingsTests.MemoryCredentials())
            let instance = "https://search.fixture.invalid:8443/instance/"
            let endpoint = try #require(
                URL(string: provider == .exa ? "https://api.exa.ai/search" : instance + "search"))
            let fixtureKey = "synthetic-exa-key"
            let probe = ProviderHTTPProbe(endpoint: endpoint, outcome: outcome)
            ProviderHTTPFixture.probe.withLock { $0 = probe }
            defer { ProviderHTTPFixture.probe.withLock { $0 = nil } }
            let prepared = Mutex<[URLRequest]>([])
            let egress = ModelEgressSettings(defaults: defaults).policy
            let localAnswer = "privatefallbackcanary [1]"
            let service = WebAnswerService(answer: outcome == .results ? WebAnswerService.answer : localAnswer)
            let runner = AskRunner(store: fixture.store, service: service, tier: .essentials)
            let configuration = AskLiveWebConfiguration(
                runner: runner, egress: egress, openSettings: {}, openCitation: { _ in })
            configuration.bindProviderSettings(settings) { request in
                prepared.withLock { $0.append(request.http) }
                let configuration = AskWebHTTPTransport.configuration()
                configuration.protocolClasses = [ProviderHTTPFixture.self]
                let body = try await AskWebHTTPTransport.body(
                    for: request.http, configuration: configuration, start: request.start)
                return .body(body)
            }
            let session = AskSession(
                store: fixture.store, runner: runner, liveWebConfiguration: configuration,
                resolveModel: { .init(id: HardwareModelTiers.qwen4B, contextTokens: 8_192) })
            let host = try await mount(session, store: fixture.store, chatID: nil, quick: quick)
            defer { host.close() }
            let content = try #require(host.window.contentView)
            try await waitUntil {
                content.layoutSubtreeIfNeeded()
                return allViews(in: content).contains { $0 is AskComposerTextView }
            }
            #expect(session.needsWebSetup && !host.window.isVisible)
            settings.select(provider)
            if provider == .exa {
                try settings.saveExaKey(fixtureKey)
            } else {
                try settings.saveInstance(instance)
            }
            try await waitUntil { configuration.canReview }
            let privateQuestion = "privatequestioncanary"
            let privateAttachment = "privateattachmentcanary"
            let privateExcerpt = "privatefallbackevidence"
            let localDictation: String?
            if outcome != .results {
                localDictation = try await fixture.store.insertDictation(
                    rawText: "\(privateQuestion) \(privateExcerpt)", cleanedText: nil, bundleID: nil, createdAt: .now)
            } else {
                localDictation = nil
            }
            session.draft = privateQuestion
            let attachment = try #require(session.attachPastedText(privateAttachment))
            let prefix = "rain café & "
            let suffix = String(repeating: "x", count: 512 - prefix.utf8.count)
            let publicQuery = prefix + suffix
            #expect(session.reviewWeb(publicQuery + "x", in: nil) == nil)
            let cancelled = try #require(session.reviewWeb(publicQuery, in: nil))
            session.discardWebReview()
            var openedChat: String?
            await session.sendFirst(webReview: cancelled) { openedChat = $0 }
            #expect(openedChat == nil && session.draft == privateQuestion)
            let review = try #require(session.reviewWeb(publicQuery, in: nil))
            #expect(review.query.query == publicQuery)
            #expect(review.query.destination.provider == provider.title)
            #expect(review.query.destination.endpoint == endpoint)
            #expect(prepared.withLock { $0.isEmpty } && probe.requests.withLock { $0.isEmpty })

            await session.sendFirst(webReview: review) { openedChat = $0 }
            let id = try #require(openedChat)
            await runner.waitForReply(in: id)
            let sent = prepared.withLock { $0 }
            let received = probe.requests.withLock { $0 }
            try #require(sent.count == 1 && received.count == 1)
            let sentRequest = try #require(sent.first)
            let bodyData = try #require(sentRequest.httpBody)
            for request in sent + received {
                #expect(request.url == endpoint && request.httpMethod == "POST")
                #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
                #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
                #expect(request.value(forHTTPHeaderField: "Proxy-Authorization") == nil)
                #expect(request.value(forHTTPHeaderField: "x-api-key") == (provider == .exa ? fixtureKey : nil))
                let headers = request.allHTTPHeaderFields?.values.joined(separator: "\n") ?? ""
                #expect(!headers.contains(privateQuestion) && !headers.contains(privateAttachment))
                #expect(!headers.contains(id))
            }
            #expect(!sentRequest.httpShouldHandleCookies)
            let contentType = provider == .exa ? "application/json" : "application/x-www-form-urlencoded"
            #expect(sentRequest.value(forHTTPHeaderField: "Content-Type") == contentType)
            let headerNames = Set(sentRequest.allHTTPHeaderFields?.keys.map { $0.lowercased() } ?? [])
            #expect(headerNames == (provider == .exa ? ["content-type", "x-api-key"] : ["content-type"]))
            if let receivedBody = received.first?.httpBody { #expect(receivedBody == bodyData) }
            if provider == .exa {
                let actual = try #require(try JSONSerialization.jsonObject(with: bodyData) as? NSDictionary)
                let expected: NSDictionary = [
                    "query": publicQuery, "numResults": 5, "contents": ["highlights": ["maxCharacters": 2_048]],
                ]
                #expect(actual == expected)
            } else {
                #expect(bodyData == Data("q=rain+caf%C3%A9+%26+\(suffix)&format=json".utf8))
            }

            let stream = await runner.updates(in: id)
            var updates = stream.makeAsyncIterator()
            let webReplies = try #require(await updates.next()).sessionWebReplies
            let reopened = try await fixture.reopened()
            let stored = try #require(try await reopened.conversation(id: id)?.selectedPath().first)
            let details = try #require(try await reopened.replyDetails(conversationID: id)[stored.id])
            if outcome != .results {
                let notice =
                    outcome == .rateLimited
                    ? "\(provider.title) is limiting search requests. Continuing with local sources."
                    : "Public search timed out. Continuing with local sources."
                #expect(session.notice == notice)
                #expect(webReplies.isEmpty)
                #expect(stored.reply?.state == .done && stored.reply?.text == localAnswer)
                #expect(stored.reply?.modelID == HardwareModelTiers.qwen4B)
                #expect(details.failure == nil)
                #expect(details.sources.contains { $0.kind == "dictation" && $0.itemID == localDictation })
                #expect(details.sources.allSatisfy { ["dictation", "attachment"].contains($0.kind) })
                #expect(try await reopened.search(.chat, query: "privatefallbackcanary") == [id])
                let requests = await service.requests
                try #require(requests.count == 1)
                let request = try #require(requests.first)
                #expect(request.messages.contains { $0.content.contains(privateExcerpt) })
                #expect(request.messages.allSatisfy { !$0.content.contains(publicQuery) })
            } else {
                let overlay = try #require(webReplies[stored.id])
                #expect(overlay.answer == WebAnswerService.answer)
                #expect(overlay.citations.map(\.provider) == [provider.title])
                #expect(overlay.citations.first?.url?.absoluteString == "https://public.fixture.invalid/read")
                #expect(stored.reply?.state == .searchOnly && stored.reply?.text == "")
                #expect(details.sources.isEmpty)
            }
            #expect(stored.text == privateQuestion)
            #expect(stored.attachments.map(\.blobHash) == [attachment.file.draft.hash])
            #expect(try await reopened.search(.chat, query: "publicanswercanary").isEmpty)
            await reopened.close()
        }

        private final class ProviderHTTPProbe: Sendable {
            let endpoint: URL
            let outcome: ProviderHTTPOutcome
            let requests = Mutex<[URLRequest]>([])
            init(endpoint: URL, outcome: ProviderHTTPOutcome) {
                self.endpoint = endpoint
                self.outcome = outcome
            }
        }

        private final class ProviderHTTPFixture: URLProtocol, @unchecked Sendable {
            static let probe = Mutex<ProviderHTTPProbe?>(nil)

            nonisolated override class func canInit(with request: URLRequest) -> Bool { true }
            nonisolated override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

            nonisolated override func startLoading() {
                let probe = Self.probe.withLock { $0 }
                probe?.requests.withLock { $0.append(request) }
                guard let probe, let url = request.url, url == probe.endpoint,
                    let response = HTTPURLResponse(
                        url: url, statusCode: probe.outcome == .rateLimited ? 429 : 200, httpVersion: nil,
                        headerFields: nil)
                else {
                    client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
                    return
                }
                if probe.outcome == .timeout {
                    client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
                    return
                }
                let body = Data(
                    #"{"results":[{"title":"Public source","url":"https://public.fixture.invalid/read","content":"Public excerpt","highlights":["Public excerpt"]}]}"#
                        .utf8)
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: body)
                client?.urlProtocolDidFinishLoading(self)
            }

            nonisolated override func stopLoading() {}
        }
    #endif

    @Test(arguments: [false, true])
    func configuredWebAnswerMountsInBothHostsAndRetiresItsActions(quick: Bool) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let service = WebAnswerService()
        let runner = AskRunner(store: fixture.store, service: service, tier: .essentials)
        let settings = ModelEgressSettings(defaults: LibraryTestStore.defaults())
        var opened: [URL] = []
        var settingsOpened = false
        let configuration = AskLiveWebConfiguration(
            runner: runner, egress: settings.policy, openSettings: { settingsOpened = true },
            openCitation: { opened.append($0) })
        let recorder = LiveRequests()
        let provider = try #require(
            AskWebSearch(
                provider: .searxng(instance: URL(string: "https://search.example.invalid")!),
                maximumQueryBytes: 512, egress: settings.policy
            ) { request in
                guard request.start({}) else { throw CancellationError() }
                await recorder.append(request.http)
                return .body(
                    Data(
                        #"{"results":[{"title":"Public source","url":"https://public.example.invalid/read","content":"Public excerpt"},{"title":"Unsafe source","url":"file:///private/test","content":"Untrusted excerpt"}]}"#
                            .utf8))
            })
        let author = AskSession(
            store: fixture.store, runner: runner, liveWebConfiguration: configuration,
            resolveModel: { .init(id: HardwareModelTiers.qwen4B, contextTokens: 8_192) })
        var copied: [String] = []
        var spoken: [String] = []
        var stopped = 0
        let reader = ReadAloud(
            voiceForLanguage: { _ in "fixture" },
            start: { text, _, _ in
                spoken.append(text)
                return { stopped += 1 }
            })
        let viewer = AskSession(
            store: fixture.store, runner: runner, liveWebConfiguration: configuration,
            writeToPasteboard: {
                copied.append($0)
                return true
            }, announceCopy: { _ in }, readAloud: reader)
        #expect(author.needsWebSetup && viewer.needsWebSetup)
        author.openWebSettings()
        #expect(settingsOpened)
        configuration.configureLiveWebSearch(provider)
        author.draft = "Private owner question"
        #expect(author.reviewWeb("Public weather", in: nil) == nil)
        try await waitUntil { configuration.canReview }
        let review = try #require(author.reviewWeb("Public weather", in: nil))
        #expect(await recorder.requests.isEmpty)
        var openedChat: String?
        await author.sendFirst(webReview: review) { openedChat = $0 }
        let id = try #require(openedChat)
        await runner.waitForReply(in: id)
        let requests = await recorder.requests
        #expect(requests.count == 1)
        #expect(requests.first?.httpBody == Data("q=Public+weather&format=json".utf8))
        #expect(try await fixture.store.search(.chat, query: "publicanswercanary").isEmpty)

        let host = try await mount(viewer, store: fixture.store, chatID: id, quick: quick)
        defer { host.close() }
        let window = host.window
        let content = try #require(window.contentView)
        func browserButton() -> NSButton? {
            content.layoutSubtreeIfNeeded()
            return allViews(in: content).compactMap { $0 as? NSButton }.first {
                $0.accessibilityLabel() == "Open Public source in Browser"
            }
        }
        try await waitUntil { browserButton() != nil }
        let browser = try #require(browserButton())
        let thread = try #require(viewer.transcript(in: id)?.thread)
        let version = try #require(thread.selectedPath().last)
        let overlay = try #require(viewer.sessionWebReply(for: version))
        let url = try #require(overlay.citations.first?.url)
        #expect(version.reply?.text == "")
        #expect(overlay.citations.count == 2 && overlay.citations.last?.url == nil)
        #expect(
            !allViews(in: content).compactMap { $0 as? NSButton }.contains {
                $0.accessibilityLabel() == "Open Unsafe source in Browser"
            })
        #expect(viewer.copyReply(version, in: id, revealing: nil, requiresWebAnswer: true))
        #expect(copied == [WebAnswerService.answer])
        let readable = ReadAloud.Reply(versionID: version.id, text: "Public fixture answer", voiceID: "fixture")
        viewer.readReply(readable, from: version, in: id, revealing: nil, requiresWebAnswer: true)
        #expect(spoken == ["Public fixture answer"])
        #expect(!window.isVisible)
        _ = browser.accessibilityPerformPress()
        #expect(opened.isEmpty)
        #expect(viewer.openWebCitation(0, url: url, from: version, in: id, revealing: nil))
        #expect(opened == [url])

        let sibling = AskVersion(
            id: UUID().uuidString, turnID: version.turnID, ordinal: 2, text: "Sibling version", sentAt: .now,
            lookIn: version.lookIn, attachments: [])
        try await fixture.store.addVersion(turnID: version.turnID, version: sibling, attachments: [], select: true)
        try await waitUntil { viewer.transcript(in: id)?.thread.selectedPath().last?.id == sibling.id }
        #expect(viewer.currentWebReply(for: version, in: id, revealing: nil) == nil)
        #expect(!viewer.openWebCitation(0, url: url, from: version, in: id, revealing: nil))
        #expect(!viewer.copyReply(version, in: id, revealing: nil, requiresWebAnswer: true))
        try await fixture.store.selectVersion(id: version.id)
        try await waitUntil { viewer.currentWebReply(for: version, in: id, revealing: nil) != nil }

        viewer.setWebEnabled(false)
        #expect(!author.webEnabled && stopped == 1)
        _ = browser.accessibilityPerformPress()
        #expect(opened == [url])
        #expect(!viewer.copyReply(version, in: id, revealing: nil, requiresWebAnswer: true))
        viewer.readReply(readable, from: version, in: id, revealing: nil, requiresWebAnswer: true)
        #expect(spoken.count == 1)
        author.setWebEnabled(true)
        #expect(!configuration.canReview)
        try await waitUntil { configuration.canReview }
        #expect(viewer.sessionWebReply(for: version) == nil)
        #expect(await recorder.requests.count == 1)
    }

    private actor LiveRequests {
        private(set) var requests: [URLRequest] = []
        func append(_ request: URLRequest) { requests.append(request) }
    }

    private actor WebAnswerService: AskStreamingService {
        static let answer = "Secret-looking **publicanswercanary**. [Web 1]"
        let answer: String
        private(set) var requests: [LLMRequest] = []

        init(answer: String = WebAnswerService.answer) { self.answer = answer }

        func streamAsk(_ request: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void)
            async throws -> LLMResult
        {
            requests.append(request)
            return .init(text: answer, finish: .stop, stats: .init(modelID: HardwareModelTiers.qwen4B))
        }

        func cancel(requestID: UUID) async {}
    }

    @Test(arguments: [false, true]) func selectedReplyCopiesOnceAndConfirmsOnlyOnSuccess(quick: Bool) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let now = Date.now
        let scope = AskScope(shipped: [.dictations, .chats])
        let thread = AskThread.start(text: "First question", attachments: [], lookIn: scope, at: now)
        let first = try #require(thread.selectedPath().first)
        let firstAnswer = "# First **reply** [1]\r\n\r\n```swift\nlet cafe = \"cafe\u{301}\"\n```\n"
        let secondAnswer = "Later reply, not selected."
        try await store.createConversation(id: thread.id, firstVersion: first, attachments: [], at: now)
        let second = AskVersion(
            id: UUID().uuidString, turnID: UUID().uuidString, ordinal: 1, text: "Second question",
            sentAt: now.addingTimeInterval(1), lookIn: scope, attachments: [])
        try await store.appendTurn(
            conversationID: thread.id, parentVersionID: first.id, version: second, attachments: [])
        for (version, text) in [(first, firstAnswer), (second, secondAnswer)] {
            let reply = try await store.beginReply(versionID: version.id, at: version.sentAt)
            try await store.finishReply(
                id: reply, state: .done, text: text, modelID: HardwareModelTiers.qwen4B, durationMs: 1,
                sources: [], at: version.sentAt)
        }

        let board = NSPasteboard(name: .init("halo-ask-copy-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.clearContents()
        try #require(board.setString("Existing clipboard", forType: .string))
        let initialChangeCount = board.changeCount
        var attempts: [String] = []
        var acceptsWrite = false
        var announcements: [String] = []
        var chooseMarkdown: (() -> Void)?
        defer { chooseMarkdown = nil }
        let session = AskSession(
            store: store, runner: AskRunner(store: store, service: NoGeneration(), tier: .essentials),
            writeToPasteboard: { text in
                attempts.append(text)
                guard acceptsWrite else { return false }
                board.clearContents()
                return board.setString(text, forType: .string)
            }, isKeyWindow: { _ in true }, announceCopy: { announcements.append($0) },
            presentReplyMenu: { menu, _ in chooseMarkdown = retainedMarkdownAction(in: menu) })
        let host = try await mount(session, store: store, chatID: thread.id, quick: quick)
        let window = host.window
        defer { host.close() }
        let content = try #require(window.contentView)

        func replyCopyButtons() -> [NSButton] {
            content.layoutSubtreeIfNeeded()
            return allViews(in: content).compactMap { $0 as? NSButton }.filter {
                $0.identifier?.rawValue == "Copy"
                    && ($0.superview?.menu?.items.contains { $0.title == "More" } ?? false)
            }.sorted { $0.convert($0.bounds, to: nil).midY > $1.convert($1.bounds, to: nil).midY }
        }
        let deadline = ContinuousClock.now + waitLimit(.seconds(5))
        while replyCopyButtons().count != 2, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let buttons = replyCopyButtons()
        try #require(buttons.count == 2)
        let selectedCopy = buttons[0]
        let originalGlyph = try glyph(selectedCopy)
        #expect(attempts.isEmpty)
        #expect(board.changeCount == initialChangeCount)

        #expect(window.makeFirstResponder(selectedCopy))
        selectedCopy.performClick(nil)
        content.layoutSubtreeIfNeeded()
        #expect(attempts == [firstAnswer])
        #expect(announcements.isEmpty)
        #expect(board.changeCount == initialChangeCount)
        #expect(board.string(forType: .string) == "Existing clipboard")
        #expect(try glyph(selectedCopy) == originalGlyph)

        acceptsWrite = true
        selectedCopy.performClick(nil)
        content.layoutSubtreeIfNeeded()
        #expect(attempts == [firstAnswer, firstAnswer])
        #expect(board.string(forType: .string) == firstAnswer)
        #expect(try glyph(selectedCopy) != originalGlyph)
        #expect(try glyph(buttons[1]) == originalGlyph)
        selectedCopy.performClick(nil)
        #expect(announcements == ["Copied", "Copied"])
        acceptsWrite = false
        try await verifyFeedback(selectedCopy, originalGlyph: originalGlyph, in: window)
        #expect(attempts == [firstAnswer, firstAnswer, firstAnswer, firstAnswer])
        #expect(announcements == ["Copied", "Copied"])

        func openMarkdownMenu(beside copy: NSButton) throws -> () -> Void {
            let more = try #require(
                copy.superview?.subviews.compactMap { $0 as? NSButton }.first {
                    $0.identifier?.rawValue == "More"
                })
            chooseMarkdown = nil
            more.performClick(nil)
            return try #require(chooseMarkdown)
        }
        let choose = try openMarkdownMenu(beside: selectedCopy)
        let beforeRefusal = board.changeCount
        choose()
        #expect(board.changeCount == beforeRefusal)
        #expect(attempts.count == 5 && announcements.count == 2)
        #expect(try glyph(selectedCopy) == originalGlyph)

        acceptsWrite = true
        choose()
        content.layoutSubtreeIfNeeded()
        #expect(attempts.count == 6 && announcements == ["Copied", "Copied", "Copied"])
        let written = try #require(board.string(forType: .string))
        #expect(Array(written.utf8) == Array(firstAnswer.utf8))
        #expect(try glyph(selectedCopy) != originalGlyph)
        #expect(try glyph(buttons[1]) == originalGlyph)

        let afterCopy = board.changeCount
        let alternate = AskVersion(
            id: UUID().uuidString, turnID: first.turnID, ordinal: 2, text: "Other version",
            sentAt: now, lookIn: scope, attachments: [])
        try await store.addVersion(turnID: first.turnID, version: alternate, attachments: [], select: true)
        try await waitUntil { session.transcript?.thread.selectedPath().first?.id == alternate.id }
        choose()
        #expect(attempts.count == 6 && board.changeCount == afterCopy)

        try await store.selectVersion(id: first.id)
        try await waitUntil {
            session.transcript?.thread.selectedPath().first?.id == first.id && replyCopyButtons().count == 2
        }
        let restored = try #require(replyCopyButtons().first)
        try #require(window.makeFirstResponder(restored))
        let copyAcrossClose = try #require(
            session.copyAnswerAction(in: window, field: host.field, chatID: thread.id))
        let markdownAcrossClose = try openMarkdownMenu(beside: restored)
        host.close()
        copyAcrossClose()
        markdownAcrossClose()
        #expect(attempts.count == 6 && board.changeCount == afterCopy && announcements.count == 3)

        try host.reopen()
        #expect(session.transcript(in: thread.id)?.thread.selectedPath().first?.id == first.id)
        copyAcrossClose()
        markdownAcrossClose()
        #expect(attempts.count == 6 && board.changeCount == afterCopy && announcements.count == 3)

        func copyFromFreshMenu() async throws {
            // Layout can still hold a stale callback until the presentation change reaches the rows.
            let beforeCopy = attempts.count
            try await waitUntil {
                guard let freshCopy = replyCopyButtons().first,
                    let freshMarkdown = try? openMarkdownMenu(beside: freshCopy)
                else { return false }
                freshMarkdown()
                return attempts.count > beforeCopy
            }
        }
        try await copyFromFreshMenu()
        #expect(attempts.count == 7 && announcements == Array(repeating: "Copied", count: 4))
        let reopenedText = try #require(board.string(forType: .string))
        #expect(Array(reopenedText.utf8) == Array(firstAnswer.utf8))

        if quick {
            let openInHalo = try #require(host.openInHalo)
            let beforeHandoff = try #require(session.copyPresentationID)
            let previousCopy = try #require(replyCopyButtons().first)
            let markdownAcrossHandoff = try openMarkdownMenu(beside: previousCopy)
            let beforeHandoffCopy = board.changeCount
            openInHalo()
            #expect(session.copyPresentationID != nil && session.copyPresentationID != beforeHandoff)
            #expect(session.notice == "Finish your draft in Halo before moving this chat.")
            markdownAcrossHandoff()
            #expect(attempts.count == 7 && board.changeCount == beforeHandoffCopy && announcements.count == 4)
            try await copyFromFreshMenu()
            #expect(attempts.count == 8 && announcements == Array(repeating: "Copied", count: 5))
            let restoredText = try #require(board.string(forType: .string))
            #expect(Array(restoredText.utf8) == Array(firstAnswer.utf8))
        }

        let currentCopy = try #require(replyCopyButtons().first)
        let chooseAfterLeaving = try openMarkdownMenu(beside: currentCopy)
        let beforeLeaving = board.changeCount
        let attemptsBeforeLeaving = attempts.count
        let announcementsBeforeLeaving = announcements.count
        host.leaveChat()
        chooseAfterLeaving()
        #expect(attempts.count == attemptsBeforeLeaving && board.changeCount == beforeLeaving)
        #expect(announcements.count == announcementsBeforeLeaving)
    }

    @Test(arguments: [false, true]) func copyAnswerShortcutUsesOnlyTheKeyHostsFocusedOrVisibleReply(quick: Bool)
        async throws
    {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let chatID = UUID().uuidString
        let answers = ["# Older **answer**", "Later answer", ""]
        var previous: String?
        for (index, answer) in answers.enumerated() {
            // Separate the two eligible replies by more than one viewport.
            let question = index == 1 ? String(repeating: "Line of the second question.\n", count: 80) : "Question"
            let version = AskVersion(
                turnID: UUID().uuidString, ordinal: 1, text: question, sentAt: .now, lookIn: .init(shipped: [.chats]))
            if let previous {
                try await store.appendTurn(
                    conversationID: chatID, parentVersionID: previous, version: version, attachments: [])
            } else {
                try await store.createConversation(
                    id: chatID, firstVersion: version, attachments: [], at: version.sentAt)
            }
            let replyID = try await store.beginReply(versionID: version.id, at: version.sentAt)
            try await store.finishReply(
                id: replyID, state: .done, text: answer, modelID: HardwareModelTiers.qwen4B, durationMs: 1, sources: [],
                at: .now)
            previous = version.id
        }

        let board = NSPasteboard(name: .init("halo-ask-shortcut-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        var attempts: [String] = []
        var accepts = false
        var announcements: [String] = []
        weak var keyed: NSWindow?
        let session = AskSession(
            store: store, runner: AskRunner(store: store, service: NoGeneration(), tier: .essentials),
            writeToPasteboard: { text in
                attempts.append(text)
                guard accepts else { return false }
                board.clearContents()
                return board.setString(text, forType: .string)
            }, isKeyWindow: { $0 === keyed }, announceCopy: { announcements.append($0) })
        session.draft = "Selected draft"
        let host = try await mount(session, store: store, chatID: chatID, quick: quick)
        defer { host.close() }
        let window = host.window
        let content = try #require(window.contentView)
        func moreButtons() -> [NSButton] {
            content.layoutSubtreeIfNeeded()
            return allViews(in: content).compactMap { $0 as? NSButton }.filter {
                $0.identifier?.rawValue == "More"
            }.sorted { $0.convert($0.bounds, to: nil).midY > $1.convert($1.bounds, to: nil).midY }
        }
        try await waitUntil { moreButtons().count == answers.count }
        let more = moreButtons()
        let firstCopy = try #require(
            more[0].superview?.subviews.compactMap { $0 as? NSButton }.first {
                $0.identifier?.rawValue == "Copy"
            })
        let originalGlyph = try glyph(firstCopy)
        let pane = try #require(allViews(in: content).compactMap { $0 as? AskThreadView }.first)
        let composer = try #require(allViews(in: content).compactMap { $0 as? AskComposerTextView }.first)
        let menu = withAppMenusKept { MainMenu.make(registry: .shipping) }
        let ask = try #require(menu.item(withTitle: "Ask")?.submenu)
        let item = try #require(ask.item(withTitle: "Copy Answer"))
        #expect(item.target == nil)
        #expect(item.keyEquivalent == "c" && item.keyEquivalentModifierMask == [.shift, .command])
        let ordinary = try #require(menu.item(withTitle: "Edit")?.submenu?.item(withTitle: "Copy"))
        #expect(ordinary.action == #selector(NSText.copy(_:)) && ordinary.keyEquivalentModifierMask == .command)
        let panel = window as? QuickAskPanel
        let target: any NSMenuItemValidation
        if let panel { target = panel } else { target = try #require(window.delegate as? MainWindowController) }
        let selector = try #require(item.action)
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.shift, .command], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: "C", charactersIgnoringModifiers: "C",
                isARepeat: false, keyCode: 8))
        func dispatch() -> Bool {
            if let panel { return panel.performKeyEquivalent(with: event) }
            // The inactive test host cannot receive the system menu's key-equivalent dispatch.
            guard target.validateMenuItem(item) else { return false }
            return NSApp.sendAction(selector, to: target, from: item)
        }
        try #require(window.makeFirstResponder(more[0]))
        #expect(!target.validateMenuItem(item))
        keyed = window
        try #require(target.validateMenuItem(item))
        let beforeRefusal = board.changeCount
        try #require(dispatch())
        #expect(attempts == [answers[0]] && announcements.isEmpty && board.changeCount == beforeRefusal)
        #expect(try glyph(firstCopy) == originalGlyph)
        accepts = true
        try #require(dispatch())
        content.layoutSubtreeIfNeeded()
        #expect(board.string(forType: .string) == answers[0] && announcements == ["Copied"])
        #expect(try glyph(firstCopy) != originalGlyph)

        try #require(window.makeFirstResponder(composer))
        let selection = NSRange(location: 0, length: 8)
        composer.setSelectedRange(selection)
        pane.contentView.scroll(to: .zero)
        try #require(dispatch())
        #expect(attempts.last == answers[0])
        let later = more[1].convert(more[1].bounds, to: pane.documentView)
        pane.contentView.scroll(to: NSPoint(x: 0, y: later.minY - 20))
        try #require(dispatch())
        #expect(board.string(forType: .string) == answers[1])
        #expect(composer.selectedRange() == selection && composer.string == "Selected draft")
        try #require(window.makeFirstResponder(more[2]))
        #expect(!target.validateMenuItem(item))
        #expect(NSApp.sendAction(selector, to: target, from: item))
        try #require(window.makeFirstResponder(composer))
        let unrelated = NSWindow()
        keyed = unrelated
        #expect(!target.validateMenuItem(item))
        #expect(NSApp.sendAction(selector, to: target, from: item))
        keyed = window
        host.leaveChat()
        #expect(!target.validateMenuItem(item))
        #expect(NSApp.sendAction(selector, to: target, from: item))
        #expect(attempts == [answers[0], answers[0], answers[0], answers[1]])
        #expect(announcements == ["Copied", "Copied", "Copied"])
    }

    @Test(arguments: [false, true]) func selectedOwnerMessageCopiesExactlyAndConfirmsOnlyOnSuccess(quick: Bool)
        async throws
    {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let store = fixture.store
        let now = Date.now
        let scope = AskScope(shipped: [.dictations, .chats])
        let question = "First **question**\nSecond line."
        let thread = AskThread.start(text: question, attachments: [], lookIn: scope, at: now)
        let first = try #require(thread.selectedPath().first)
        try await store.createConversation(id: thread.id, firstVersion: first, attachments: [], at: now)
        let second = AskVersion(
            id: UUID().uuidString, turnID: UUID().uuidString, ordinal: 1, text: "Later question, not selected.",
            sentAt: now.addingTimeInterval(1), lookIn: scope, attachments: [])
        try await store.appendTurn(
            conversationID: thread.id, parentVersionID: first.id, version: second, attachments: [])

        let board = NSPasteboard(name: .init("halo-ask-owner-copy-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.clearContents()
        try #require(board.setString("Existing clipboard", forType: .string))
        let initialChangeCount = board.changeCount
        var attempts: [String] = []
        var acceptsWrite = false
        var announcements: [String] = []
        let session = AskSession(
            store: store, runner: AskRunner(store: store, service: NoGeneration(), tier: .essentials),
            writeToPasteboard: { text in
                attempts.append(text)
                guard acceptsWrite else { return false }
                board.clearContents()
                return board.setString(text, forType: .string)
            }, announceCopy: { announcements.append($0) })
        let host = try await mount(session, store: store, chatID: thread.id, quick: quick)
        let window = host.window
        defer { host.close() }
        let content = try #require(window.contentView)

        func ownerCopyButtons() -> [NSButton] {
            content.layoutSubtreeIfNeeded()
            return allViews(in: content).compactMap { $0 as? NSButton }.filter {
                $0.identifier?.rawValue == "Copy"
                    && $0.superview?.menu?.items.contains { $0.title == "More" } == false
            }.sorted { $0.convert($0.bounds, to: nil).midY > $1.convert($1.bounds, to: nil).midY }
        }
        let deadline = ContinuousClock.now + waitLimit(.seconds(5))
        while ownerCopyButtons().count != 2, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let buttons = ownerCopyButtons()
        try #require(buttons.count == 2)
        let selectedCopy = buttons[0]
        let originalGlyph = try glyph(selectedCopy)
        let siblingGlyph = try glyph(buttons[1])
        let customCopy = try #require(selectedCopy.superview?.accessibilityCustomActions()?.first { $0.name == "Copy" })
        let invokeCopy = try #require(customCopy.handler)
        #expect(attempts.isEmpty)
        #expect(board.changeCount == initialChangeCount)

        _ = invokeCopy()
        content.layoutSubtreeIfNeeded()
        #expect(attempts == [question])
        #expect(announcements.isEmpty)
        #expect(board.changeCount == initialChangeCount)
        #expect(board.string(forType: .string) == "Existing clipboard")
        #expect(try glyph(selectedCopy) == originalGlyph)

        acceptsWrite = true
        #expect(window.makeFirstResponder(selectedCopy))
        selectedCopy.performClick(nil)
        content.layoutSubtreeIfNeeded()
        #expect(attempts == [question, question])
        #expect(board.changeCount > initialChangeCount)
        #expect(board.string(forType: .string) == question)
        #expect(try glyph(selectedCopy) != originalGlyph)
        #expect(try glyph(buttons[1]) == siblingGlyph)
        selectedCopy.performClick(nil)
        #expect(announcements == ["Copied", "Copied"])
        acceptsWrite = false
        try await verifyFeedback(selectedCopy, originalGlyph: originalGlyph, in: window)
        #expect(attempts == [question, question, question, question])
        #expect(announcements == ["Copied", "Copied"])
    }

    private func mount(_ session: AskSession, store: LocalStore, chatID: String?, quick: Bool) async throws
        -> (
            window: NSWindow, field: AskComposerFieldHandle, leaveChat: () -> Void, close: () -> Void,
            reopen: () throws -> Void, openInHalo: (() -> Void)?
        )
    {
        if quick {
            let controller = QuickAskController(
                session: session, visibleFrame: { CGRect(x: 0, y: 0, width: 1512, height: 940) },
                dictationKey: { "Fn" }, present: { _ in }, openInHalo: { _, _ in false })
            let reopen = {
                if let chatID { try #require(controller.openChat(chatID)) } else { controller.summon() }
            }
            try reopen()
            return (
                controller.panel, controller.field,
                {
                    controller.hide()
                    #expect(controller.chatID == chatID && !controller.isPresented)
                }, { controller.hide() }, reopen,
                {
                    controller.openInHalo()
                    #expect(controller.chatID == chatID && controller.isPresented)
                }
            )
        }
        let library = LibraryWindowModel(store: store, registry: .shipping, defaults: LibraryTestStore.defaults())
        await library.storeOpened()
        library.state.select(.section(.ask))
        if let chatID { library.state.open(.item(.chat, chatID)) }
        let controller = MainWindowController(model: library, ask: session, present: { _ in })
        controller.window.setFrameAutosaveName("")
        controller.show()
        return (
            controller.window, session.composerField, { library.state.select(.section(.home)) },
            { controller.window.close() }, { controller.show() }, nil
        )
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + waitLimit(.seconds(5))
        while !condition() {
            try #require(ContinuousClock.now < deadline)
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func glyph(_ button: NSButton) throws -> Data {
        try #require(button.subviews.compactMap { $0 as? NSImageView }.first?.image?.tiffRepresentation)
    }

    private func verifyFeedback(_ button: NSButton, originalGlyph: Data, in window: NSWindow) async throws {
        let confirmed = try glyph(button)
        let frame = button.frame
        button.performClick(nil)  // Refused retry while the checkmark is visible.
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(try glyph(button) == confirmed)
        #expect(button.accessibilityLabel() == "Copy")
        let deadline = ContinuousClock.now + waitLimit(.seconds(4))
        while try glyph(button) != originalGlyph, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
            window.contentView?.layoutSubtreeIfNeeded()
        }
        #expect(try glyph(button) == originalGlyph)
        #expect(window.firstResponder === button)
        #expect(button.frame == frame)
    }

    private actor NoGeneration: AskStreamingService {
        func streamAsk(_ request: LLMRequest, onEvent: @escaping @Sendable (LLMStreamEvent) -> Void)
            async throws -> LLMResult
        {
            Issue.record("Copy must not start a model")
            throw LLMServiceError.cancelled
        }
        func cancel(requestID: UUID) async {}
    }
}

/// Allows a captured menu action to be invoked after the route changes, like a selection in its nested event loop.
@MainActor func retainedMarkdownAction(in menu: NSMenu) -> (() -> Void)? {
    guard let index = menu.items.firstIndex(where: { $0.title == "Copy as Markdown" }),
        let target = menu.items[index].target
    else { return nil }
    return { withExtendedLifetime(target) { menu.performActionForItem(at: index) } }
}
