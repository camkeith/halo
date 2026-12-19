import HaloData
import HaloUI
import SwiftUI

struct VaultSourcesView: View {
    let coordinator: VaultImportCoordinator
    let pick: @MainActor () -> Void
    let appleNotesHelp: @MainActor () -> Void
    let verifyRecovery: @MainActor () async -> Bool
    let forget: @MainActor (String) -> Void
    var graphSources: VaultGraphSources? = nil

    @State private var trustsText = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.xl) {
                HStack {
                    Button("Import Markdown Notes…", action: pick)
                        .buttonStyle(.borderedProminent)
                        .disabled(isWorking)
                    Button("Bring in Apple Notes…", action: appleNotesHelp)
                        .disabled(isWorking)
                }
                if let graphSources {
                    VaultGraphSourcesView(sources: graphSources)
                    Divider()
                }
                job
                if coordinator.sourcesUnavailable {
                    Text("Halo couldn’t read your sources.")
                    Button("Try Again") { Task { await coordinator.refreshSources() } }
                } else if coordinator.sources.isEmpty, coordinator.phase == .idle {
                    Text("Import an Obsidian vault or a folder of Markdown files to get started.")
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                } else {
                    ForEach(coordinator.sources, id: \.sourceID) { source in
                        Divider()
                        HStack {
                            VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
                                Text(source.displayLabel)
                                    .haloTextStyle(HaloTokens.Typography.body)
                                Text(sourceStatus(source))
                                    .haloTextStyle(HaloTokens.Typography.caption)
                                    .foregroundStyle(HaloTokens.Color.ink2.color)
                            }
                            Spacer()
                            Button("Forget…", role: .destructive) { forget(source.sourceID) }
                                .accessibilityLabel("Forget \(source.displayLabel)")
                                .disabled(isWorking)
                        }
                    }
                }
            }
            .padding(HaloTokens.Spacing.xl2)
            .frame(maxWidth: 620, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
        .task { await coordinator.refreshSources() }
        .onChange(of: coordinator.phase, initial: true) { previous, next in
            if next == .scanning { trustsText = false }
            if next != .idle {
                AccessibilityNotification.Announcement(status).post()
            } else if previous == .scanning || previous == .review {
                AccessibilityNotification.Announcement("Import review cancelled.").post()
            }
        }
    }

    private var isWorking: Bool {
        coordinator.phase == .scanning || coordinator.phase == .importing
    }

    @ViewBuilder private var job: some View {
        switch coordinator.phase {
        case .idle:
            EmptyView()
        case .scanning:
            ProgressView(status)
            Button("Cancel") { coordinator.cancel() }
                .keyboardShortcut(.cancelAction)
        case .review:
            if let preview = coordinator.preview {
                VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
                    Text(status)
                        .haloTextStyle(HaloTokens.Typography.headline)
                        .accessibilityAddTraits(.isHeader)
                    Text("\(count(preview.notes, "note")), \(count(preview.attachments, "attachment"))")
                    if preview.opaqueAssets > 0 {
                        Text("\(count(preview.opaqueAssets, "Canvas or Base file")) will be kept for export.")
                    }
                    if preview.renamedNotes > 0 {
                        Text("\(count(preview.renamedNotes, "note")) will get a distinct title.")
                    }
                    if preview.oversizedFiles > 0 {
                        Text("\(count(preview.oversizedFiles, "file")) over the import size limit.")
                    }
                    if preview.unreadableFiles > 0 {
                        Text("\(count(preview.unreadableFiles, "unreadable Markdown file")).")
                    }
                    if preview.unavailableAttachments > 0 {
                        Text("\(count(preview.unavailableAttachments, "unavailable or unsupported attachment")).")
                    }
                    if preview.skipped > 0 { Text("Skipped \(count(preview.skipped, "file")) for other reasons.") }
                    if preview.unresolvedLinks > 0 {
                        Text("\(count(preview.unresolvedLinks, "unresolved link")).")
                    }
                    if preview.mayDuplicate {
                        Text("An earlier import was interrupted. A fresh import can create duplicate copies.")
                    }
                    Toggle("This is my own writing", isOn: $trustsText)
                        .disabled(preview.notes == 0)
                    Text(
                        "Trust applies to eligible note text in this review. Clippings and attachments stay third-party."
                    )
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                    .haloTextStyle(HaloTokens.Typography.caption)
                    HStack {
                        Button("Cancel") { coordinator.cancel() }
                            .keyboardShortcut(.cancelAction)
                        Button("Import") {
                            coordinator.start(trustingText: trustsText, verifyRecovery: verifyRecovery)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(preview.notes == 0 && preview.opaqueAssets == 0)
                    }
                }
            }
        case .importing:
            ProgressView(status)
            Button("Cancel") { coordinator.cancel() }
                .keyboardShortcut(.cancelAction)
        case .completed:
            Text(status)
            Button("Done") { coordinator.cancel() }
        case .interrupted:
            Text(status)
            HStack {
                Button("Retry") { coordinator.retry(verifyRecovery: verifyRecovery) }
                Button("Done") { coordinator.cancel() }
            }
        case .changed, .failed:
            Text(status)
        }
    }

    private var status: String {
        switch coordinator.phase {
        case .idle: ""
        case .scanning: "Reviewing the selected folder"
        case .review: "Review import"
        case .importing: "Importing. \(imported)"
        case .completed: "Import complete. \(imported)"
        case .interrupted: "Import stopped. \(imported)"
        case .changed: "The folder changed after review. Choose it again to review the current files. \(imported)"
        case .failed: "Halo couldn’t review this folder. Choose a local Markdown folder or Obsidian vault."
        }
    }

    private var imported: String {
        let progress = coordinator.progress
        return "\(count(progress.notes, "note")) and \(count(progress.opaqueAssets, "Canvas or Base file")) imported."
    }

    private func sourceStatus(_ source: VaultImportStatus) -> String {
        let status = source.complete ? "Imported" : "Interrupted"
        return "\(status) · \(count(source.noteCount, "note")) · \(count(source.assetCount, "Canvas or Base file"))"
    }

    private func count(_ value: Int, _ noun: String) -> String {
        "\(value) \(noun)\(value == 1 ? "" : "s")"
    }
}
