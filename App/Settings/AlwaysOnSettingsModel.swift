import Foundation
import HaloCore
import HaloPlatform
import HaloUI
import Observation

/// Settings › Always-on (add-always-on D9, D11, task 5.7): the switch and state line over `AlwaysOnController`, the
/// two keep windows over `AlwaysOnSettings`, the space used and Delete All Conversations… over the store seam.
///
/// A shorter window that would erase something now is held and asked first, as `MeetingRetentionModel` does; one
/// whose count cannot be read is not written. Delete All ends the open conversation first, because the journal
/// refuses to delete one that is recording (D9). A changed window applies to the open conversation through the
/// sweep and to the next one when it begins.
@MainActor @Observable final class AlwaysOnSettingsModel {
    /// Which window is being shortened while its question is asked.
    private enum Side: Equatable {
        case text(AlwaysOnTextRetention)
        case audio(AlwaysOnAudioRetention)
    }

    private struct Pending: Equatable {
        var side: Side
        /// Nil while the count is read.
        var question: String?
    }

    /// The open library, or nil before it opens.
    var library: (any AlwaysOnLibrary)?
    private var pending: Pending?
    private var deleteAllFailed = false
    private var countFailed = false
    private var bytes: Int64?

    @ObservationIgnored private let settings: AlwaysOnSettings
    @ObservationIgnored private let controller: @MainActor () -> AlwaysOnController?
    @ObservationIgnored private let openPolicy: @MainActor () -> Void
    @ObservationIgnored private let now: @MainActor () -> Date

    init(
        settings: AlwaysOnSettings, controller: @escaping @MainActor () -> AlwaysOnController?,
        openPolicy: @escaping @MainActor () -> Void = {}, now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.settings = settings
        self.controller = controller
        self.openPolicy = openPolicy
        self.now = now
    }

    var state: AlwaysOnSettingsViewState {
        let state = controller()?.state ?? .off
        return AlwaysOnSettingsViewState(
            isOn: state.isOn, stateLine: line(for: state), offer: offer(for: state),
            textRetention: shownText.rawValue, audioRetention: shownAudio.rawValue,
            spaceUsed: bytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) },
            confirmation: pending?.question, shortenFailed: countFailed, canDeleteAll: library != nil,
            deleteAllFailed: deleteAllFailed)
    }

    var actions: AlwaysOnSettingsActions {
        AlwaysOnSettingsActions(
            setOn: { [weak self] on in
                guard let controller = self?.controller() else { return }
                if on { controller.turnOn(from: .settings) } else { controller.turnOff(from: .settings) }
            },
            resume: { [weak self] in self?.controller()?.resume(from: .settings) },
            setTextRetention: { [weak self] raw in
                guard let choice = AlwaysOnTextRetention(rawValue: raw) else { return }
                Task { @MainActor [weak self] in await self?.setText(choice) }
            },
            setAudioRetention: { [weak self] raw in
                guard let choice = AlwaysOnAudioRetention(rawValue: raw) else { return }
                Task { @MainActor [weak self] in await self?.setAudio(choice) }
            },
            confirmShorterWindow: { [weak self] in Task { @MainActor [weak self] in await self?.confirm() } },
            cancelShorterWindow: { [weak self] in self?.cancel() },
            deleteAll: { [weak self] in Task { @MainActor [weak self] in await self?.deleteAll(erasing: false) } },
            eraseAll: { [weak self] in Task { @MainActor [weak self] in await self?.deleteAll(erasing: true) } },
            openPolicy: { [weak self] in self?.openPolicy() })
    }

    // MARK: Reading

    /// The window a picker shows: the held choice while it is asked, else the setting.
    private var shownText: AlwaysOnTextRetention {
        if case .text(let choice)? = pending?.side { return choice }
        return settings.textRetention
    }

    private var shownAudio: AlwaysOnAudioRetention {
        if case .audio(let choice)? = pending?.side { return choice }
        return settings.audioRetention
    }

    private func line(for state: AlwaysOnState) -> String? {
        switch state {
        case .off: nil
        case .recording: AlwaysOnSettingsViewState.recordingLine
        case .paused: state.words
        }
    }

    private func offer(for state: AlwaysOnState) -> AlwaysOnSettingsViewState.Offer? {
        switch state.offeredAction {
        case nil: nil
        case .resume, .resumeByClick: .resume
        case .resumesByItself: .waits
        }
    }

    // MARK: The windows

    /// Reads the space the conversations use, for the pane's row.
    func refreshSpaceUsed() async {
        guard let library else {
            bytes = nil
            return
        }
        bytes = try? await library.heardBytes()
    }

    /// Recomputes both windows and sweeps what has expired: when the library opens and after a change. The store's
    /// own hourly and wake sweep covers the rest.
    func apply() async {
        guard let library else { return }
        do {
            let result = try await library.applyHeardRetention(
                textSeconds: settings.textRetention.seconds, audioSeconds: settings.audioRetention.seconds,
                at: now())
            HaloLog.store.notice("\(AlwaysOnLogLine.retention(result), privacy: .public)")
        } catch {
            HaloLog.store.notice("\(AlwaysOnLogLine.failed(.retention), privacy: .public)")
        }
        await refreshSpaceUsed()
    }

    private func setText(_ choice: AlwaysOnTextRetention) async {
        let new = choice.seconds ?? .infinity
        await set(
            .text(choice), shortens: new < settings.textRetention.seconds ?? .infinity,
            count: { library, now in
                try await library.heardCount(textBefore: now.addingTimeInterval(-new), audioBefore: nil)
            },
            question: { AlwaysOnSettingsViewState.shortenText(count: $0, window: choice.title) })
    }

    private func setAudio(_ choice: AlwaysOnAudioRetention) async {
        await set(
            .audio(choice), shortens: choice.seconds < settings.audioRetention.seconds,
            count: { library, now in
                try await library.heardCount(
                    textBefore: nil, audioBefore: now.addingTimeInterval(-choice.seconds))
            },
            question: { AlwaysOnSettingsViewState.shortenAudio(count: $0, window: choice.title) })
    }

    /// Writes `side`, or holds it and asks first when it is shorter and would erase something now.
    private func set(
        _ side: Side, shortens: Bool, count: (any AlwaysOnLibrary, Date) async throws -> Int,
        question: (Int) -> String
    ) async {
        guard pending == nil else { return }
        countFailed = false
        guard shortens, let library else { return await write(side) }
        let held = Pending(side: side)
        pending = held
        do {
            let count = try await count(library, now())
            guard pending == held else { return }
            if count > 0 {
                pending?.question = question(count)
            } else {
                pending = nil
                await write(side)
            }
        } catch {
            HaloLog.store.notice("\(AlwaysOnLogLine.failed(.retention), privacy: .public)")
            pending = nil
            countFailed = true
        }
    }

    /// Delete Now: writes the held window and runs the sweep.
    private func confirm() async {
        guard let held = pending, held.question != nil else { return }
        pending = nil
        await write(held.side)
    }

    /// Cancel: the previous window shows again and nothing is erased.
    private func cancel() {
        guard pending?.question != nil else { return }
        pending = nil
    }

    private func write(_ side: Side) async {
        switch side {
        case .text(let choice): settings.textRetention = choice
        case .audio(let choice): settings.audioRetention = choice
        }
        await apply()
    }

    // MARK: Delete All

    /// Move to Trash, or Erase Immediately. The open conversation ends first (D9).
    private func deleteAll(erasing: Bool) async {
        guard let library else { return }
        let now = now()
        let delete = {
            if erasing {
                try await library.deleteAllHeardNow()
            } else {
                try await library.trashAllHeard(at: now)
            }
        }
        do {
            if let controller = controller() {
                try await controller.withConversationsClosed(delete)
            } else {
                try await delete()
            }
            deleteAllFailed = false
        } catch {
            HaloLog.store.notice("\(AlwaysOnLogLine.failed(.deleteAll), privacy: .public)")
            deleteAllFailed = true
        }
        await refreshSpaceUsed()
    }
}
