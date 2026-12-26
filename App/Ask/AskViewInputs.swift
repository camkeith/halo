import AppKit
import HaloCore
import HaloData
import HaloUI
import SwiftUI

/// Map stored values into the package's presentation inputs without giving HaloUI access to the library.
enum AskViewInputs {
    static func chatRow(_ row: AskConversationRow, activity: AskRunner.Activity?, unread: Bool) -> AskChatRowInput {
        .init(
            id: row.id, title: row.title, updatedAt: row.updatedAt,
            state: activity == nil && unread ? .unread : chatState(activity))
    }

    private static func chatState(_ activity: AskRunner.Activity?) -> AskChatRowInput.State {
        switch activity {
        case .none: .idle
        case .waitingForModel: .waiting
        case .queued(let position, let predecessor): .queued(position: position, predecessor: predecessor)
        case .writing(let since): .writing(since: since)
        }
    }

    static func draftCard(_ item: AskSession.DraftFile) -> AskCardInput {
        let draft = item.file.draft
        if draft.kind == "pasted", let text = draft.extractedText {
            return AskCardInput(
                id: item.id, kind: .pasted, name: item.file.reference.name, typeName: "Text",
                firstLine: AskPaste.firstLine(text), wordCount: AskPaste.wordCount(text))
        }
        return card(
            id: item.id, name: item.file.reference.name, kind: draft.kind, pages: draft.pageCount,
            lines: draft.lineCount, thumbnail: draft.thumbnail)
    }

    /// A sent version's attachments, in its order, decrypted from the library when shown; pasted text offers Edit,
    /// which edits the message.
    static func sentPreviews(
        _ version: AskVersion, blobs: [String: AskAttachmentCardMetadata], edit: (@MainActor () -> Void)?
    ) -> [AttachmentPreviewController.Item] {
        version.attachments.map { reference in
            let metadata = blobs[reference.blobHash]
            let kind = metadata?.kind ?? "file"
            return AttachmentPreviewController.Item(
                source: .stored(hash: reference.blobHash), name: reference.name, kind: kind,
                thumbnail: metadata?.thumbnail, edit: kind == "pasted" ? edit : nil)
        }
    }

    private static func editAction(_ allowed: Bool, session: AskSession, version: AskVersion)
        -> (@MainActor () -> Void)?
    {
        guard allowed else { return nil }
        return { session.beginEdit(version) }
    }

    /// A draft card's preview draws from the draft's own bytes, or reads the owner's file when shown (D3 rule 3).
    static func draftPreview(_ item: AskSession.DraftFile) -> AttachmentPreviewController.Item {
        let draft = item.file.draft
        let source: AttachmentPreviewController.Item.Source =
            switch draft.content {
            case .data(let bytes): .memory(bytes)
            case .file(let url): .file(url)
            }
        return .init(source: source, name: item.file.reference.name, kind: draft.kind, thumbnail: draft.thumbnail)
    }

    private static func card(
        id: String, name: String, kind: String, pages: Int?, lines: Int?, thumbnail: Data?
    ) -> AskCardInput {
        let type: String
        switch kind {
        case "pdf": type = "PDF"
        case "image": type = "Image"
        case "markdown": type = "Markdown"
        case "rtf": type = "Rich text"
        case "text": type = "Text"
        default: type = "File"
        }
        let detail =
            pages.map { "\($0) \($0 == 1 ? "page" : "pages")" }
            ?? lines.map { "\($0) \($0 == 1 ? "line" : "lines")" }
        return AskCardInput(
            id: id, kind: kind == "image" ? .image : .file, name: name, typeName: type, detail: detail,
            unreadable: kind == "file", symbol: kind == "image" ? "photo" : "doc",
            thumbnail: thumbnail.flatMap(NSImage.init(data:)))
    }

    static func lookIn(_ scope: AskScope) -> AskComposerState.LookIn {
        let all = LookInRowInput(id: "everything", label: "Everything", checked: scope.isEverything)
        let kinds = scope.shipped.map {
            LookInRowInput(id: $0.rawValue, label: $0.title, checked: scope.kinds.contains($0))
        }
        return .init(
            label: scope.label, symbol: "line.3.horizontal.decrease", narrowed: !scope.isEverything,
            menu: .init(sections: [[all], kinds]))
    }

    static func message(
        _ transcript: AskSession.Transcript, version: AskVersion, now: Date, edit: AskSession.MessageEdit? = nil,
        count: Int = 1
    ) -> AskMessageInput {
        let savedCards = (edit?.cards ?? Array(version.attachments.indices)).compactMap { index in
            let ref = version.attachments[index]
            return transcript.blobs[ref.blobHash].map { blob in
                card(
                    id: String(index), name: ref.name, kind: blob.kind, pages: blob.pageCount,
                    lines: blob.lineCount, thumbnail: blob.thumbnail)
            }
        }
        let format = AskTimeFormat()
        return AskMessageInput(
            text: edit?.text ?? version.text, cards: savedCards + (edit?.addedFiles.map(draftCard) ?? []),
            lookIn: lookIn(edit?.lookIn ?? version.lookIn),
            time: format.time(version.sentAt, now: now), sentTooltip: format.sentTooltip(version.sentAt),
            ordinal: version.ordinal, count: count)
    }

    static func queuedRow(
        _ queued: AskRunner.QueuedMessage, appearance: AskAppearance, refused: AskRunner.RefusedFollowUp? = nil,
        canRetry: Bool = false, canRestore: Bool = false, perform: @escaping (AskMessageAction) -> Void
    ) -> AskThreadRow {
        let version = queued.version
        let cards = zip(version.attachments, queued.attachments).enumerated().map { index, pair in
            let (ref, file) = pair
            return card(
                id: String(index), name: ref.name, kind: file.kind, pages: file.pageCount,
                lines: file.lineCount, thumbnail: file.thumbnail)
        }
        let failure = refused.map { pending in
            switch pending.reason {
            case .invalidAttachment: "Not sent. An attachment changed or couldn’t be read."
            case .libraryUnavailable: "Not sent. Couldn’t save to your library."
            case .versionChanged: "Not sent. Restore the draft to send it again."
            case .replyCancelled: "Not sent. You cancelled the reply."
            case .stoppedAll: "Not sent. You stopped all replies."
            }
        }
        let label = failure ?? "Queued message"
        let message = AskMessageInput(
            text: version.text, cards: cards, lookIn: lookIn(version.lookIn), time: "",
            sentTooltip: label, queued: true, queueFailure: failure, canRetryQueue: canRetry,
            canRestoreQueue: canRestore)
        return AskThreadRow(turn: version.turnID, version: version.id, side: .owner, label: label) {
            AskMessageRow(
                message: message, canSend: false, appearance: appearance, cards: AskCardActions(),
                toggleLookIn: { _ in nil }, perform: perform)
        }
    }

    static func rows(
        _ transcript: AskSession.Transcript, session: AskSession, appearance: AskAppearance, canChangeVersion: Bool,
        moveToTrash: (@MainActor () -> Void)?,
        isShowingChat: @escaping @MainActor () -> Bool = { true },
        isShowingWeb: @escaping @MainActor () -> Bool = { true },
        allowsFailedReplyRetry: Bool = false,
        branch: (@MainActor (String) -> Void)? = nil,
        addEditFiles: (@MainActor (UUID) -> Void)? = nil,
        showCitation: ((AskSourceRecord, AskSourceInput, String?, NSView, @escaping @MainActor () -> Bool) -> Void)? =
            nil
    ) -> [AskThreadRow] {
        let versions = transcript.thread.selectedPath()
        let counts = Dictionary(uniqueKeysWithValues: transcript.thread.turns.map { ($0.id, $0.versions.count) })
        let format = AskTimeFormat()
        let now = Date.now
        let preview = session.preview
        let canChangeVersion = canChangeVersion && preview?.saveFailed != true
        let edit = session.edit
        let changing = session.isChangingVersion
        let attaching = session.isAttaching
        let copyPresentationID = session.copyPresentationID
        return versions.flatMap { version -> [AskThreadRow] in
            let draft = edit.flatMap { $0.versionID == version.id ? $0 : nil }
            let count = canChangeVersion && edit == nil ? (counts[version.turnID] ?? 1) : 1
            let message = message(transcript, version: version, now: now, edit: draft, count: count)
            let previewable: [Int] = draft == nil ? Array(version.attachments.indices) : []
            let editMessage = editAction(canChangeVersion && edit == nil, session: session, version: version)
            let owner = AskThreadRow(turn: version.turnID, version: version.id, side: .owner, label: "You") {
                AskMessageRow(
                    message: message,
                    editing: draft.map { draft in
                        Binding(
                            get: { session.edit?.id == draft.id ? session.edit?.text ?? draft.text : draft.text },
                            set: { text in session.changeEdit(draft.id) { $0.text = text } })
                    },
                    canSend: !changing && !attaching
                        && (draft.map {
                            $0.attachmentCount > 0 || !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        } ?? false),
                    canAddFiles: canChangeVersion && addEditFiles != nil
                        && (draft.map { $0.attachmentCount < AskAttachmentLimits.perMessage } ?? false),
                    canEdit: canChangeVersion && edit == nil,
                    canRemember: session.remember != nil && !version.text.allSatisfy(\.isWhitespace),
                    appearance: appearance,
                    cards: AskCardActions(
                        remove: { card in
                            guard let draft else { return }
                            if let index = Int(card) {
                                session.removeEditCard(draft.id, index: index)
                            } else {
                                session.removeAddedEditFile(draft.id, fileID: card)
                            }
                        },
                        anchoredPreview: { id, anchor in
                            guard let card = Int(id), let index = previewable.firstIndex(of: card),
                                session.transcript?.thread.id == transcript.thread.id,
                                session.transcript?.thread.selectedPath().contains(where: { $0.id == version.id })
                                    == true
                            else { return }
                            let items = sentPreviews(version, blobs: transcript.blobs, edit: editMessage)
                            session.attachmentPreview.show(items, at: index, from: anchor)
                        }, anchoredPreviewIDs: Set(previewable.map(String.init))),
                    toggleLookIn: { kind in
                        guard let draft else { return nil }
                        return session.toggleEditScope(draft.id, kind: kind).map { lookIn($0).menu }
                    },
                    copy: { session.copyText(version.text) },
                    perform: { action in
                        switch action {
                        case .edit: session.beginEdit(version)
                        case .addFiles: if let draft { addEditFiles?(draft.id) }
                        case .cancel: if let draft { session.cancelEdit(draft.id) }
                        case .send: if let draft { Task { await session.sendEdit(draft.id) } }
                        case .previous: Task { await session.stepVersion(version.id, by: -1) }
                        case .next: Task { await session.stepVersion(version.id, by: 1) }
                        case .remember: session.remember?(MemoryRequest(version))
                        default: break
                        }
                    })
            }
            let reply = version.reply
            let details = transcript.replies[version.id]
            let live = session.livePreview(for: version)
            guard reply != nil || live?.evidenceLine != nil else { return [owner] }
            let web = transcript.requestedRevealID == nil ? session.sessionWebReply(for: version) : nil
            let hasWebAnswer = web?.answer != nil
            let text = web?.answer ?? live?.text ?? reply?.text ?? ""
            let records = (live?.sources ?? details?.sources ?? []).filter {
                !hasWebAnswer || web?.localSourceNumbers.contains($0.number) == true
            }
            let citations = AskCitations(text, passages: Set(records.map(\.number)))
            // The prompt's numbers label evidence until a citation appears. Then show only the cited cards,
            // in first-use order, so an uncited passage cannot share a displayed number with a citation.
            let shown =
                citations.cited.isEmpty
                ? records
                : citations.cited.compactMap { number in
                    records.first { $0.number == number }
                }
            let sources = shown.enumerated().map { index, record in
                source(record, number: citations.cited.isEmpty ? record.number : index + 1, format: format, now: now)
            }
            var evidence =
                live?.evidenceLine
                ?? details?.evidence.map {
                    AskPassages.evidenceLine(
                        kinds: $0.kinds.compactMap(AskScope.Kind.init(rawValue:)), passages: $0.passages,
                        items: $0.items, dates: $0.dates, calendar: format.calendar, locale: format.locale)
                }
            evidence = preferences(in: details).map { (evidence.map { $0 + " · " } ?? "") + $0 } ?? evidence
            let date = reply?.finishedAt ?? reply?.startedAt ?? version.sentAt
            let canRetry = canChangeVersion && edit == nil && !changing
            let smallerName: String? = session.smallerModel(than: reply?.modelID)?.displayName
            let result: AskReplyResult
            if live?.saveFailed == true {
                result = .failed(
                    "Halo couldn’t save this reply. It’s still available while Halo is open.", recovery: .saveReply)
            } else if hasWebAnswer, let model = web?.modelID {
                result = .generated(model: model, mode: "Ask with Web")
            } else {
                result = replyResult(
                    reply, details: details, canRetry: canRetry, canOpenModels: session.canOpenModels,
                    canRetryFailedReply: allowsFailedReplyRetry && edit == nil && !changing,
                    canAttachAsFile: canChangeVersion
                        && session.canAttachMessageAsFile(version, in: transcript.thread.id),
                    smallerModel: smallerName)
            }
            let blocks = replyBlocks(text, final: result != .working, citations: citations)
            let waitingModel = ModelRegistry.languageModels.first { $0.id == live?.waitingForModelID }
            let pause = live?.phase == .pausedForDictation ? "Paused while you dictate" : nil
            let queueStatus: String?
            if live != nil, case .queued = session.activity[transcript.thread.id] {
                queueStatus = chatState(session.activity[transcript.thread.id]).status(at: now)
            } else {
                queueStatus = nil
            }
            let status = pause ?? queueStatus ?? waitingModel.map { "Answers when \($0.displayName) is ready" }
            let line =
                status ?? evidence
                ?? (result == .working
                    ? "Looking in your library…" : result == .noModel ? "No model was used" : "Worked for")
            let completed = blocks.completed
            let readable =
                reply?.state.isFinal == true ? session.readAloud.reply(versionID: version.id, blocks: completed) : nil
            let reading = session.readAloud.readingVersionID == version.id
            var input = AskReplyInput(
                versionID: version.id,
                completed: completed,
                open: blocks.open, sources: sources, result: result,
                workLine: line, evidence: status == nil ? [] : evidence.map { [$0] } ?? [],
                time: format.time(date, now: now),
                timeTooltip: format.finishedTooltip(date, took: Double(details?.durationMilliseconds ?? 0) / 1000),
                spokenText: "Halo", spokenValue: text.isEmpty ? line : text, last: version.id == versions.last?.id,
                readAloudAvailable: readable != nil || reading, reading: reading,
                ordinal: version.ordinal, count: count,
                retryAvailable: canRetry && result != .working && result != .noModel && result.notice?.recovery == nil
                    && details?.failure != AskLogLine.FailureReason.tooLong.rawValue
                    && details?.failure != AskLogLine.FailureReason.modelCheckFailed.rawValue,
                copyAvailable: !text.isEmpty, branchAvailable: branch != nil && canRetry && reply != nil,
                canCancelWait: queueStatus != nil && canChangeVersion,
                webSources: web?.citations.map {
                    .init(title: $0.title, provider: $0.provider, host: $0.url?.host)
                } ?? [])
            (input.changes, input.changesNote) = session.changeCards(for: version)
            let memory = session.memoryCard(for: version)
            let answer = AskThreadRow(
                turn: version.turnID, version: version.id, side: .reply, label: "Halo",
                accessibilityStatus: pause ?? queueStatus,
                finished: result != .working
            ) {
                VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
                    AskReplyView(
                        reply: input, appearance: appearance,
                        recover: { recovery in
                            switch recovery {
                            case .retry, .tryAgain: Task { await session.retryAsking(version.id) }
                            case .attachAsFile:
                                guard canChangeVersion, isShowingChat() else { return }
                                session.attachMessageAsFile(version, in: transcript.thread.id)
                            case .useSmaller:
                                let smaller: ModelSpec.ID? = session.smallerModel(than: reply?.modelID)?.id
                                if let smaller { Task { await session.retry(version.id, using: smaller) } }
                            case .openModels: session.openModelsForFailedReply(reply?.modelID)
                            case .saveReply:
                                Task { await session.retryReplySave(in: transcript.thread.id, versionID: version.id) }
                            case .cancelWait:
                                Task {
                                    await session.cancelQueuedReply(in: transcript.thread.id, versionID: version.id)
                                }
                            }
                        },
                        copy: {
                            guard let copyPresentationID, session.copyPresentationID == copyPresentationID,
                                isShowingChat(), !hasWebAnswer || isShowingWeb()
                            else { return false }
                            return session.copyReply(
                                version, in: transcript.thread.id, revealing: transcript.requestedRevealID,
                                requiresWebAnswer: hasWebAnswer)
                        },
                        presentMenu: session.presentReplyMenu,
                        perform: { action in
                            switch action {
                            case .retry: Task { await session.retryAsking(version.id) }
                            case .readAloud:
                                if let readable, isShowingChat(), !hasWebAnswer || isShowingWeb() {
                                    session.readReply(
                                        readable, from: version, in: transcript.thread.id,
                                        revealing: transcript.requestedRevealID, requiresWebAnswer: hasWebAnswer)
                                }
                            case .stopReading: session.readAloud.stop(versionID: version.id)
                            case .branch: if input.branchAvailable { branch?(version.id) }
                            case .trash: moveToTrash?()
                            default: break
                            }
                        },
                        selectVersion: { delta in
                            Task { await session.stepVersion(version.id, by: delta) }
                        },
                        citation: { number, anchor in
                            let isCurrent: @MainActor () -> Bool = {
                                guard isShowingChat(),
                                    session.currentReply(
                                        version, in: transcript.thread.id, revealing: transcript.requestedRevealID)
                                        != nil
                                else { return false }
                                if !hasWebAnswer { return true }
                                return isShowingWeb()
                                    && session.currentWebReply(
                                        for: version, in: transcript.thread.id,
                                        revealing: transcript.requestedRevealID) != nil
                            }
                            guard isCurrent(), let index = sources.firstIndex(where: { $0.id == number }) else {
                                return
                            }
                            showCitation?(shown[index], sources[index], reply?.id, anchor, isCurrent)
                        },
                        openWebCitation: { index in
                            guard isShowingChat(), isShowingWeb(), let web, web.citations.indices.contains(index),
                                let url = web.citations[index].url
                            else { return }
                            _ = session.openWebCitation(
                                index, url: url, from: version, in: transcript.thread.id,
                                revealing: transcript.requestedRevealID)
                        },
                        change: { action in Task { await session.performChange(action, for: version) } })
                    if let memory {
                        AskMemoryCardView(
                            card: memory, appearance: appearance,
                            choose: { session.chooseMemoryKind($0, for: version) },
                            tick: { session.tickAlsoDeleted($0, for: version) },
                            perform: { action in Task { await session.performMemory(action, for: version) } })
                    }
                }
            }
            return [owner, answer]
        }
    }

    /// What the line under an answer says about how the owner wants answers written.
    static func preferences(in details: AskReplyDetails?) -> String? {
        guard let details else { return nil }
        if details.evidence?.kinds.contains(AskEvidenceRecord.preferencesLeftOut) == true {
            return "No room for your preferences"
        }
        let count = details.preferences
        return count > 0 ? "Used \(count) \(count == 1 ? "preference" : "preferences")" : nil
    }

    static func replyResult(
        _ reply: AskReply?, details: AskReplyDetails?, canRetry: Bool, canOpenModels: Bool = false,
        canRetryFailedReply: Bool = false, canAttachAsFile: Bool = false, smallerModel: String? = nil
    ) -> AskReplyResult {
        let canTryAgain = canRetry || canRetryFailedReply
        return switch reply?.state {
        case .searchOnly: .searchOnly
        case .stopped where details?.isForgotten == true: .forgotten
        case .stopped where details?.failure == "interrupted":
            .interrupted("Halo quit while this was writing.", recovery: canRetry ? .retry : nil)
        case .stopped: .stopped
        case .done where reply?.modelID == nil && reply?.text.isEmpty == false: .noModel
        case .done: reply?.modelID.map { .generated(model: $0, mode: "Ask") } ?? .stopped
        case .failed where details?.failure == AskLogLine.FailureReason.tooLong.rawValue:
            tooLongFailure(modelID: reply?.modelID, canAttach: canAttachAsFile, quickAsk: canRetryFailedReply)
        case .failed where details?.failure == AskLogLine.FailureReason.serviceQuit.rawValue:
            .failed(
                "The model service quit while answering. Your question is kept.",
                recovery: canRetry || canRetryFailedReply ? .retry : nil)
        case .failed where details?.failure == AskLogLine.FailureReason.modelCheckFailed.rawValue:
            modelCheckFailure(
                modelID: reply?.modelID,
                recovery: canOpenModels ? .openModels : nil)
        case .failed where details?.failure == AskLogLine.FailureReason.modelCheckRunning.rawValue:
            stillChecking(modelID: reply?.modelID, recovery: canTryAgain ? .tryAgain : nil)
        case .failed where details?.failure == AskLogLine.FailureReason.notEnoughMemory.rawValue:
            memoryFailure(
                modelID: reply?.modelID, refusal: details?.memoryRefusal,
                recovery: canTryAgain ? smallerModel.map { .useSmaller(model: $0) } ?? .tryAgain : nil)
        case .failed: .failed("Ask couldn’t show this reply.")
        default: .working
        }
    }

    static func tooLongFailure(modelID: ModelSpec.ID?, canAttach: Bool, quickAsk: Bool) -> AskReplyResult {
        let name = ModelRegistry.languageModels.first { $0.id == modelID }?.displayName ?? "this model"
        let message = "This message is too long for \(name)."
        if canAttach { return .failed("\(message) Attach it as a file instead.", recovery: .attachAsFile) }
        if quickAsk { return .failed("\(message) Choose Open in Halo to edit it.") }
        return .failed("\(message) Try a shorter message.")
    }

    static func modelCheckFailure(modelID: ModelSpec.ID?, recovery: AskReplyRecovery?) -> AskReplyResult {
        let name = ModelRegistry.languageModels.first { $0.id == modelID }?.displayName ?? "The model"
        return .failed("\(name) didn't load because its file check failed.", recovery: recovery)
    }

    static func stillChecking(modelID: ModelSpec.ID?, recovery: AskReplyRecovery?) -> AskReplyResult {
        let name = ModelRegistry.languageModels.first { $0.id == modelID }?.displayName ?? "the model"
        return .failed("Halo is still checking \(name). Try again in a moment.", recovery: recovery)
    }

    static func memoryFailure(
        modelID: ModelSpec.ID?, refusal: AskMemoryRefusal?, recovery: AskReplyRecovery?
    ) -> AskReplyResult {
        let name = ModelRegistry.languageModels.first { $0.id == modelID }?.displayName ?? "this model"
        var message = "Not enough free memory for \(name) right now"
        if let refusal {
            let needed = LanguageModelsViewState.gigabytes(refusal.neededBytes)
            let free = LanguageModelsViewState.gigabytes(refusal.freeBytes)
            message += " (\(needed) needed, \(free) free)"
        }
        return .failed(message + ".", recovery: recovery)
    }

    /// A reply's text as reply-view blocks: completed blocks never change once emitted while the reply streams, and
    /// the open block hides an unclosed marker (D11, D18).
    static func replyBlocks(_ text: String, final: Bool, citations: AskCitations)
        -> (completed: [AskBlockInput], open: AskBlockInput?)
    {
        let blocks = AskMarkdown.blocks(text, final: final)
        return (
            blocks.completed.map { block($0, citations: citations) },
            blocks.open.map { block($0, citations: citations) }
        )
    }

    private static func block(_ value: AskMarkdown.Block, citations: AskCitations) -> AskBlockInput {
        func runs(_ text: String) -> [AskRunInput] {
            citations.runs(for: text).map {
                switch $0 {
                case .text(let text): .text(text)
                case .anchor(let number, _): .anchor(number)
                }
            }
        }
        switch value {
        case .paragraph(let text): return .paragraph(runs(text))
        case .bullet(let text): return .bullet(runs(text))
        case .numbered(let number, let text): return .numbered(number, runs(text))
        case .code(_, let text): return .code(text)
        }
    }

    private static func source(
        _ source: AskSourceRecord, number: Int, format: AskTimeFormat, now: Date
    ) -> AskSourceInput {
        let kind = ItemKind(rawValue: source.kind)
        let time =
            source.earlierVersionDate.map { "Earlier version, \(format.long($0))" }
            ?? source.itemDate.map { format.time($0, now: now) } ?? ""
        return AskSourceInput(
            id: number, sourceID: "\(source.number):\(source.itemID)",
            title: source.excerptRemoved ? "This source was deleted." : (source.title ?? kind?.title ?? "Source"),
            symbol: source.kind == "memory"
                ? LibrarySection.memory.systemImage : kind?.section.systemImage ?? "doc.text",
            time: time,
            excerpt: source.excerpt ?? "")
    }
}
