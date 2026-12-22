import Foundation
import HaloCore
import HaloModels
import HaloUI
import Observation

/// One use of the Add a Model sheet (add-model-browser D4, D11): a search, a review, or the reason there is none. It owns
/// one request at a time, ends it when the sheet closes or Offline is turned on, and forgets everything on close.
/// Search words, typed names and results are never logged.
@MainActor @Observable final class AddModelSession {
    /// The results so far. `more` asks for the next page and is nil after the last one.
    nonisolated struct Page: Sendable {
        var rows: [HubSearch.Row]
        var more: (@Sendable () async throws -> Page)?
    }

    /// The two things that reach huggingface.co, so tests need no network.
    nonisolated struct Hub: Sendable {
        var inspect: @Sendable (String) async throws -> AddedModel
        var search: @Sendable (HubSearch.Selection) async throws -> Page

        static func live(_ egress: ModelEgressPolicy) -> Hub {
            let review = ModelReview(egress: egress)
            let search = HubSearch(egress: egress)
            return Hub(
                inspect: { try await review.inspect(repository: $0) },
                search: { page(try await search.start($0), of: search) })
        }

        private static func page(_ found: HubSearch.Page, of search: HubSearch) -> Page {
            guard found.hasMore else { return Page(rows: found.rows) }
            return Page(rows: found.rows, more: { page(try await search.more(found), of: search) })
        }
    }

    private(set) var isOpen = false
    /// The row the Models pane scrolls to once: the model that was just added, or the one that was listed already.
    private(set) var revealed: ModelSpec.ID?
    private var activity = AddModelInput.Activity.none
    private var problem: AddModelInput.Problem?
    private var query: String?
    private var page: Page?
    private var reviewed: AddedModel?
    private var listed: ModelSpec.ID?

    @ObservationIgnored private let added: AddedModels
    @ObservationIgnored private let network: ModelEgressSettings
    @ObservationIgnored private let hub: Hub
    /// Whether a model Halo offers itself has a row now.
    @ObservationIgnored private let hasRow: @MainActor (ModelSpec.ID) -> Bool
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var request = UUID()
    @ObservationIgnored private var offlineObservation: ModelEgressPolicy.OfflineObservation?

    init(
        added: AddedModels, network: ModelEgressSettings, hub: Hub? = nil,
        hasRow: @escaping @MainActor (ModelSpec.ID) -> Bool = { _ in false }
    ) {
        self.added = added
        self.network = network
        self.hub = hub ?? .live(network.policy)
        self.hasRow = hasRow
        offlineObservation = network.policy.observeOffline { [weak self] offline in self?.offlineChanged(offline) }
    }

    isolated deinit { task?.cancel() }

    // MARK: The sheet

    func open() {
        reset()
        isOpen = true
        if network.policy.isOffline { problem = .offline }
    }

    func close() {
        reset()
        isOpen = false
    }

    func didReveal() { revealed = nil }

    /// The sheet's facts; nil while it is closed.
    var input: AddModelInput? {
        guard isOpen else { return nil }
        let results = page.map { page in
            AddModelInput.Results(
                query: query,
                rows: page.rows.map {
                    .init(repository: $0.id, downloads: $0.downloads, isListed: added.listing($0.id) != nil)
                }, hasMore: page.more != nil)
        }
        return AddModelInput(
            activity: activity, problem: problem, results: results, review: reviewed.map(added.review),
            canShowListed: listed != nil)
    }

    var actions: AddModelActions {
        AddModelActions(
            isRepository: Self.namesOneModel,
            submit: { [weak self] in self?.submit($0) },
            showPopular: { [weak self] in self?.find(.popular) },
            more: { [weak self] in self?.more() },
            choose: { [weak self] in self?.review($0) },
            back: { [weak self] in self?.back() },
            download: { [weak self] in self?.download() },
            showListed: { [weak self] in self?.showListed() },
            close: { [weak self] in self?.close() })
    }

    /// A slash is what tells a model's name from words to search for; no search word holds one.
    static func namesOneModel(_ text: String) -> Bool { text.contains("/") }

    // MARK: Requests

    /// Reviews a typed or pasted name; searches for anything else.
    func submit(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard Self.namesOneModel(text) else { return find(.search(text)) }
        guard let repository = HubRepository.parse(text) else {
            begin(.none)
            problem = .notARepository
            return
        }
        review(repository)
    }

    /// Reads one repository, unless it has a row already: that is answered without a request.
    func review(_ repository: String) {
        guard activity != .reviewing(repository) else { return }
        begin(.reviewing(repository))
        switch added.listing(repository) {
        case .added(let model)?:
            refuse(.alreadyAdded(name: model.spec.displayName), listed: model.id)
        case .offered(let spec)?:
            refuse(.alreadyOffered(name: spec.displayName), listed: hasRow(spec.id) ? spec.id : nil)
        case nil:
            run("review") { [hub] in
                try await hub.inspect(repository)
            } done: { session, model, milliseconds in
                HaloLog.llm.notice("model review ok ms=\(milliseconds)")
                session.reviewed = model
            }
        }
    }

    private func find(_ selection: HubSearch.Selection) {
        let words: String? = if case .search(let words) = selection { words } else { nil }
        guard activity != .searching || query != words else { return }
        begin(.searching)
        query = words
        page = nil
        run("search") { [hub] in
            try await hub.search(selection)
        } done: { session, page, milliseconds in
            HaloLog.llm.notice("model search rows=\(page.rows.count) ms=\(milliseconds)")
            session.page = page
        }
    }

    private func more() {
        guard activity == .none, let next = page?.more else { return }
        begin(.loadingMore)
        run("search", next) { session, page, milliseconds in
            HaloLog.llm.notice("model search rows=\(page.rows.count) ms=\(milliseconds)")
            session.page = page
        }
    }

    /// From a review to the results, or to the field when it was typed.
    private func back() {
        begin(.none)
        reviewed = nil
    }

    /// Adds the reviewed model, which starts its download, and closes the sheet on its row.
    private func download() {
        guard let reviewed, added.fit(reviewed).allowsDownload, !network.policy.isOffline else { return }
        let id = added.add(reviewed)
        close()
        revealed = id
    }

    private func showListed() {
        guard let listed else { return }
        close()
        revealed = listed
    }

    // MARK: State

    private func reset() {
        begin(.none)
        query = nil
        page = nil
        reviewed = nil
        revealed = nil
    }

    /// Ends the request that runs, so its answer is never used, and clears the last reason.
    private func begin(_ next: AddModelInput.Activity) {
        task?.cancel()
        task = nil
        request = UUID()
        activity = next
        problem = nil
        listed = nil
    }

    private func refuse(_ reason: AddModelInput.Problem, listed id: ModelSpec.ID? = nil) {
        activity = .none
        problem = reason
        listed = id
    }

    private func run<Value: Sendable>(
        _ kind: String, _ work: @escaping @Sendable () async throws -> Value,
        done: @escaping @MainActor (AddModelSession, Value, Int) -> Void
    ) {
        let mine = request
        let start = ContinuousClock.now
        task = Task { [weak self] in
            let result: Result<Value, any Error>
            do { result = .success(try await work()) } catch { result = .failure(error) }
            guard let self, request == mine else { return }
            task = nil
            activity = .none
            switch result {
            case .success(let value):
                done(self, value, Int((ContinuousClock.now - start) / .milliseconds(1)))
            case .failure(let error):
                fail(kind, error)
            }
        }
    }

    private func fail(_ kind: String, _ error: any Error) {
        let code: String
        switch error {
        case let refusal as ModelReviewRefusal:
            code = refusal.code
            problem = Self.problem(refusal)
        case let failure as HubSearchError:
            code = failure.code
            problem = Self.problem(failure)
        case is CancellationError:
            // Offline was turned on and off again while the request ran: it is over, and nothing is wrong.
            code = "cancelled"
        default:
            code = "other"
            problem = .unreadable
        }
        if kind == "review" {
            HaloLog.llm.notice("model review refused reason=\(code, privacy: .public)")
        } else {
            HaloLog.llm.notice("model search failed reason=\(code, privacy: .public)")
        }
    }

    /// Offline ends what runs and blocks what is left to do. The results stay to be read, without their next page: the
    /// permit it needs is gone.
    private func offlineChanged(_ offline: Bool) {
        guard isOpen else { return }
        if offline {
            begin(.none)
            reviewed = nil
            page?.more = nil
            problem = .offline
        } else if problem == .offline {
            problem = nil
        }
    }

    // MARK: Reasons

    static func problem(_ refusal: ModelReviewRefusal) -> AddModelInput.Problem {
        switch refusal {
        case .notARepository: .notARepository
        case .notFound: .notFound
        case .needsAccount: .needsAccount
        case .notAnMLXModel: .notAnMLXModel
        case .missingWeights: .missingWeights
        case .unsupportedType(let type): .unsupportedType(type)
        case .unverifiableFiles: .unverifiableFiles
        case .ownCode: .ownCode
        case .notForChat: .notForChat
        case .contextTooSmall: .contextTooSmall
        // The review page states a model that is too large with both figures, so these two never come from a request.
        case .unknownMemory, .tooLarge, .tooLargeForSmallMac: .unknownMemory
        case .rateLimited: .rateLimited
        case .offline: .offline
        case .unreachable: .unreachable
        case .unreadable: .unreadable
        case .alreadyListed(let id): .alreadyAdded(name: HubRepository.name(ofModelID: id))
        }
    }

    static func problem(_ failure: HubSearchError) -> AddModelInput.Problem {
        switch failure {
        case .offline: .offline
        case .rateLimited: .rateLimited
        case .unreachable: .unreachable
        case .invalidQuery, .invalidCursor, .invalidResponse: .unreadable
        }
    }
}

extension AddedModelsPane {
    /// The added models and the open sheet as Settings › Models shows them.
    @MainActor static func live(_ added: AddedModels, _ session: AddModelSession, offline: Bool) -> AddedModelsPane {
        AddedModelsPane(
            input: added.input(offline: offline),
            rowActions: LanguageModelsActions(perform: { added.perform($0, $1) }),
            sheet: session.input, sheetActions: session.actions, revealed: session.revealed,
            open: { session.open() }, didReveal: { session.didReveal() })
    }
}
