import SwiftUI

struct AskWebProviderSettingsSection: View {
    let settings: AskWebProviderSettings
    @State private var instance = ""
    @State private var key = ""
    @State private var hasKey: Bool?
    @State private var notice: String?

    var body: some View {
        Section {
            Picker("Web search", selection: Binding(get: { settings.provider }, set: { settings.select($0) })) {
                ForEach(AskWebProviderSettings.Provider.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            switch settings.provider {
            case .none: EmptyView()
            case .searxng:
                TextField("Instance URL", text: $instance, prompt: Text("https://search.example.org"))
                    .onSubmit(saveInstance)
                HStack {
                    Button("Save instance", action: saveInstance)
                        .disabled(instance == (settings.instanceURL?.absoluteString ?? "") || instance.isEmpty)
                    if settings.instanceURL != nil { Button("Remove instance", action: removeInstance) }
                }
                Text("The instance must support JSON search results.").font(.footnote)
            case .exa:
                SecureField(
                    "Exa API key", text: $key, prompt: Text(hasKey == true ? "Paste a new key" : "Paste your key")
                )
                .onSubmit(saveKey)
                HStack {
                    Button(hasKey == true ? "Replace key" : "Save key", action: saveKey).disabled(key.isEmpty)
                    if hasKey == true { Button("Remove key", action: removeKey) }
                }
                if hasKey == true { Text("A key is saved in Keychain.").font(.footnote) }
            }
            if let notice { Text(notice).font(.footnote) }
        } footer: {
            Text(Self.footer(settings.provider))
        }
        .onChange(of: settings.provider, initial: true) {
            key = ""
            notice = nil
            instance = settings.instanceURL?.absoluteString ?? ""
            hasKey = nil
            if settings.provider == .exa {
                do {
                    hasKey = try settings.credentials.hasExaKey()
                } catch {
                    notice = "Couldn’t check the saved Exa key."
                }
            }
        }
        .onDisappear { key = "" }
    }

    /// Web search leaves the Mac, so the pane says so in words before anything is sent (add-ask-web-search).
    static func footer(_ provider: AskWebProviderSettings.Provider) -> String {
        switch provider {
        case .none:
            "Off. Ask answers from your library on this Mac. Choose a provider to let Ask search the web."
        case .searxng, .exa:
            "Leaves this Mac: Ask shows each public search query first and sends it to \(provider.title) only after you approve it. Your chats, files and library are never sent."
        }
    }

    private func saveInstance() {
        do {
            try settings.saveInstance(instance)
            instance = settings.instanceURL?.absoluteString ?? ""
            notice = "Instance saved."
        } catch {
            notice = "Enter an HTTPS instance URL without a username, password, query or fragment."
        }
    }

    private func removeInstance() {
        settings.removeInstance()
        instance = ""
        notice = nil
    }

    private func saveKey() {
        do {
            try settings.saveExaKey(key)
            key = ""
            hasKey = true
            notice = nil
        } catch AskWebProviderSettings.Failure.invalidKey {
            notice = "Enter an Exa API key without spaces or control characters."
        } catch {
            notice = "Couldn’t save the Exa key to Keychain."
        }
    }

    private func removeKey() {
        do {
            try settings.removeExaKey()
            key = ""
            hasKey = false
            notice = nil
        } catch {
            notice = "Couldn’t remove the Exa key from Keychain."
        }
    }
}
