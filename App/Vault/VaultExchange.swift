import CoreGraphics
import Foundation
import HaloCore
import HaloData
import IOKit.ps

nonisolated enum VaultExportSelection: Equatable, Sendable {
    case obsidian(includeHistory: Bool)
    case everything

    var folderName: String {
        switch self {
        case .obsidian: "Halo Notes"
        case .everything: "Halo Export"
        }
    }

    var kind: VaultExportKind {
        switch self {
        case .obsidian: .markdown
        case .everything: .jsonl
        }
    }

    var includesHistory: Bool { self == .obsidian(includeHistory: true) }
}

nonisolated enum VaultExchange {
    typealias Wait = @Sendable () async throws -> Void

    static func export(
        _ selection: VaultExportSelection, from store: LocalStore, into picked: URL,
        protecting: [URL], at time: Date, now: @escaping @Sendable () -> Date = { Date() },
        admitExchange: @escaping @Sendable () -> ContinuousClock.Instant? = { .now },
        reportLinksLeft: @escaping @Sendable (Int) -> Void = { _ in },
        waitForWork: @escaping Wait, waitForHistory: @escaping Wait
    ) async throws -> URL {
        try await VaultWorkTrace.$exportAdmission.withValue(admitExchange) {
            try await runExport(
                selection, from: store, into: picked, protecting: protecting, at: time, now: now,
                admitExchange: admitExchange, reportLinksLeft: reportLinksLeft, waitForWork: waitForWork,
                waitForHistory: waitForHistory)
        }
    }

    private static func runExport(
        _ selection: VaultExportSelection, from store: LocalStore, into picked: URL,
        protecting: [URL], at time: Date, now: @escaping @Sendable () -> Date,
        admitExchange: @escaping @Sendable () -> ContinuousClock.Instant?,
        reportLinksLeft: @escaping @Sendable (Int) -> Void, waitForWork: @escaping Wait,
        waitForHistory: @escaping Wait
    ) async throws -> URL {
        try await waitForWork()
        let root = try VaultRoot(picked: picked, protecting: protecting)
        let target = try VaultPublication(
            store: store, root: root, visible: selection.folderName, kind: selection.kind)
        try await target.recover(waitForWork: waitForWork)
        if selection == .everything { try await store.prepareVaultDictationExport() }
        let generation = try await store.vaultExportGeneration()
        let expiresAt = selection == .everything ? try await store.vaultDictationExportExpiry(at: time) : nil
        let staging = try root.makeStaging()
        do {
            switch selection {
            case .obsidian(let includeHistory):
                let snapshot = try await VaultObsidianExport.writeCurrent(
                    from: store, into: staging.root, includeHistory: includeHistory, waitForWork: waitForWork)
                reportLinksLeft(snapshot.linksLeftAsWritten)
                if includeHistory {
                    try await VaultRetainedHistoryExport.write(
                        from: store, snapshot: snapshot, into: staging.root, at: time,
                        admitPackWork: admitExchange, waitForWork: waitForHistory)
                }
            case .everything:
                try await writeJSONL(from: store, into: staging.root, at: time, waitForWork: waitForWork)
            }
        } catch {
            let failure = error
            try await Task(priority: .utility) {
                try await target.discard(stage: staging, waitForWork: waitForWork)
            }.value
            throw failure
        }
        try await target.publish(
            stage: staging, generation: generation, expiresAt: expiresAt, now: now,
            admitExchange: admitExchange, waitForWork: waitForWork)
        return picked.appending(path: selection.folderName, directoryHint: .isDirectory)
    }

    private static func writeJSONL(
        from store: LocalStore, into staging: VaultRoot, at time: Date, waitForWork: @escaping Wait
    ) async throws {
        var tables = [
            try await VaultJSONLWriter.writeDictations(
                from: store, at: time, into: staging, waitForWork: waitForWork)
        ]
        tables += try await VaultJSONLWriter.writeNotes(
            from: store, into: staging, waitForWork: waitForWork)
        tables += try await VaultJSONLWriter.writeSources(
            from: store, into: staging, waitForWork: waitForWork)
        tables += try await VaultJSONLWriter.writeNoteRelationships(
            from: store, into: staging, waitForWork: waitForWork)
        tables += try await VaultJSONLWriter.writeOrganization(
            from: store, into: staging, waitForWork: waitForWork)
        tables += try await VaultJSONLWriter.writePersonalization(
            from: store, into: staging, waitForWork: waitForWork)
        try await waitForWork()
        try VaultJSONLWriter.writeManifest(for: tables, in: staging)
    }

    static func historyPowerAndIdleReady() -> Bool { isOnACPower() && isIdle() }

    /// The one wait before history packing (D9: AC and idle only, never during capture), shared by the export
    /// panel and the Debug G0 load so the measured admission is the shipping one, and `acIdleChecks` counts the
    /// check that actually let the work through (task 6.3).
    static func waitForHistoryReady(
        waitForWork: Wait, meetingIsRecording: @Sendable () async -> Bool,
        ready: @Sendable () -> Bool = { historyPowerAndIdleReady() },
        sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async throws {
        while true {
            try await waitForWork()
            let recording = await meetingIsRecording()
            if !recording, ready() {
                VaultWorkTrace.count(.acIdleChecks)
                return
            }
            try await sleep(.milliseconds(500))
        }
    }

    static func isOnACPower() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
            let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue()
        else { return false }
        return (source as String) == kIOPMACPowerKey
    }

    static func isIdle() -> Bool {
        guard let anyInput = CGEventType(rawValue: UInt32.max) else { return false }
        return CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: anyInput) >= 10
    }
}
