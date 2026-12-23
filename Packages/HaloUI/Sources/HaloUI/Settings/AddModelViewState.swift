import Foundation

/// The facts the Add a Model sheet is built from (add-model-browser D4, D11). HaloUI-local values only: the app maps a
/// review and a search into them.
public struct AddModelInput: Sendable, Equatable {
    /// Why nothing can be shown or downloaded. Every case has its own sentence in `AddModelViewState.words`.
    public enum Problem: Sendable, Equatable {
        case notARepository, notFound, needsAccount, notAnMLXModel, missingWeights, unverifiableFiles, ownCode
        case notForChat, contextTooSmall, unknownMemory, rateLimited, offline, unreachable, unreadable
        case unsupportedType(String)
        /// It has a row already: one someone added, or one of Halo's own.
        case alreadyAdded(name: String)
        case alreadyOffered(name: String)
    }

    public enum Activity: Sendable, Equatable {
        case none, searching, loadingMore
        case reviewing(String)
    }

    public struct Result: Sendable, Equatable {
        public var repository: String
        public var downloads: Int
        public var isListed: Bool

        public init(repository: String, downloads: Int, isListed: Bool = false) {
            self.repository = repository
            self.downloads = downloads
            self.isListed = isListed
        }
    }

    /// A finished search, or the popular models when `query` is nil.
    public struct Results: Sendable, Equatable {
        public var query: String?
        public var rows: [Result]
        public var hasMore: Bool

        public init(query: String?, rows: [Result], hasMore: Bool = false) {
            self.query = query
            self.rows = rows
            self.hasMore = hasMore
        }
    }

    public enum Fit: Sendable, Equatable {
        case fits, upperBound
        case tooLarge(budgetBytes: Int64)
        /// Below 16 GB there is no budget.
        case fitsSmallMac, tooLargeForSmallMac
    }

    /// A model Halo read and can name in full.
    public struct Review: Sendable, Equatable {
        public var repository: String
        public var revision: String
        public var license: String
        public var downloadBytes: Int64
        public var memoryBytes: Int64
        public var fit: Fit
        /// Nil for a mixture of experts, whose speed is unknown until it was measured.
        public var speed: LanguageModelsInput.Speed?

        public init(
            repository: String, revision: String, license: String, downloadBytes: Int64, memoryBytes: Int64, fit: Fit,
            speed: LanguageModelsInput.Speed? = nil
        ) {
            self.repository = repository
            self.revision = revision
            self.license = license
            self.downloadBytes = downloadBytes
            self.memoryBytes = memoryBytes
            self.fit = fit
            self.speed = speed
        }
    }

    /// What the field held when it was last used; the sheet keeps what is typed to itself.
    public var typed: String
    public var activity: Activity
    public var problem: Problem?
    public var results: Results?
    public var review: Review?
    /// The row that Show It reveals, with `alreadyAdded` or `alreadyOffered`; nil when that model has no row.
    public var canShowListed: Bool
    /// The locale downloads are counted in: the Mac's, so tests pin it.
    public var locale: Locale

    public init(
        typed: String = "", activity: Activity = .none, problem: Problem? = nil, results: Results? = nil,
        review: Review? = nil, canShowListed: Bool = false, locale: Locale = .autoupdatingCurrent
    ) {
        self.typed = typed
        self.activity = activity
        self.problem = problem
        self.results = results
        self.review = review
        self.canShowListed = canShowListed
        self.locale = locale
    }
}

/// What the Add a Model sheet shows. Every sentence is here, so tests assert exact words. The sheet has two pages: one
/// to find a model, and one that says what a model is before anything large is downloaded.
public struct AddModelViewState: Sendable, Equatable {
    public struct Result: Sendable, Equatable, Identifiable {
        public var id: String
        /// "48,200 downloads last month" or "In your list".
        public var detail: String
        public var accessibilityLabel: String
    }

    public struct Fact: Sendable, Equatable, Identifiable {
        public var label: String
        public var value: String
        /// What VoiceOver reads when it is more than the value.
        public var spoken: String?
        /// A name or a commit, set in Martian Mono (DESIGN.md).
        public var isIdentifier = false

        public var id: String { label }
    }

    public struct Review: Sendable, Equatable {
        public var facts: [Fact]
        public var lines: [String]
        public var canDownload: Bool
    }

    public var typed: String
    /// Progress words while a request runs.
    public var progress: String?
    public var problem: String?
    public var showsListed: Bool
    /// The words above the results.
    public var resultsTitle: String?
    public var results: [Result]
    public var hasMore: Bool
    public var isLoadingMore: Bool
    /// Before the first request: what the sheet can do.
    public var hint: String?
    public var review: Review?

    public static let title = "Add a Model"
    public static let fieldPrompt = "Search or publisher/model"
    public static let searchTitle = "Search"
    public static let reviewTitle = "Review"
    public static let popularTitle = "Show Popular"
    public static let moreTitle = "More"
    public static let backTitle = "Back"
    public static let cancelTitle = "Cancel"
    public static let downloadTitle = "Download"
    public static let showTitle = "Show It"
    public static let leavesMac = "Search and Review leave this Mac: huggingface.co."
    public static let downloadLeavesMac = ModelsSettingsViewState.leavesMac
    public static let startHint =
        "Halo runs models in the MLX format. Search for one, or type its name as publisher/model. Nothing is sent until you choose Search, Show Popular or Review."
    public static let popularResults = "Most downloaded MLX models"
    public static let noMatches = "No MLX models match."
    public static let inYourList = "In your list"
    public static let noLicense = "The publisher states no license."
    public static let speedLater = "Measured after the download"
    public static let checkLine =
        "Halo checks that it runs after the download. It is not one of the models Halo tested."
    public static let offline = "Halo is Offline. Turn off Offline in Settings > Privacy to add a model."

    public static func make(_ input: AddModelInput) -> AddModelViewState {
        var progress: String?
        switch input.activity {
        case .none, .loadingMore: break
        case .searching: progress = "Searching huggingface.co"
        case .reviewing(let repository): progress = "Reading \(repository)"
        }
        let results = input.results
        var title: String?
        if let results, progress == nil {
            title =
                results.rows.isEmpty ? noMatches : results.query.map { "MLX models for “\($0)”" } ?? popularResults
        }
        return AddModelViewState(
            typed: input.typed,
            progress: progress,
            problem: input.problem.map(words),
            showsListed: input.canShowListed && input.problem?.isListed == true,
            resultsTitle: title,
            results: progress == nil ? results?.rows.map { result($0, locale: input.locale) } ?? [] : [],
            hasMore: progress == nil && results?.hasMore == true,
            isLoadingMore: input.activity == .loadingMore,
            hint: results == nil && progress == nil && input.problem == nil ? startHint : nil,
            review: input.review.map(review))
    }

    private static func result(_ row: AddModelInput.Result, locale: Locale) -> Result {
        let count = row.downloads.formatted(.number.locale(locale))
        let downloads =
            row.downloads > 0 ? "\(count) \(row.downloads == 1 ? "download" : "downloads") last month" : ""
        let detail = row.isListed ? inYourList : downloads
        return Result(
            id: row.repository, detail: detail,
            accessibilityLabel: [row.repository, detail].filter { !$0.isEmpty }.joined(separator: ", "))
    }

    // MARK: The review

    private static func review(_ review: AddModelInput.Review) -> Review {
        let canDownload =
            switch review.fit {
            case .fits, .upperBound, .fitsSmallMac: true
            case .tooLarge, .tooLargeForSmallMac: false
            }
        return Review(
            facts: [
                Fact(label: "Model", value: review.repository, isIdentifier: true),
                Fact(
                    label: "Revision", value: String(review.revision.prefix(12)), spoken: review.revision,
                    isIdentifier: true),
                Fact(label: "License", value: review.license.isEmpty ? noLicense : review.license),
                Fact(label: "Download", value: LanguageModelsViewState.gigabytes(review.downloadBytes)),
                Fact(label: "Memory", value: memory(review)),
                Fact(label: "Speed", value: review.speed.map(LanguageModelsViewState.speedWords) ?? speedLater),
            ].filter { canDownload || $0.label != "Speed" },
            lines: canDownload ? [checkLine, AddedModelsViewState.notUsedYet] : [],
            canDownload: canDownload)
    }

    private static func memory(_ review: AddModelInput.Review) -> String {
        let needed = LanguageModelsViewState.gigabytes(review.memoryBytes)
        switch review.fit {
        case .fits: return "Needs about \(needed) of memory. Fits this Mac."
        case .upperBound: return "Needs at most \(needed) of memory. Halo finds out after the download."
        case .tooLarge(let budget):
            return "Needs \(needed) of memory; Halo can use \(LanguageModelsViewState.gigabytes(budget))."
        case .fitsSmallMac: return "Needs about \(needed) of memory, when enough is free."
        case .tooLargeForSmallMac: return "Too large for a Mac with this much memory."
        }
    }

    // MARK: Words

    /// Each reason in one sentence that says what to do next where there is something to do (D4).
    public static func words(_ problem: AddModelInput.Problem) -> String {
        switch problem {
        case .notARepository: "Enter a name like publisher/model."
        case .notFound:
            "Halo couldn't find a public model with that name. Check the spelling. It may also be private, renamed or removed."
        case .needsAccount: "This model needs a Hugging Face account. Halo doesn't sign in."
        case .notAnMLXModel: "Halo needs an MLX model with safetensors files. Look for an MLX version."
        case .missingWeights: "This model names weight files that aren't there. Look for another version of it."
        case .unsupportedType(let type):
            isPlainType(type) ? "Halo can't run \(type) models yet." : "Halo can't run this kind of model yet."
        case .unverifiableFiles: "Halo can't check this model's files, so it won't download it."
        case .ownCode: "This model needs its own code to run. Halo doesn't run code from a model."
        case .notForChat: "This model isn't made for chat."
        case .contextTooSmall: "This model reads too little text at once for Ask."
        case .unknownMemory: "Halo can't tell how much memory this model needs."
        case .rateLimited: "Hugging Face is limiting requests. Try again later."
        case .offline: offline
        case .unreachable: "Couldn't reach Hugging Face. Check your connection and try again."
        case .unreadable: "Halo couldn't read Hugging Face's answer. Try again later."
        case .alreadyAdded(let name): "\(name) is already in your list."
        case .alreadyOffered(let name): "Halo already offers \(name)."
        }
    }

    /// A type is a word the publisher wrote, so only one that looks like a type is repeated.
    private static func isPlainType(_ type: String) -> Bool {
        (1...40).contains(type.utf8.count)
            && type.utf8.allSatisfy { (48...57).contains($0) || (97...122).contains($0) || $0 == 95 || $0 == 45 }
    }

    /// What VoiceOver says when a request ended; nothing while one runs or the person types.
    static func announcement(from old: AddModelViewState, to new: AddModelViewState) -> String? {
        guard new.progress == nil, !new.isLoadingMore else { return nil }
        if let problem = new.problem { return problem == old.problem && old.progress == nil ? nil : problem }
        if let review = new.review {
            guard old.review != review else { return nil }
            return review.facts.filter { ["Model", "Download", "Memory"].contains($0.label) }.map(\.value)
                .joined(separator: ", ")
        }
        // A search that found nothing leaves the rows as empty as they were, so its end is what counts.
        guard old.progress != nil || new.results != old.results, let title = new.resultsTitle, old.review == nil
        else { return nil }
        return new.results.isEmpty ? title : "\(title), \(new.results.count)"
    }
}

extension AddModelInput.Problem {
    fileprivate var isListed: Bool {
        switch self {
        case .alreadyAdded, .alreadyOffered: true
        default: false
        }
    }
}

/// What the sheet's buttons do. Defaults do nothing, for fixtures.
public struct AddModelActions: Sendable {
    /// Whether the text names one model, so the button reviews it instead of searching for it.
    public var isRepository: @MainActor @Sendable (String) -> Bool
    /// Search or Review, whichever `isRepository` says.
    public var submit: @MainActor @Sendable (String) -> Void
    public var showPopular: @MainActor @Sendable () -> Void
    public var more: @MainActor @Sendable () -> Void
    public var choose: @MainActor @Sendable (String) -> Void
    public var back: @MainActor @Sendable () -> Void
    public var download: @MainActor @Sendable () -> Void
    public var showListed: @MainActor @Sendable () -> Void
    public var close: @MainActor @Sendable () -> Void

    public init(
        isRepository: @escaping @MainActor @Sendable (String) -> Bool = { $0.split(separator: "/").count == 2 },
        submit: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        showPopular: @escaping @MainActor @Sendable () -> Void = {},
        more: @escaping @MainActor @Sendable () -> Void = {},
        choose: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        back: @escaping @MainActor @Sendable () -> Void = {},
        download: @escaping @MainActor @Sendable () -> Void = {},
        showListed: @escaping @MainActor @Sendable () -> Void = {},
        close: @escaping @MainActor @Sendable () -> Void = {}
    ) {
        self.isRepository = isRepository
        self.submit = submit
        self.showPopular = showPopular
        self.more = more
        self.choose = choose
        self.back = back
        self.download = download
        self.showListed = showListed
        self.close = close
    }
}
