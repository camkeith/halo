import Foundation
import HaloModels
import Observation

/// One session-only Web configuration shared by Main Ask and Quick Ask.
@MainActor @Observable final class AskLiveWebConfiguration {
    private(set) var search: AskWebSearch?
    private(set) var revision = UUID()
    private(set) var isEnabled = true
    private(set) var isOffline: Bool
    private(set) var isRetiring = false

    let openSettings: () -> Void
    let openCitation: (URL) -> Void

    @ObservationIgnored private let runner: AskRunner
    @ObservationIgnored private let egress: ModelEgressPolicy
    @ObservationIgnored private var offlineObservation: ModelEgressPolicy.OfflineObservation?
    @ObservationIgnored private var retirement: Task<Void, Never>?
    @ObservationIgnored private var active: [UUID: AskWebSearch.Approval] = [:]
    @ObservationIgnored private var versions: Set<String> = []
    @ObservationIgnored private var stopReading: (() -> Void)?

    init(
        runner: AskRunner, egress: ModelEgressPolicy,
        openSettings: @escaping () -> Void, openCitation: @escaping (URL) -> Void
    ) {
        self.runner = runner
        self.egress = egress
        self.openSettings = openSettings
        self.openCitation = openCitation
        isOffline = egress.isOffline
        offlineObservation = egress.observeOffline { [weak self] offline in
            guard let self else { return }
            isOffline = offline
            retire()
        }
    }

    func configureLiveWebSearch(_ search: AskWebSearch?) {
        retire()
        self.search = search.flatMap {
            $0.egress === egress && $0.publicationScope == .sessionOnly ? $0 : nil
        }
    }

    #if DEBUG
        func bindProviderSettings(_ settings: AskWebProviderSettings, transport: @escaping AskWebSearch.Transport) {
            settings.onChange = { [weak self, weak settings] in
                guard let self, let settings else { return }
                let permit = settings.configurationPermit()
                let provider: AskWebSearch.Provider?
                switch settings.provider {
                case .none: provider = nil
                case .searxng: provider = settings.instanceURL.map { .searxng(instance: $0) }
                case .exa: provider = (try? settings.credentials.readExaKey()).map { .exa(apiKey: $0) }
                }
                let search = provider.flatMap {
                    AskWebSearch(
                        provider: $0, maximumQueryBytes: 512, egress: egress, providerPermit: permit,
                        transport: transport)
                }
                configureLiveWebSearch(search)
            }
            settings.onChange()
        }
    #endif

    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        retire()
        isEnabled = enabled
    }

    var canReview: Bool { isEnabled && !isOffline && !isRetiring && search != nil }

    func register(_ approval: AskWebSearch.Approval, host: UUID, versionID: String) {
        active[host] = approval
        versions.insert(versionID)
    }

    func release(_ approval: AskWebSearch.Approval, host: UUID) {
        if active[host] === approval { active[host] = nil }
    }

    func contains(_ versionID: String) -> Bool { canReview && versions.contains(versionID) }

    func trackReading(_ reply: ReadAloud.Reply, by reader: ReadAloud) {
        let versionID = reply.versionID
        stopReading = { [weak reader] in reader?.stop(versionID: versionID) }
    }

    private func retire() {
        for approval in active.values { approval.cancel() }
        active.removeAll()
        versions.removeAll()
        stopReading?()
        stopReading = nil
        let next = UUID()
        revision = next
        isRetiring = true
        let previous = retirement
        retirement = Task { [weak self, runner] in
            // Keep admissions closed through the entire queue of older retirement requests.
            await previous?.value
            await runner.retireLiveWebResults()
            guard let self, revision == next else { return }
            retirement = nil
            isRetiring = false
        }
    }
}
