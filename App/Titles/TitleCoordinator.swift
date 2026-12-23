import CoreGraphics
import Foundation
import HaloCore
import HaloData

/// The store calls titling makes (add-notes-ai D15, D19). `LocalStore` conforms.
nonisolated protocol TitleStore: Sendable {
    func itemsNeedingTitles(since: Date, limit: Int) async throws -> [ItemNeedingTitle]
    func saveItemTitle(
        _ title: String?, for item: ItemTitleKind, id: String, source: String, model: String?, at time: Date
    ) async throws -> Bool
    func deleteWrittenTitles() async throws -> Int
}

extension LocalStore: TitleStore {}

/// The language model service as titling uses it: the public contract only. There is no call that loads a model
/// here: titling asks only a model that something else loaded. `LLMServiceClient` conforms.
nonisolated protocol TitleService: Sendable {
    var hasLiveConnection: Bool { get async }
    func status() async throws -> LLMServiceStatus
    func generate(_ generation: LLMRequest) async throws -> LLMResult
    func cancel(requestID: UUID) async
}

extension LLMServiceClient: TitleService {}

/// Writes short titles for settled dictations in the background, one request at a time, newest first (add-notes-ai
/// D15, D16). It never runs on the dictation path: it follows the history's changes and waits while the dictation
/// guard is held, a meeting records, Low Power Mode is on or memory is short.
///
/// It never loads a model. Loading would need a way to give the memory back without unloading a model that another
/// request uses (`unloadIfUnused`, not in the client yet), so until then it titles only while the main model is
/// already resident: the last day's items, and older ones too while the Mac is plugged in and left alone. Nothing
/// here logs a title or an item's words.
@MainActor final class TitleCoordinator {
    struct Dependencies {
        var store: any TitleStore
        var service: any TitleService
        var isEnabled: @MainActor () -> Bool
        /// A meeting is recording or paused.
        var isRecording: @MainActor () -> Bool
        /// The app-wide dictation guard.
        var isGuardHeld: @MainActor () -> Bool
        var isLowPower: @MainActor () -> Bool = { ProcessInfo.processInfo.isLowPowerModeEnabled }
        var isOnPower: @MainActor () -> Bool = { VaultExchange.isOnACPower() }
        /// Seconds since the last key, click or pointer move.
        var idleSeconds: @MainActor () -> TimeInterval = { TitleCoordinator.secondsSinceInput() }
        /// A title was written or removed: the lists read these dictations again. Nil means all of them.
        var changed: @MainActor (_ id: String?) async -> Void
        var now: @MainActor () -> Date = { Date() }
        var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    }

    /// How long a closed gate waits before the next look. Nothing runs while nothing needs a title.
    static let retry = Duration.seconds(30)
    /// How long the Mac must be left alone before older items are titled.
    static let idleForBacklog: TimeInterval = 300
    /// What counts as recent while the person is at the Mac.
    static let recent: TimeInterval = 86_400
    private static let batch = 20

    private enum Step {
        /// An item was handled: look at the next one.
        case next
        /// Items wait, and something holds them back.
        case wait
        /// Nothing to do, or the setting is off.
        case done
    }

    private let dependencies: Dependencies
    private var task: Task<Void, Never>?
    private var follower: Task<Void, Never>?
    private var woken = false
    /// Items wait and no title can be written now, so the library is not read again until one can.
    private var heldBack = false
    /// Items whose request failed in this run of Halo: not asked again until the next launch.
    private var failed: Set<String> = []
    private var requestID: UUID?
    private var written = 0
    private var refused = 0
    private var milliseconds = 0

    init(_ dependencies: Dependencies) {
        self.dependencies = dependencies
    }

    isolated deinit {
        task?.cancel()
        follower?.cancel()
    }

    /// Follows the history's changes and takes up what is waiting. A setting turned off while the library was closed
    /// removes the titles now.
    func start(_ history: DictationHistory) {
        guard follower == nil else { return }
        follower = Task { [weak self] in
            let changes = await history.changes()
            await self?.settingChanged()
            for await change in changes {
                switch change {
                case .changed, .reloaded: self?.wake()
                case .removed, .deletedAll, .transcribing, .recoveredNotice, .notSaved: break
                }
            }
        }
    }

    func stop() {
        follower?.cancel()
        follower = nil
        task?.cancel()
    }

    /// Takes up whatever needs a title, if nothing is running yet.
    func wake() {
        woken = true
        guard task == nil, dependencies.isEnabled() else { return }
        task = Task(priority: .utility) { [weak self] in await self?.run() }
    }

    /// Write short titles changed (add-notes-ai D19): on takes up the waiting items; off stops the request that is
    /// running and removes every title Halo wrote.
    func settingChanged() async {
        guard !dependencies.isEnabled() else { return wake() }
        if let running = task {
            running.cancel()
            if let requestID { await dependencies.service.cancel(requestID: requestID) }
            await running.value
        }
        guard !dependencies.isEnabled() else { return wake() }
        do {
            guard try await dependencies.store.deleteWrittenTitles() > 0 else { return }
            await dependencies.changed(nil)
        } catch {
            HaloLog.app.notice("titles failed code=delete")
        }
    }

    /// Waits for the run in progress (tests).
    func settle() async {
        while let task { await task.value }
    }

    nonisolated static func secondsSinceInput() -> TimeInterval {
        guard let anyInput = CGEventType(rawValue: UInt32.max) else { return 0 }
        return CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: anyInput)
    }

    private func run() async {
        heldBack = false
        while !Task.isCancelled {
            woken = false
            let outcome = await step()
            if outcome == .next { continue }
            report()
            if outcome == .done {
                if woken, dependencies.isEnabled() { continue }
                break
            }
            do { try await dependencies.sleep(Self.retry) } catch { break }
        }
        report()
        task = nil
    }

    private func step() async -> Step {
        guard dependencies.isEnabled() else { return .done }
        if heldBack, await availableModel() == nil { return .wait }
        heldBack = false
        let pending: [ItemNeedingTitle]
        do {
            pending = try await dependencies.store.itemsNeedingTitles(
                since: Date(timeIntervalSince1970: 0), limit: Self.batch + failed.count)
        } catch {
            HaloLog.app.notice("titles failed code=list")
            return .done
        }
        let waiting = pending.filter { !failed.contains($0.id) }
        guard !waiting.isEmpty else { return .done }
        guard let model = await availableModel() else {
            heldBack = true
            return .wait
        }
        let older =
            dependencies.isOnPower() && dependencies.idleSeconds() >= Self.idleForBacklog
        let since = older ? Date(timeIntervalSince1970: 0) : dependencies.now().addingTimeInterval(-Self.recent)
        // Newest first, so when the first is too old every other one is.
        guard let item = waiting.first, item.createdAt >= since else { return .wait }
        // Read again after the awaits: a dictation may have started meanwhile.
        guard mayRun, !Task.isCancelled, dependencies.isEnabled() else { return .wait }
        return await write(item, model: model)
    }

    /// The model that can write a title now: resident, with nothing in the way.
    private func availableModel() async -> String? {
        guard mayRun, await dependencies.service.hasLiveConnection,
            let status = try? await dependencies.service.status(), status.pressure == .normal
        else { return nil }
        return Self.residentMainModel(status)
    }

    private var mayRun: Bool {
        !dependencies.isRecording() && !dependencies.isGuardHeld() && !dependencies.isLowPower()
    }

    private static func residentMainModel(_ status: LLMServiceStatus) -> String? {
        status.residency.first { residency in
            if case .resident = residency.state { return residency.slot == .main }
            return false
        }?.modelID
    }

    private func write(_ item: ItemNeedingTitle, model: String) async -> Step {
        var request = ItemTitler.request(kind: item.kind, source: item.source)
        request.expectedModelID = model
        requestID = request.id
        defer { requestID = nil }
        let started = ContinuousClock.now
        let result: LLMResult
        do {
            result = try await dependencies.service.generate(request)
        } catch LLMServiceError.cancelled, LLMServiceError.notEnoughMemory, LLMServiceError.loadFailed {
            return .wait
        } catch {
            failed.insert(item.id)
            HaloLog.app.notice("titles failed code=generate")
            return .next
        }
        guard !Task.isCancelled, dependencies.isEnabled() else { return .done }
        guard result.finish != .cancelled else { return .wait }
        let outcome = ItemTitler.resolve(reply: result.text, source: item.source)
        do {
            let saved = try await dependencies.store.saveItemTitle(
                outcome.title, for: item.kind, id: item.itemID, source: item.source, model: result.stats.modelID,
                at: dependencies.now())
            let elapsed = started.duration(to: .now).components
            milliseconds += Int(elapsed.seconds) * 1_000 + Int(elapsed.attoseconds / 1_000_000_000_000_000)
            guard saved else { return .next }
            if outcome.title == nil {
                refused += 1
            } else {
                written += 1
                await dependencies.changed(item.itemID)
            }
        } catch {
            failed.insert(item.id)
            HaloLog.app.notice("titles failed code=save")
        }
        return .next
    }

    /// One line per stretch of work: counts and milliseconds only.
    private func report() {
        guard written + refused > 0 else { return }
        HaloLog.app.notice(
            "titles written=\(self.written, privacy: .public) refused=\(self.refused, privacy: .public) ms=\(self.milliseconds, privacy: .public)"
        )
        (written, refused, milliseconds) = (0, 0, 0)
    }
}
