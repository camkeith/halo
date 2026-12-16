import SwiftUI

/// A note's title above its text (design D5, D20): Archivo 28 in the content, never in the
/// window title, leading-aligned with the text in the 680 pt measure.
public struct NoteTitleField: View {
    public static let label = "Title"
    public static let placeholder = "Untitled"

    @Binding var title: String
    let isEditable: Bool
    let submit: @MainActor () -> Void

    public init(title: Binding<String>, isEditable: Bool = true, submit: @escaping @MainActor () -> Void = {}) {
        _title = title
        self.isEditable = isEditable
        self.submit = submit
    }

    public var body: some View {
        TextField(Self.placeholder, text: $title)
            .textFieldStyle(.plain)
            .haloTextStyle(HaloTokens.Typography.titleMeeting)
            .foregroundStyle(HaloTokens.Color.ink.color)
            .disabled(!isEditable)
            .onSubmit { submit() }
            .accessibilityLabel(Self.label)
            .frame(maxWidth: HaloTokens.Layout.readingMeasure, alignment: .leading)
    }
}
