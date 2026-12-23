import HaloCore
import HaloUI
import SwiftUI

/// The event editor (add-calendar-editing D5): one write per Save. Return in a one-line field, Command-Return or Save
/// saves; Escape or Cancel discards.
struct CalendarEventEditorView: View {
    static let labelWidth: CGFloat = 68
    static let width: CGFloat = 320

    @Bindable var model: CalendarEventEditorModel
    let save: () -> Void
    let cancel: () -> Void
    let delete: (() -> Void)?
    let useNewer: () -> Void
    let keepMine: () -> Void
    @FocusState private var titleFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
            Text(model.heading)
                .haloTextStyle(HaloTokens.Typography.titlePane)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .accessibilityAddTraits(.isHeader)
            if model.isGone {
                Text("This event was deleted in another app.")
                    .haloTextStyle(HaloTokens.Typography.body)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("Close", action: cancel)
                        .keyboardShortcut(.cancelAction)
                        .buttonStyle(HaloButtonStyle(.primary))
                }
            } else {
                // Room for the focus ring, which the scroll view would clip.
                ScrollView { rows.padding(HaloTokens.Spacing.xs) }
                    .frame(maxHeight: 460)
                    .padding(-HaloTokens.Spacing.xs)
                footer
            }
        }
        .haloTextStyle(HaloTokens.Typography.callout)
        .foregroundStyle(HaloTokens.Color.ink.color)
        .frame(width: Self.width)
        .padding(HaloTokens.Spacing.xl2)
        .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
        .defaultFocus($titleFocused, true)
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
            TextField("New Event", text: $model.draft.title)
                .textFieldStyle(.roundedBorder)
                .focused($titleFocused)
                .accessibilityLabel("Title")
                .onSubmit {
                    if model.suggestion != nil { model.acceptSuggestion() } else { submit() }
                }
                .onKeyPress(.tab) {
                    guard model.suggestion != nil else { return .ignored }
                    model.acceptSuggestion()
                    return .handled
                }
            if let suggestion = model.suggestion {
                Button(model.suggestionText(suggestion)) { model.acceptSuggestion() }
                    .buttonStyle(HaloButtonStyle(.plain, size: .small))
                    .accessibilityHint("Uses this time and takes it out of the title")
            }
            row("") {
                // Halo's checkbox always draws its label.
                Toggle("All-day", isOn: Binding(get: { model.draft.isAllDay }, set: { model.setAllDay($0) }))
                    .toggleStyle(HaloCheckboxStyle())
            }
            row("Starts") {
                date("Starts", Binding(get: { model.draft.start }, set: { model.setStart($0) }))
            }
            row("Ends") {
                if model.draft.isAllDay {
                    date("Ends", Binding(get: { model.lastDay }, set: { model.lastDay = $0 }))
                } else {
                    date("Ends", Binding(get: { model.draft.end }, set: { model.setEnd($0) }))
                }
            }
            row("Repeat") {
                Picker("Repeat", selection: Binding(get: { model.repeatChoice }, set: { model.setRepeat($0) })) {
                    ForEach(model.repeatChoices, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden()
            }
            if model.repeatChoice != .never, model.repeatChoice != .custom { repeatEndRow }
            row("Calendar") {
                Picker("Calendar", selection: $model.draft.calendarID) {
                    ForEach(model.accounts, id: \.title) { account in
                        Section(account.title) {
                            ForEach(account.calendars) { Text(model.title(of: $0)).tag($0.id) }
                        }
                    }
                }
                .labelsHidden()
            }
            alertRows
            if !model.availabilities.isEmpty {
                row("Show as") {
                    Picker("Show as", selection: $model.draft.availability) {
                        ForEach(model.availabilities, id: \.self) { Text(Self.showAs($0)).tag($0) }
                    }
                    .labelsHidden()
                }
            }
            row("Location") {
                field("Location", Binding(get: { model.draft.location ?? "" }, set: { model.draft.location = $0 }))
            }
            row("URL") { field("URL", $model.urlText) }
            row("Notes") {
                if model.isLoadingDetail {
                    ProgressView().controlSize(.small).accessibilityLabel("Loading notes")
                } else {
                    TextEditor(text: Binding(get: { model.draft.notes ?? "" }, set: { model.draft.notes = $0 }))
                        .scrollContentBackground(.hidden)
                        .padding(HaloTokens.Spacing.xs)
                        .background(
                            HaloTokens.Color.surface.color, in: RoundedRectangle(cornerRadius: HaloTokens.Radius.md)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: HaloTokens.Radius.md)
                                .strokeBorder(HaloTokens.Color.border.color, lineWidth: 1)
                        )
                        .frame(height: 64)
                        .accessibilityLabel("Notes")
                }
            }
        }
    }

    @ViewBuilder private var repeatEndRow: some View {
        row("End Repeat") {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
                Picker("End Repeat", selection: endKind) {
                    Text("Never").tag(0)
                    Text("On Date").tag(1)
                    Text("After").tag(2)
                }
                .labelsHidden()
                switch model.repeatEnd {
                case .never:
                    EmptyView()
                case .onDate(let day):
                    date("Last day", Binding(get: { day }, set: { model.setRepeatEnd(.onDate($0)) }), dayOnly: true)
                case .afterCount(let count):
                    Stepper(
                        "\(count) times",
                        value: Binding(get: { count }, set: { model.setRepeatEnd(.afterCount($0)) }), in: 1...999)
                }
            }
        }
    }

    private var endKind: Binding<Int> {
        Binding(
            get: {
                switch model.repeatEnd {
                case .never: 0
                case .onDate: 1
                case .afterCount: 2
                }
            },
            set: { kind in
                switch kind {
                case 1:
                    let later = model.calendar.date(byAdding: .month, value: 1, to: model.draft.start)
                    model.setRepeatEnd(.onDate(later ?? model.draft.start))
                case 2: model.setRepeatEnd(.afterCount(10))
                default: model.setRepeatEnd(.never)
                }
            })
    }

    @ViewBuilder private var alertRows: some View {
        ForEach(Array(model.draft.alerts.enumerated()), id: \.offset) { index, alert in
            row(index == 0 ? "Alert" : "") {
                HStack(spacing: HaloTokens.Spacing.xs) {
                    alertValue(alert, at: index)
                    Button {
                        model.removeAlert(at: index)
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Remove Alert")
                }
            }
        }
        row(model.draft.alerts.isEmpty ? "Alert" : "") {
            Button(model.draft.alerts.isEmpty ? "None, add one" : "Add Alert") { model.addAlert() }
                .buttonStyle(HaloButtonStyle(.plain, size: .small))
                .disabled(model.isLoadingDetail)
        }
    }

    /// An alert Halo does not offer, made elsewhere, is shown and kept (D15).
    @ViewBuilder private func alertValue(_ alert: CalendarAlert, at index: Int) -> some View {
        switch alert {
        case .relative(let offset) where model.alertOffsets.contains(offset):
            Picker("Alert", selection: Binding(get: { offset }, set: { model.setAlert($0, at: index) })) {
                ForEach(model.alertOffsets, id: \.self) { Text(CalendarEventEditorModel.alertTitle($0)).tag($0) }
            }
            .labelsHidden()
        case .relative(let offset):
            Text(CalendarEventEditorModel.alertTitle(offset))
        case .absolute(let when):
            Text(
                when.formatted(
                    Date.FormatStyle(
                        date: .abbreviated, time: .shortened, calendar: model.calendar,
                        timeZone: model.calendar.timeZone)))
        case .unsupported:
            Text("Other alert")
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
            if let problem = model.problemText ?? model.refusal { notice(problem) }
            if model.conflict != nil {
                notice("This event changed in another app.")
                HStack(spacing: HaloTokens.Spacing.sm) {
                    Button("Use Newer Version", action: useNewer).buttonStyle(HaloButtonStyle(.secondary))
                    Button("Keep Mine", action: keepMine).buttonStyle(HaloButtonStyle(.secondary))
                }
            }
            Text(model.footer)
                .haloTextStyle(HaloTokens.Typography.caption)
                .foregroundStyle(HaloTokens.Color.ink2.color)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: HaloTokens.Spacing.sm) {
                if let delete {
                    Button("Delete", role: .destructive, action: delete)
                        .buttonStyle(HaloButtonStyle(.destructive))
                }
                Spacer()
                Button("Cancel", action: cancel)
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(HaloButtonStyle(.secondary))
                Button("Save", action: submit)
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(HaloButtonStyle(.primary))
                    .disabled(!model.canSave)
            }
        }
    }

    private func notice(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.xs) {
            StatusGlyph(.attention)
            Text(text)
        }
        .accessibilityElement(children: .combine)
    }

    private func submit() {
        if model.canSave { save() }
    }

    private func row(_ label: String, @ViewBuilder content: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.xs) {
            Text(label)
                .foregroundStyle(HaloTokens.Color.ink2.color)
                .frame(width: Self.labelWidth, alignment: .leading)
            content()
            Spacer(minLength: 0)
        }
    }

    private func field(_ label: String, _ text: Binding<String>) -> some View {
        TextField(label, text: text)
            .textFieldStyle(.roundedBorder)
            .accessibilityLabel(label)
            .onSubmit { submit() }
    }

    private func date(_ label: String, _ value: Binding<Date>, dayOnly: Bool = false) -> some View {
        let calendar = model.calendar
        let system = DatePickerContext.system
        return DateField(
            label, selection: value, mode: dayOnly || model.draft.isAllDay ? .date : .dateAndTime,
            registersUndo: false,
            context: DatePickerContext(
                now: system.now, calendar: { calendar }, increaseContrast: system.increaseContrast,
                reduceMotion: system.reduceMotion))
    }

    static func showAs(_ availability: CalendarAvailability) -> String {
        switch availability {
        case .busy, .notSupported: "Busy"
        case .free: "Free"
        case .tentative: "Tentative"
        case .unavailable: "Out of Office"
        }
    }
}
