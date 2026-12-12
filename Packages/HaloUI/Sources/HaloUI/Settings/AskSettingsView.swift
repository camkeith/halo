import SwiftUI

/// The Settings pane for the isolated Ask preview.
public struct AskSettingsView: View {
    private let model: String?
    private let storage: String?
    private let webSearchSection: AnyView?
    private let getModel: @MainActor () -> Void

    public init(
        model: String?, storage: String?, webSearchSection: AnyView? = nil, getModel: @escaping @MainActor () -> Void
    ) {
        self.model = model
        self.storage = storage
        self.webSearchSection = webSearchSection
        self.getModel = getModel
    }

    public var body: some View {
        SettingsPane {
            Section {
                LabeledContent("Model") {
                    if let model {
                        Text(model)
                    } else {
                        Button("Get Model…", action: getModel)
                    }
                }
                LabeledContent("Start a new chat after", value: "15 minutes")
            }
            Section {
                LabeledContent("Keep chats", value: "Forever")
                if let storage { LabeledContent("Storage", value: storage) }
            }
            Section {
                LabeledContent("Notify me when an answer is ready while Halo is in the background", value: "Off")
            }
            webSearchSection
        }
    }
}
