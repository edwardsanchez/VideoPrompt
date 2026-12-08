import Observation
import SwiftUI

/// The app's Settings window: transcription provider and the OpenAI API key.
struct SettingsView: View {
    @AppStorage(TranscriptionProviderKind.defaultsKey) private var provider: TranscriptionProviderKind = .appleSpeech
    @State private var apiKey: APIKeySettings

    init(keychain: KeychainStore = KeychainStore()) {
        _apiKey = State(initialValue: APIKeySettings(keychain: keychain))
    }

    var body: some View {
        Form {
            Section("Transcription") {
                Picker("Provider", selection: $provider) {
                    ForEach(TranscriptionProviderKind.allCases) { kind in
                        Text(kind.title).tag(kind)
                    }
                }
                .accessibilityIdentifier("settings.provider")

                Text(providerNote)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("OpenAI") {
                APIKeyField(settings: apiKey)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
        .task { apiKey.load() }
    }

    private var providerNote: String {
        switch provider {
        case .appleSpeech:
            "Apple Speech runs on this Mac. Your recording doesn’t leave the device."
        case .openAI:
            "With OpenAI selected, only the recorded microphone audio is uploaded, using the gpt-transcribe model. Choose Apple Speech to keep audio on this Mac."
        }
    }
}

private struct APIKeyField: View {
    @Bindable var settings: APIKeySettings

    var body: some View {
        SecureField("API Key", text: $settings.draft, prompt: Text("sk-…"))
            .accessibilityIdentifier("settings.apiKey")
            .onSubmit { settings.saveDraft() }
            .task(id: settings.draft) {
                do {
                    try await Task.sleep(for: .milliseconds(600))
                } catch {
                    return
                }
                settings.saveDraft()
            }

        HStack {
            Text(settings.status.message)
                .font(.footnote)
                .foregroundStyle(settings.status.isError ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                .accessibilityIdentifier("settings.apiKeyStatus")
            Spacer()
            Button("Remove Key", role: .destructive) { settings.remove() }
                .disabled(!settings.hasSavedKey)
                .accessibilityIdentifier("settings.removeKey")
        }
    }
}

/// The OpenAI key field's state and its Keychain persistence.
@MainActor
@Observable
final class APIKeySettings {
    enum Status: Equatable {
        case notLoaded
        case empty
        case saved
        case failed(String)

        var message: String {
            switch self {
            case .notLoaded: ""
            case .empty: "No key saved"
            case .saved: "Saved in Keychain"
            case .failed(let message): message
            }
        }

        var isError: Bool {
            if case .failed = self { true } else { false }
        }
    }

    var draft = ""
    private(set) var status = Status.notLoaded
    private(set) var hasSavedKey = false
    @ObservationIgnored private var savedValue: String?
    @ObservationIgnored private let keychain: KeychainStore

    init(keychain: KeychainStore) {
        self.keychain = keychain
    }

    func load() {
        do {
            savedValue = try keychain.read()
            draft = savedValue ?? ""
            hasSavedKey = savedValue != nil
            status = hasSavedKey ? .saved : .empty
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    /// Saves the field's value when it differs from the stored key. An empty field keeps the stored key.
    func saveDraft() {
        guard status != .notLoaded else { return }
        let value = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value != savedValue else { return }
        do {
            try keychain.save(value)
            savedValue = value
            hasSavedKey = true
            status = .saved
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    func remove() {
        do {
            try keychain.delete()
            savedValue = nil
            draft = ""
            hasSavedKey = false
            status = .empty
        } catch {
            status = .failed(error.localizedDescription)
        }
    }
}

#Preview {
    SettingsView(keychain: KeychainStore(service: "app.amorfati.VideoPrompt.preview"))
}
