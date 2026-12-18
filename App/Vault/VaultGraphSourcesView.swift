import HaloCore
import HaloUI
import SwiftUI

@MainActor
struct VaultGraphSourcesView: View {
    let sources: VaultGraphSources
    @State private var selection: Set<CalendarGraphScope> = []
    @State private var forget: VaultGraphSources.Source?

    var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.lg) {
            row(.calendar)
            if sources.phases[.calendar] == .choosing {
                calendarSelection
            }
            row(.contacts)
        }
        .task { await sources.open() }
        .confirmationDialog(
            forget.map { "Forget \(name($0))?" } ?? "Forget this source?",
            isPresented: Binding(get: { forget != nil }, set: { if !$0 { forget = nil } }),
            titleVisibility: .visible
        ) {
            if let forget {
                Button("Forget", role: .destructive) { sources.forget(forget) }
            }
            Button("Keep", role: .cancel) {}
        } message: {
            Text("Halo removes the records it imported. The originals stay where they are.")
        }
    }

    private func row(_ source: VaultGraphSources.Source) -> some View {
        let label = name(source)
        let phase = sources.phases[source] ?? .available
        let connected = sources.connected(source)
        return VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
            HStack {
                Text(label)
                    .haloTextStyle(HaloTokens.Typography.body)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if sources.refreshing.contains(source) {
                    Button("Cancel Refresh") { sources.cancel(source) }
                        .accessibilityLabel("Cancel \(label) refresh")
                } else if phase == .working {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("Updating \(label)")
                } else if connected {
                    Button("Refresh") { sources.refresh(source) }
                        .accessibilityLabel("Refresh \(label)")
                    Button("Forget…", role: .destructive) { forget = source }
                        .accessibilityLabel("Forget \(label)")
                } else if phase != .choosing {
                    Button("Connect…") { sources.connect(source) }
                        .accessibilityLabel("Connect \(label)")
                }
            }
            Text(summary(source, phase: phase, connected: connected))
                .haloTextStyle(HaloTokens.Typography.caption)
                .foregroundStyle(HaloTokens.Color.ink2.color)
        }
    }

    private var calendarSelection: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
            if sources.choices.isEmpty {
                Text("No calendars are available.")
            } else {
                Text("Choose the calendars Halo can read.")
                ForEach(sources.choices, id: \.self) { calendar in
                    let scope = CalendarGraphScope(sourceID: calendar.sourceID, calendarID: calendar.id)
                    Toggle(
                        "\(calendar.title) · \(calendar.accountTitle)",
                        isOn: Binding(
                            get: { selection.contains(scope) },
                            set: { if $0 { selection.insert(scope) } else { selection.remove(scope) } }))
                }
            }
            HStack {
                Button("Cancel") { sources.cancel(.calendar) }
                Button("Use Selected Calendars") { sources.chooseCalendars(selection) }
                    .disabled(selection.isEmpty)
            }
        }
        .onAppear { selection.removeAll() }
    }

    private func name(_ source: VaultGraphSources.Source) -> String {
        source == .calendar ? "Calendar History" : "Contacts"
    }

    private func summary(_ source: VaultGraphSources.Source, phase: VaultGraphSources.Phase, connected: Bool) -> String
    {
        switch phase {
        case .working:
            sources.refreshing.contains(source) ? "Refreshing. This can wait while you dictate." : "Updating access…"
        case .recoveryRequired:
            "Verify your Vault recovery key to continue."
        case .denied:
            "Allow \(name(source)) access in System Settings to connect."
        case .changed:
            "Contact access changed. Refresh to import names from the contacts you now allow."
        case .failed:
            "Halo couldn’t update this source. Try again."
        case .available, .choosing:
            if source == .calendar {
                connected
                    ? "Connected. Refresh reads invitations in the 12-month window selected at connection."
                    : "Choose calendars and import invitations from the past 12 months."
            } else if connected {
                sources.limitedContacts
                    ? "Connected to selected contacts. Refresh imports their names."
                    : "Connected. Refresh imports contact names."
            } else {
                "Import names from the contacts you allow."
            }
        }
    }
}
