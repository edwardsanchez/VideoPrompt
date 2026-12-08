import Foundation

/// Creates the transcription service chosen in Settings, reading the OpenAI key from Keychain.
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
    var selectedProvider: TranscriptionProviderKind {
        let defaults = defaultsSuiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard
        return defaults.string(forKey: TranscriptionProviderKind.defaultsKey)
            .flatMap(TranscriptionProviderKind.init(rawValue:)) ?? .appleSpeech
    }

    @MainActor
    func makeService() throws -> any TranscriptionService {
        switch selectedProvider {
        case .appleSpeech:
            return AppleSpeechTranscriptionService()
        case .openAI:
            let key = try keychain.read()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !key.isEmpty else { throw OpenAITranscriptionError.missingAPIKey }
            return OpenAITranscriptionService(apiKey: key, httpClient: httpClient)
        }
    }
}
