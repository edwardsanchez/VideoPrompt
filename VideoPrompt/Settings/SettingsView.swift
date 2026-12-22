import Observation
import SwiftUI

struct SettingsView: View {
    @Bindable private var microphones: MicrophoneSettings
    @AppStorage private var provider: TranscriptionProvider
    @State private var apiKey: APIKeySettings
    @State private var vocabulary: VocabularySettings
    @FocusState private var focusedTerm: VocabularyTerm.ID?

    init(
        defaults: UserDefaults = AppDependencies.settingsDefaults,
        microphones: MicrophoneSettings = AppDependencies.microphones,
        storage: VocabularyStorage = AppDependencies.vocabularyStorage,
        keychain: KeychainStore = AppDependencies.keychain
    ) {
        self.microphones = microphones
        _provider = AppStorage(wrappedValue: .appleSpeech, TranscriptionProvider.defaultsKey, store: defaults)
        _apiKey = State(initialValue: APIKeySettings(keychain: keychain))
        _vocabulary = State(initialValue: VocabularySettings(storage: storage))
    }

    var body: some View {
        Form {
            Section("Recording") {
                Picker("Microphone", selection: $microphones.selection) {
                    Text(systemInputTitle).tag(nil as String?)
                    Divider()
                    ForEach(microphones.inputs.devices) { input in
                        Text(input.name).tag(input.id)
                    }
                    if let id = microphones.selection, microphones.resolved == nil {
                        Text("Unavailable Microphone").tag(id)
                    }
                }
                .accessibilityIdentifier("settings.microphone")
                if microphones.resolved == nil {
                    Text("Connect a microphone or choose another input to record.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .onAppear { microphones.refresh() }

            Section {
                Picker("Engine", selection: $provider) {
                    ForEach(TranscriptionProvider.allCases) { provider in
                        Text(provider.title).tag(provider)
                    }
                }
                .accessibilityIdentifier("settings.provider")

                if provider == .elevenLabs {
                    APIKeyField(settings: apiKey)
                }
            } header: {
                Text("Speech Recognition")
            } footer: {
                Text(providerNote)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                if vocabulary.terms.isEmpty {
                    Text("No words yet")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .accessibilityIdentifier("settings.vocabulary.empty")
                } else {
                    VocabularyColumnHeadings()
                }
                ForEach(vocabulary.terms) { term in
                    VocabularyRow(term: vocabulary.binding(for: term), focus: $focusedTerm) {
                        if focusedTerm == term.id { focusedTerm = nil }
                        vocabulary.remove(term.id)
                    }
                }
            } header: {
                HStack {
                    Text("Vocabulary")
                    Spacer()
                    Button("Add Word", systemImage: "plus") {
                        focusedTerm = vocabulary.add()
                    }
                    .accessibilityIdentifier("settings.vocabulary.add")
                }
            } footer: {
                Text(vocabularyNote)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 500)
        .task { apiKey.load() }
    }

    private var systemInputTitle: String {
        let inputs = microphones.inputs
        let name = inputs.devices.first { $0.id == inputs.defaultID }?.name
        return "System Default (\(name ?? "No Input"))"
    }

    private var providerNote: String {
        switch provider {
        case .appleSpeech:
            "Speech is transcribed on this Mac, and your recording never leaves it."
        case .elevenLabs:
            "Your voice recording is uploaded to ElevenLabs and transcribed with Scribe, which is usually more accurate. The video stays on this Mac."
        }
    }

    private var vocabularyNote: String {
        switch provider {
        case .appleSpeech:
            "Add names and terms it gets wrong. For example, replace “Jeff” with “Jev”, and every “Jeff” in the transcript becomes “Jev”."
        case .elevenLabs:
            "ElevenLabs is told every word in the With column, so it knows how to spell them, and Replace is optional. Replacements still apply afterward."
        }
    }
}

private struct APIKeyField: View {
    @Bindable var settings: APIKeySettings

    var body: some View {
        SecureField("API Key", text: $settings.draft, prompt: Text("Paste your ElevenLabs API key"))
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
            Link("Get a Key", destination: URL(string: "https://elevenlabs.io/app/settings/api-keys")!)
                .font(.footnote)
            Button("Remove Key", role: .destructive) { settings.remove() }
                .disabled(!settings.hasSavedKey)
                .accessibilityIdentifier("settings.removeKey")
        }
    }
}

/// The API key field's state and its Keychain persistence.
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

/// Labels the two columns: matches `VocabularyRow`'s layout.
private struct VocabularyColumnHeadings: View {
    var body: some View {
        HStack(spacing: 10) {
            Text("Replace")
                .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "arrow.right")
                .hidden()
            Text("With")
                .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "minus.circle.fill")
                .hidden()
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
    }
}

private struct VocabularyRow: View {
    @Binding var term: VocabularyTerm
    var focus: FocusState<VocabularyTerm.ID?>.Binding
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            TextField("Replace", text: $term.heardAs, prompt: Text("What it hears, comma-separated"))
                .focused(focus, equals: term.id)
                .accessibilityLabel("Replace")
                .accessibilityIdentifier("settings.vocabulary.heardAs")
            Image(systemName: "arrow.right")
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
            TextField("With", text: $term.word, prompt: Text("Your word"))
                .accessibilityLabel("With")
                .accessibilityIdentifier("settings.vocabulary.word")
            Button("Remove", systemImage: "minus.circle.fill", role: .destructive, action: onDelete)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("Remove \(term.word.isEmpty ? "this word" : term.word)")
                .accessibilityLabel("Remove \(term.word.isEmpty ? "word" : term.word)")
                .accessibilityIdentifier("settings.vocabulary.remove")
        }
        .labelsHidden()
    }
}

/// The vocabulary list in Settings. Every change is saved right away.
@MainActor
@Observable
final class VocabularySettings {
    var terms: [VocabularyTerm] {
        didSet { storage.save(terms) }
    }

    @ObservationIgnored private let storage: VocabularyStorage

    init(storage: VocabularyStorage) {
        self.storage = storage
        terms = storage.load()
    }

    /// Adds an empty row and returns its ID so the view can focus it.
    @discardableResult
    func add() -> VocabularyTerm.ID {
        let term = VocabularyTerm()
        terms.append(term)
        return term.id
    }

    func remove(_ id: VocabularyTerm.ID) {
        terms.removeAll { $0.id == id }
    }

    /// A binding that finds its row by ID, so it stays valid while rows are removed. Reads of a
    /// removed row return the last value and writes are ignored.
    func binding(for term: VocabularyTerm) -> Binding<VocabularyTerm> {
        Binding(
            get: { [weak self] in self?.terms.first { $0.id == term.id } ?? term },
            set: { [weak self] newValue in
                guard let self, let index = terms.firstIndex(where: { $0.id == term.id }) else { return }
                terms[index] = newValue
            }
        )
    }
}

#Preview {
    let suite = "app.amorfati.VideoPrompt.preview"
    SettingsView(
        defaults: UserDefaults(suiteName: suite) ?? .standard,
        microphones: MicrophoneSettings(defaults: UserDefaults(suiteName: suite) ?? .standard, readInputs: { .init() }),
        storage: VocabularyStorage(suiteName: suite),
        keychain: KeychainStore(service: suite)
    )
}
