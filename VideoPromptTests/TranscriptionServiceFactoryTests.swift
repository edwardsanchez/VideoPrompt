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
        if let provider { defaults.set(provider, forKey: TranscriptionProvider.defaultsKey) }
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
        let factory = factory(provider: "openai", keychain: keychain.store)
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }

        #expect(try factory.makeService() is AppleSpeechTranscriptionService)
    }

    @Test func elevenLabsWithKeyMakesElevenLabsService() throws {
        let keychain = ThrowawayKeychain()
        try keychain.store.save("xi-test")
        let factory = factory(provider: TranscriptionProvider.elevenLabs.rawValue, keychain: keychain.store)
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }

        #expect(factory.selectedProvider == .elevenLabs)
        #expect(try factory.makeService() is ElevenLabsTranscriptionService)
    }

    @Test func elevenLabsWithoutKeyThrowsMissingKey() {
        let keychain = ThrowawayKeychain()
        let factory = factory(provider: TranscriptionProvider.elevenLabs.rawValue, keychain: keychain.store)
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }

        #expect(throws: ElevenLabsTranscriptionError.missingAPIKey) {
            try factory.makeService()
        }
    }
}
