import Foundation

/// Creates the transcription service chosen in Settings, with the saved vocabulary and, for
/// ElevenLabs, the API key from Keychain.
nonisolated struct SettingsTranscriptionServiceFactory: TranscriptionServiceFactory {
    /// `nil` reads `UserDefaults.standard`; tests pass a throwaway suite.
    var defaultsSuiteName: String?
    var keychain: KeychainStore
    var httpClient: any HTTPClient

    init(defaultsSuiteName: String? = nil, keychain: KeychainStore = KeychainStore(), httpClient: any HTTPClient = URLSession.shared) {
        self.defaultsSuiteName = defaultsSuiteName
        self.keychain = keychain
        self.httpClient = httpClient
    }

    /// The provider selected in Settings, defaulting to Apple Speech.
    @MainActor
    var selectedProvider: TranscriptionProvider {
        let defaults = defaultsSuiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard
        return defaults.string(forKey: TranscriptionProvider.defaultsKey)
            .flatMap(TranscriptionProvider.init(rawValue:)) ?? .appleSpeech
    }

    @MainActor
    func makeService() throws -> any TranscriptionService {
        let vocabulary = Vocabulary(terms: VocabularyStorage(suiteName: defaultsSuiteName).load())
        switch selectedProvider {
        case .appleSpeech:
            return AppleSpeechTranscriptionService(vocabulary: vocabulary)
        case .elevenLabs:
            let key = try keychain.read()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !key.isEmpty else { throw ElevenLabsTranscriptionError.missingAPIKey }
            return ElevenLabsTranscriptionService(apiKey: key, vocabulary: vocabulary, httpClient: httpClient)
        }
    }
}
