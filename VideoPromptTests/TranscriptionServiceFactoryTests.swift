import Foundation
import Testing
@testable import VideoPrompt

@Suite(.serialized)
@MainActor
struct TranscriptionServiceFactoryTests {
    private let suiteName = "app.amorfati.VideoPrompt.tests.\(UUID().uuidString)"

    private func factory(provider: String?, keychain: KeychainStore) -> SettingsTranscriptionServiceFactory {
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        if let provider { defaults.set(provider, forKey: TranscriptionProviderKind.defaultsKey) }
        return SettingsTranscriptionServiceFactory(defaultsSuiteName: suiteName, keychain: keychain)
    }

    @Test func defaultsToAppleSpeech() throws {
        let keychain = ThrowawayKeychain()
        let factory = factory(provider: nil, keychain: keychain.store)
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }

        #expect(factory.selectedProvider == .appleSpeech)
        #expect(try factory.makeService() is AppleSpeechTranscriptionService)
    }

    @Test func unknownStoredValueFallsBackToAppleSpeech() throws {
        let keychain = ThrowawayKeychain()
        let factory = factory(provider: "whisper", keychain: keychain.store)
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }

        #expect(try factory.makeService() is AppleSpeechTranscriptionService)
    }

    @Test func openAIWithKeyMakesOpenAIService() throws {
        let keychain = ThrowawayKeychain()
        try keychain.store.save("sk-test")
        let factory = factory(provider: TranscriptionProviderKind.openAI.rawValue, keychain: keychain.store)
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }

        #expect(factory.selectedProvider == .openAI)
        #expect(try factory.makeService() is OpenAITranscriptionService)
    }

    @Test func openAIWithoutKeyThrowsMissingKey() {
        let keychain = ThrowawayKeychain()
        let factory = factory(provider: TranscriptionProviderKind.openAI.rawValue, keychain: keychain.store)
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }

        #expect(throws: OpenAITranscriptionError.missingAPIKey) {
            try factory.makeService()
        }
    }
}
