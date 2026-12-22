import AppKit
import HaloCore
import SwiftUI

/// The Speakers sheet's contents (add-meeting-speakers task 1.11): a row per speaker the transcript shows by name, or
/// what stands between the meeting and its speakers.
public struct MeetingSpeakersSheetState: Equatable, Sendable {
    /// One person from People, as the sheet needs them (slice 2). The name is the owner's own text, never logged.
    public struct Person: Equatable, Sendable, Identifiable {
        public var id: String
        public var name: String
        /// What sets this person apart from another with the same name ("Works at Northwind").
        public var hint: String?

        public init(id: String, name: String, hint: String? = nil) {
            self.id = id
            self.name = name
            self.hint = hint
        }
    }

    /// Another speaker a row can point at: a target for "Same Person As", or one already joined into this row.
    public struct Other: Equatable, Sendable, Identifiable {
        public var id: String
        /// "Jon" or "Speaker 2".
        public var label: String
        public var timeSpoken: String

        public init(id: String, label: String, timeSpoken: String = "") {
            self.id = id
            self.label = label
            self.timeSpoken = timeSpoken
        }
    }

    public struct Row: Equatable, Sendable, Identifiable {
        public var id: String
        /// "Speaker 2": the field's placeholder.
        public var placeholder: String
        /// The stored name; empty for none.
        public var name: String
        /// False for a linked person or the owner, who are named elsewhere.
        public var isEditable: Bool
        /// "4 minutes".
        public var timeSpoken: String
        /// The speaker's longest line: Play starts there.
        public var longestLineID: String?
        /// The person this speaker was linked to in People (slice 2).
        public var person: Person?
        /// Marked as the owner: its lines read "Me".
        public var isMe: Bool
        /// The meeting is in person, so the person menu starts with Me (D5).
        public var offersMe: Bool
        /// The other speakers of this track, for "Same Person As".
        public var joins: [Other]
        /// The speakers joined into this one; each shows under it with Separate.
        public var joined: [Other]

        public init(
            id: String, placeholder: String, name: String, isEditable: Bool = true, timeSpoken: String,
            longestLineID: String?, person: Person? = nil, isMe: Bool = false, offersMe: Bool = false,
            joins: [Other] = [], joined: [Other] = []
        ) {
            self.id = id
            self.placeholder = placeholder
            self.name = name
            self.isEditable = isEditable
            self.timeSpoken = timeSpoken
            self.longestLineID = longestLineID
            self.person = person
            self.isMe = isMe
            self.offersMe = offersMe
            self.joins = joins
            self.joined = joined
        }

        var shownName: String { name.isEmpty ? placeholder : name }
        /// "Speaker 2, 4 minutes".
        public var accessibilityLabel: String { "\(shownName), \(timeSpoken)" }
        /// "Play Speaker 2", the name isolated so a mixed-direction name keeps "Play" before it (the help tag).
        public var playLabel: String { "Play \(MeetingSpeakerNames.isolated(shownName))" }
        /// "Play Speaker 2" for VoiceOver, without the isolates.
        public var playAccessibilityLabel: String { "Play \(shownName)" }
        /// "Open Jon": the person's page (task 2.4). Nil without a link.
        public var openPersonLabel: String? { person.map { "Open \(MeetingSpeakerNames.isolated($0.name))" } }
        /// "Open Jon" for VoiceOver, without the isolates.
        public var openPersonAccessibilityLabel: String? { person.map { "Open \($0.name)" } }
    }

    public enum Content: Equatable, Sendable {
        case speakers([Row])
        /// The speaker model is not on this Mac.
        case needsModel(downloading: Bool)
        /// The model is here and the audio kept, and this meeting's people were never told apart.
        case tellApart
        case audioDeleted
        /// No speakers, and the track a final pass would tell apart (yours in person, the call's otherwise) has no
        /// audio, so neither a download nor Tell Speakers Apart could find any: the sheet is not offered.
        case unavailable
    }

    public var content: Content
    /// False once the meeting's audio is gone: Play is off.
    public var audioKept: Bool

    public init(content: Content, audioKept: Bool) {
        self.content = content
        self.audioKept = audioKept
    }

    public static let title = "Speakers"
    public static let menuTitle = "Speakers\u{2026}"
    public static let save = "Save"
    public static let modelSentence =
        "Halo can tell the people in a meeting apart by their voices. It compares them on this Mac and keeps nothing "
        + "it compared."
    public static let download = "Download (22 MB)"
    public static let downloading = "Downloading the speaker model"
    public static let downloadCaption = "Downloads from huggingface.co"
    public static let tellApartSentence = "Tell the people in this meeting first."
    public static let tellApart = "Tell Speakers Apart"
    public static let audioDeletedSentence = "The audio of this meeting was deleted."
    public static let undoName = "Name Speakers"
    /// A correction the store refused: another window or a Redo changed the speakers meanwhile.
    public static let refusal = "Halo couldn\u{2019}t change this speaker. Try again."
    public static let samePersonAs = "Same Person As"
    public static let separate = "Separate"

    public static func make(_ input: MeetingViewInput) -> MeetingSpeakersSheetState {
        var tracks: [MeetingTrack] = [.others]
        if input.inPerson { tracks.insert(.me, at: 0) }
        let listed = tracks.flatMap { MeetingSpeakerNames.listed(input.speakers, track: $0) }
        if !listed.isEmpty {
            return MeetingSpeakersSheetState(
                content: .speakers(rows(listed, input: input)), audioKept: input.audioKept)
        }
        let content: Content =
            if !input.audioKept {
                .audioDeleted
            } else if !input.separableAudio {
                .unavailable
            } else {
                switch input.speakerModel {
                case .downloaded: .tellApart
                case .downloading: .needsModel(downloading: true)
                case .notDownloaded: .needsModel(downloading: false)
                }
            }
        return MeetingSpeakersSheetState(content: content, audioKept: input.audioKept)
    }

    private static func rows(
        _ listed: [MeetingSpeakerNames.Speaker], input: MeetingViewInput
    ) -> [Row] {
        var spoken: [String: Int] = [:]
        /// Time before joins, for the rows a join put under another.
        var own: [String: Int] = [:]
        var longest: [String: (id: String, milliseconds: Int)] = [:]
        for segment in input.shownSegments where segment.isFinal {
            guard let id = segment.speakerID, let speaker = MeetingSpeakerNames.resolve(id, in: input.speakers)
            else { continue }
            let length = max(0, segment.endMilliseconds - segment.startMilliseconds)
            spoken[speaker.id, default: 0] += length
            own[id, default: 0] += length
            if length > longest[speaker.id]?.milliseconds ?? -1 { longest[speaker.id] = (segment.id, length) }
        }
        return listed.map { speaker in
            let isEditable = speaker.personName == nil && !speaker.isOwner
            return Row(
                id: speaker.id, placeholder: MeetingSpeakerNames.numbered(speaker.ordinal),
                name: isEditable ? speaker.name ?? "" : MeetingSpeakerNames.name(of: speaker) ?? "",
                isEditable: isEditable, timeSpoken: timeSpoken(spoken[speaker.id] ?? 0),
                longestLineID: longest[speaker.id]?.id,
                person: speaker.personID.flatMap { id in speaker.personName.map { Person(id: id, name: $0) } },
                isMe: speaker.isOwner, offersMe: input.inPerson && speaker.track == .me,
                joins: listed.filter { $0.track == speaker.track && $0.id != speaker.id }
                    .map { Other(id: $0.id, label: label($0)) },
                joined: MeetingSpeakerNames.joined(into: speaker.id, in: input.speakers)
                    .map { Other(id: $0.id, label: label($0), timeSpoken: timeSpoken(own[$0.id] ?? 0)) })
        }
    }

    /// "Jon", "Me" or "Speaker 2".
    static func label(_ speaker: MeetingSpeakerNames.Speaker) -> String {
        MeetingSpeakerNames.name(of: speaker) ?? MeetingSpeakerNames.numbered(speaker.ordinal)
    }

    /// "Same Person As" from a row. The speaker with a name keeps its row and the other goes under it, so choosing
    /// Speaker 1 on Jon's row never takes the name off Jon's lines; between two names the chosen one shows.
    func join(_ row: Row, with other: Other) -> MeetingSpeakerCorrection {
        guard case .speakers(let rows) = content, !row.name.isEmpty,
            rows.first(where: { $0.id == other.id })?.name.isEmpty == true
        else { return .join(speaker: row.id, into: other.id) }
        return .join(speaker: other.id, into: row.id)
    }

    /// The texts in the fields once a correction changed the rows. A field follows its speaker when it held the old
    /// name, and when it could not be typed in before or cannot now; a name typed and not saved yet stays.
    static func fields(_ fields: [String: String], from old: Content, to new: Content) -> [String: String] {
        guard case .speakers(let rows) = new else { return fields }
        var before: [String: Row] = [:]
        if case .speakers(let rows) = old { for row in rows { before[row.id] = row } }
        var result = fields
        for row in rows {
            guard let was = before[row.id], was.isEditable, row.isEditable, let field = fields[row.id],
                field != was.name
            else {
                result[row.id] = row.name
                continue
            }
        }
        return result
    }

    /// What a correction did, for VoiceOver: the rows change under its cursor.
    func announcement(_ correction: MeetingSpeakerCorrection) -> String {
        guard case .speakers(let rows) = content else { return "" }
        func label(_ id: String) -> String {
            (rows.map { ($0.id, $0.shownName) } + rows.flatMap(\.joined).map { ($0.id, $0.label) })
                .first { $0.0 == id }?.1 ?? ""
        }
        return switch correction {
        case .link(let speaker, _), .add(let speaker, _): "\(label(speaker)) linked"
        case .unlink(let speaker): "\(label(speaker)) unlinked"
        case .isMe(let speaker, let isMe): isMe ? "\(label(speaker)) is you" : "\(label(speaker)) is not you"
        case .join(let speaker, let into): "\(label(speaker)) is the same person as \(label(into))"
        case .separate(let speaker): "\(label(speaker)) separated"
        case .move: ""
        }
    }

    /// "Less than a minute", "1 minute", "4 minutes", "1 hour 5 minutes".
    public static func timeSpoken(_ milliseconds: Int) -> String {
        let minutes = Int((Double(max(0, milliseconds)) / 60_000).rounded())
        if minutes < 1 { return "Less than a minute" }
        func count(_ value: Int, _ unit: String) -> String { "\(value) \(unit)\(value == 1 ? "" : "s")" }
        if minutes < 60 { return count(minutes, "minute") }
        let rest = minutes % 60
        return rest == 0 ? count(minutes / 60, "hour") : "\(count(minutes / 60, "hour")) \(count(rest, "minute"))"
    }

    /// The name a field stores, by `MeetingSpeakerNames.storedName`: nil for an empty or invisible field and for "Me",
    /// "Others" and "Speaker 2", which the transcript and the summary give their own meaning.
    public static func storedName(_ text: String) -> String? { MeetingSpeakerNames.storedName(text) }

    /// Why a field's text cannot be a name, shown under the field while the sheet stays open; nil for a name or an
    /// empty field.
    public static func problem(_ text: String) -> String? {
        switch MeetingSpeakerNames.typedName(text) {
        case .none, .name: nil
        case .invisible: invisibleProblem
        case .label(let label):
            // Isolated, so a kept direction mark in the typed text cannot turn the sentence around. A name with a
            // right-to-left number is refused as "Speaker" with numbers, also where it draws as typed ("٢ Speaker"),
            // so its reason does not call it a label.
            MeetingSpeakerNames.holdsRightToLeftNumber(label)
                ? "\u{201C}\(MeetingSpeakerNames.isolated(label))\u{201D} mixes \u{201C}Speaker\u{201D} with numbers, "
                    + "which the transcript keeps for its own labels. Type another name."
                : "\u{201C}\(MeetingSpeakerNames.isolated(label))\u{201D} is one of the transcript\u{2019}s own labels. "
                    + "Type another name."
        }
    }

    public static let invisibleProblem = "Nothing in this name shows on screen. Type another name."

    /// The reasons the editable fields cannot be saved, by speaker id; empty when Save can store every field.
    public func problems(_ fields: [String: String]) -> [String: String] {
        guard case .speakers(let rows) = content else { return [:] }
        var result: [String: String] = [:]
        for row in rows where row.isEditable {
            if let field = fields[row.id], let problem = Self.problem(field) { result[row.id] = problem }
        }
        return result
    }

    /// The names that changed, by speaker id; nil clears a name. Rows that cannot be edited are left out.
    public func changes(_ fields: [String: String]) -> [String: String?] {
        guard case .speakers(let rows) = content else { return [:] }
        var result: [String: String?] = [:]
        for row in rows where row.isEditable {
            guard let field = fields[row.id] else { continue }
            let new = Self.storedName(field)
            if new != (row.name.isEmpty ? nil : row.name) { result[row.id] = new }
        }
        return result
    }
}

/// The Speakers sheet: Play, time spoken and a name per speaker, with Cancel and Save; or the model offer, Tell
/// Speakers Apart, or the deleted audio.
public struct MeetingSpeakersSheet: View {
    private typealias S = MeetingSpeakersSheetState

    private let state: MeetingSpeakersSheetState
    private let replay: MeetingReplayReader?
    private let download: @MainActor () -> Void
    private let tellApart: @MainActor () -> Void
    /// The changed names on Save, nil on Cancel.
    private let finish: @MainActor ([String: String?]?) -> Void
    private let focus: String?
    /// Nil where the speakers can only be named.
    private let corrections: MeetingSpeakerActions?
    @State private var fields: [String: String]
    /// The reason each refused field was not saved, until its text changes.
    @State private var problems: [String: String] = [:]
    /// The row whose person menu is open.
    @State private var choosing: String?
    /// A correction holds at once, with its own Undo, so the button that leaves the sheet no longer reads "Cancel".
    @State private var hasCorrected = false
    @State private var refused = false
    @FocusState private var focused: String?
    @Environment(\.colorSchemeContrast) private var contrast

    /// `typed` puts that text in the focused row's field as if Save had refused it (snapshot fixtures).
    public init(
        state: MeetingSpeakersSheetState, focus: String? = nil, typed: String? = nil,
        replay: MeetingReplayReader? = nil, corrections: MeetingSpeakerActions? = nil,
        download: @escaping @MainActor () -> Void = {}, tellApart: @escaping @MainActor () -> Void = {},
        finish: @escaping @MainActor ([String: String?]?) -> Void
    ) {
        self.state = state
        self.corrections = corrections
        self.focus = focus
        self.replay = replay
        self.download = download
        self.tellApart = tellApart
        self.finish = finish
        var fields: [String: String] = [:]
        if case .speakers(let rows) = state.content { for row in rows { fields[row.id] = row.name } }
        var problems: [String: String] = [:]
        if let focus, let typed, fields[focus] != nil {
            fields[focus] = typed
            problems = state.problems([focus: typed])
        }
        _fields = State(initialValue: fields)
        _problems = State(initialValue: problems)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
            Text(S.title)
                .haloTextStyle(HaloTokens.Typography.titlePane)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .accessibilityAddTraits(.isHeader)
            content
        }
        .frame(width: corrections == nil ? 380 : 460)
        .padding(HaloTokens.Spacing.xl2)
        // The fill and the edge are the sheet window's own, edge to edge, even while its size catches up.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(HaloTokens.Color.surface.color, ignoresSafeAreaEdges: .all)
        .overlay { edge }
        // The sheet opens at its own size and grows when Save adds reason lines, so none is clipped.
        .presentationSizing(.fitted)
        .background(SheetWindowGrowth(reasons: problems, content: state.content, refused: refused))
        .onChange(of: state.content) { old, new in follow(old, new) }
        .onAppear {
            // A fixture's refused field reads as it does after Save: the reason shown, focused and announced.
            if problems.isEmpty { focused = focus ?? firstEditable } else { refuse(problems) }
        }
    }

    /// DESIGN.md `sheet`: a raised `surface` fill and a 1pt hairline inside the sheet's own edge (`border` under
    /// Increase Contrast), so the sheet does not read as text over a page of the same ground. The stroke is 2pt on the
    /// window's concentric edge, and the window clips its outer half.
    private var edge: some View {
        ConcentricRectangle()
            .stroke(Self.edgeColor(contrast).color, lineWidth: 2)
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    static func edgeColor(_ contrast: ColorSchemeContrast) -> ColorToken {
        contrast == .increased ? HaloTokens.Color.border : HaloTokens.Color.rule
    }

    private var firstEditable: String? {
        guard case .speakers(let rows) = state.content else { return nil }
        return rows.first(where: \.isEditable)?.id
    }

    @ViewBuilder private var content: some View {
        switch state.content {
        case .speakers(let rows):
            // The rows at their own height; on a screen too short for them (`SheetWindowGrowth` stops at its bottom),
            // they scroll and the buttons stay in view.
            ViewThatFits(in: .vertical) {
                speakerRows(rows)
                ScrollView(.vertical) { speakerRows(rows) }
            }
            if !state.audioKept { sentence(S.audioDeletedSentence) }
            if refused {
                Text(S.refusal)
                    .haloTextStyle(HaloTokens.Typography.caption)
                    .foregroundStyle(HaloTokens.Color.warning.color)
            }
            buttons {
                Button(S.save) { save() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(HaloButtonStyle(.primary, size: .regular))
            }
        case .needsModel(let downloading):
            sentence(S.modelSentence)
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.xxs) {
                if downloading {
                    Text(S.downloading)
                        .haloTextStyle(HaloTokens.Typography.callout)
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                } else {
                    Button(S.download) { download() }
                        .buttonStyle(HaloButtonStyle(.secondary, size: .regular))
                }
                Text(S.downloadCaption)
                    .haloTextStyle(HaloTokens.Typography.caption)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
            }
            buttons {}
        case .tellApart:
            sentence(S.tellApartSentence)
            buttons {
                Button(S.tellApart) {
                    finish(nil)
                    tellApart()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(HaloButtonStyle(.primary, size: .regular))
            }
        case .audioDeleted:
            sentence(S.audioDeletedSentence)
            buttons {}
        case .unavailable:
            // Never opened: `speakersShown` is false for this state.
            buttons {}
        }
    }

    private func speakerRows(_ rows: [S.Row]) -> some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
            ForEach(rows) { row in speakerRow(row) }
        }
    }

    private func speakerRow(_ row: S.Row) -> some View {
        let canPlay = state.audioKept && row.longestLineID.map { replay?.line($0) != nil } == true
        return VStack(alignment: .trailing, spacing: HaloTokens.Spacing.xxs) {
            fieldRow(row, canPlay: canPlay)
            if let problem = problems[row.id] {
                Text(problem)
                    .haloTextStyle(HaloTokens.Typography.caption)
                    .foregroundStyle(HaloTokens.Color.warning.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityHidden(true)
            }
        }
    }

    private func fieldRow(_ row: S.Row, canPlay: Bool) -> some View {
        HStack(alignment: .top, spacing: HaloTokens.Spacing.sm) {
            Button {
                if let line = row.longestLineID { replay?.play(line, nil, true) }
            } label: {
                Image(systemName: "play.fill")
            }
            .buttonStyle(HaloButtonStyle(.secondary, size: .small))
            .disabled(!canPlay)
            .accessibilityLabel(row.playAccessibilityLabel)
            .help(row.playLabel)
            Text(row.timeSpoken)
                .haloTextStyle(HaloTokens.Typography.caption)
                .foregroundStyle(HaloTokens.Color.ink2.color)
                .frame(width: 110, height: 22, alignment: .leading)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
                HStack(spacing: HaloTokens.Spacing.sm) {
                    TextField(row.placeholder, text: binding(row.id))
                        .textFieldStyle(.roundedBorder)
                        .focused($focused, equals: row.id)
                        .disabled(!row.isEditable)
                        .onSubmit { save() }
                        .accessibilityLabel(row.accessibilityLabel)
                        .accessibilityHint(problems[row.id].map(MeetingSpeakerNames.withoutIsolates) ?? "")
                    if let corrections {
                        personButton(row, corrections)
                        joinMenu(row)
                    }
                }
                if corrections != nil { details(row) }
            }
        }
    }

    /// The person menu of a row: who this is in People, or Me in the room.
    private func personButton(_ row: S.Row, _ corrections: MeetingSpeakerActions) -> some View {
        Button {
            choosing = row.id
        } label: {
            Image(systemName: row.person == nil && !row.isMe ? "person.crop.circle" : "person.crop.circle.fill")
        }
        .buttonStyle(HaloButtonStyle(.secondary, size: .small))
        .accessibilityLabel("Person for \(row.placeholder)")
        .accessibilityValue(row.person?.name ?? (row.isMe ? MeetingSpeakerNames.me : "None"))
        .help(row.person.map { "Linked to \(MeetingSpeakerNames.isolated($0.name))" } ?? "Choose who this is")
        .popover(
            isPresented: Binding(get: { choosing == row.id }, set: { if !$0, choosing == row.id { choosing = nil } }),
            arrowEdge: .bottom
        ) {
            MeetingPersonPicker(
                row: row, typed: row.isEditable ? fields[row.id] ?? "" : "", people: corrections.people
            ) { choice in
                guard let correction = choice.correction(for: row) else {
                    choosing = nil
                    return true
                }
                guard await corrections.correct(correction) else { return false }
                made(correction)
                choosing = nil
                return true
            }
        }
    }

    /// "Same Person As" with the other speakers of the track.
    private func joinMenu(_ row: S.Row) -> some View {
        Menu {
            ForEach(row.joins) { other in
                Button(MeetingSpeakerNames.isolated(other.label)) { correct(state.join(row, with: other)) }
            }
        } label: {
            Image(systemName: "arrow.triangle.merge")
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(HaloButtonStyle(.secondary, size: .small))
        .fixedSize()
        .disabled(row.joins.isEmpty)
        .accessibilityLabel("\(S.samePersonAs), \(row.shownName)")
        .help(S.samePersonAs)
    }

    /// Under the field: the linked person's page, and each speaker joined into this one with its way out.
    @ViewBuilder private func details(_ row: S.Row) -> some View {
        if let person = row.person, let open = corrections?.openPerson, let title = row.openPersonLabel {
            Button(title) { leave { open(person.id) } }
                .buttonStyle(HaloButtonStyle(.plain, size: .small))
                .accessibilityLabel(row.openPersonAccessibilityLabel ?? title)
                .padding(.leading, -HaloTokens.Spacing.sm)
        }
        ForEach(row.joined) { other in
            HStack(spacing: HaloTokens.Spacing.sm) {
                Text("\(MeetingSpeakerNames.isolated(other.label)) \u{00B7} \(other.timeSpoken)")
                    .haloTextStyle(HaloTokens.Typography.caption)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                    .lineLimit(1)
                    .accessibilityLabel("\(other.label), \(other.timeSpoken), joined with \(row.shownName)")
                Spacer(minLength: 0)
                Button(S.separate) { correct(.separate(speaker: other.id)) }
                    .buttonStyle(HaloButtonStyle(.plain, size: .small))
                    .accessibilityLabel("\(S.separate) \(other.label)")
            }
        }
    }

    private func correct(_ correction: MeetingSpeakerCorrection) {
        guard let corrections else { return }
        Task {
            if await corrections.correct(correction) {
                made(correction)
            } else {
                refused = true
                AccessibilityNotification.Announcement(S.refusal).post()
            }
        }
    }

    private func made(_ correction: MeetingSpeakerCorrection) {
        hasCorrected = true
        refused = false
        AccessibilityNotification.Announcement(state.announcement(correction)).post()
    }

    private func follow(_ old: S.Content, _ new: S.Content) {
        fields = S.fields(fields, from: old, to: new)
        guard case .speakers(let rows) = new else { return }
        problems = problems.filter { id, _ in rows.contains { $0.id == id && $0.isEditable } }
    }

    /// Leaves the sheet for the person's page with the typed names saved, or stays with the reason under one that
    /// cannot be.
    private func leave(_ then: () -> Void) {
        let found = state.problems(fields)
        guard found.isEmpty else { return refuse(found) }
        finish(state.changes(fields))
        then()
    }

    private func binding(_ id: String) -> Binding<String> {
        Binding(
            get: { fields[id] ?? "" },
            set: { text in
                // A field that takes the focus can write its text back unchanged; only an edit clears the reason.
                guard text != fields[id] else { return }
                fields[id] = text
                problems[id] = nil
            })
    }

    private func sentence(_ text: String) -> some View {
        Text(text)
            .haloTextStyle(HaloTokens.Typography.body)
            .foregroundStyle(HaloTokens.Color.ink.color)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func buttons(@ViewBuilder _ trailing: () -> some View) -> some View {
        HStack(spacing: HaloTokens.Spacing.sm) {
            Spacer()
            Button(hasCorrected ? "Close" : "Cancel", role: .cancel) { finish(nil) }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(HaloButtonStyle(.secondary, size: .regular))
            trailing()
        }
    }

    /// Saves the names, or keeps the sheet open with the reason under each field that cannot be a name.
    private func save() {
        let found = state.problems(fields)
        guard found.isEmpty else { return refuse(found) }
        finish(state.changes(fields))
    }

    /// Shows each reason under its field, focuses the first and announces it.
    private func refuse(_ found: [String: String]) {
        problems = found
        if case .speakers(let rows) = state.content, let first = rows.first(where: { found[$0.id] != nil }) {
            focused = first.id
            AccessibilityNotification.Announcement(MeetingSpeakerNames.withoutIsolates(found[first.id] ?? "")).post()
        }
    }
}

/// Fits the sheet's window to its content's height. A presented sheet keeps the size it opened at: when Save adds
/// reason lines, SwiftUI raises only the window's minimum, and AppKit does not apply it, so the last reasons or the
/// buttons were cut off (round 4, checked in Halo by AppTests' `MeetingSpeakersSheetPresentationTests`); and a sheet
/// could open taller than its content. The window grows no lower than the bottom of its screen, where the rows
/// scroll; any room left over while its size catches up is the sheet's own fill.
struct SheetWindowGrowth: NSViewRepresentable {
    let reasons: [String: String]
    /// A correction adds and removes rows and the lines under them.
    var content: MeetingSpeakersSheetState.Content?
    var refused = false

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        // After this update, once the content has laid out with the new reasons.
        Task { @MainActor [weak view] in
            // Only a presented sheet: a window that hosts the sheet's view otherwise keeps its own size.
            guard let window = view?.window, window.sheetParent != nil, let content = window.contentView else { return }
            let room = window.contentLayoutRect.size
            let height = Self.height(
                needed: content.fittingSize.height, chrome: window.frame.height - room.height,
                top: window.frame.maxY, screenBottom: window.screen?.visibleFrame.minY)
            guard abs(height - room.height) > 0.5 else { return }
            window.setContentSize(NSSize(width: room.width, height: height))
        }
    }

    /// The content height for a sheet window whose top edge stays at `top`: what the content needs, but no lower
    /// than the screen's bottom.
    static func height(needed: CGFloat, chrome: CGFloat, top: CGFloat, screenBottom: CGFloat?) -> CGFloat {
        guard let screenBottom else { return needed }
        return max(0, min(needed, top - screenBottom - chrome))
    }
}
