import Foundation
import Testing
@testable import VideoPrompt

@Suite("Vocabulary")
struct VocabularyTests {
    @Test("Misheard words become the vocabulary word, ignoring case and keeping suffixes")
    func replacesMisheardWords() {
        let vocabulary = Vocabulary(terms: [VocabularyTerm(word: "Jev", heardAs: "Jeff")])
        #expect(vocabulary.correct("Open it in Jeff, then jeff's panel. JEFF!") == "Open it in Jev, then Jev's panel. Jev!")
    }

    @Test("Only whole words are replaced")
    func leavesLongerWordsAlone() {
        let vocabulary = Vocabulary(terms: [VocabularyTerm(word: "Jev", heardAs: "Jeff")])
        #expect(vocabulary.correct("Jefferson and Jeffrey") == "Jefferson and Jeffrey")
    }

    @Test("Several comma-separated forms, including phrases, map to one word")
    func multipleFormsAndPhrases() {
        let vocabulary = Vocabulary(terms: [VocabularyTerm(word: "Quillo", heardAs: "quill oh, Quillow ,  ")])
        #expect(vocabulary.misheardForms(of: 0) == ["quill oh", "Quillow"])
        #expect(vocabulary.correct("Push it to quill oh, then Quillow.") == "Push it to Quillo, then Quillo.")
    }

    @Test("Longer phrases win over words they contain")
    func longestFormFirst() {
        let vocabulary = Vocabulary(terms: [
            VocabularyTerm(word: "Jev", heardAs: "Jeff"),
            VocabularyTerm(word: "Jeff Bezos", heardAs: "jeff bay zoss"),
        ])
        #expect(vocabulary.correct("Jeff bay zoss uses Jeff") == "Jeff Bezos uses Jev")
    }

    @Test("Rows without a word or a misheard form change nothing, and special characters are literal")
    func incompleteRowsAndSpecialCharacters() {
        let vocabulary = Vocabulary(terms: [
            VocabularyTerm(word: "", heardAs: "hello"),
            VocabularyTerm(word: "Swift", heardAs: ""),
            VocabularyTerm(word: "$0 (C++)", heardAs: "see plus plus"),
        ])
        #expect(vocabulary.activeTerms.count == 1)
        #expect(vocabulary.correct("hello Swift, see plus plus.") == "hello Swift, $0 (C++).")
    }

    @Test("Terms round-trip through UserDefaults")
    func storageRoundTrip() throws {
        let suiteName = "app.amorfati.VideoPrompt.tests.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        let storage = VocabularyStorage(suiteName: suiteName)
        #expect(storage.load().isEmpty)

        let terms = [VocabularyTerm(word: "Jev", heardAs: "Jeff"), VocabularyTerm(word: "Quillo", heardAs: "Quillow")]
        storage.save(terms)
        #expect(storage.load() == terms)
    }

    @MainActor
    @Test("Settings saves every change, and the factory uses the saved vocabulary")
    func settingsPersistAndReachTheService() async throws {
        let suiteName = "app.amorfati.VideoPrompt.tests.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        let storage = VocabularyStorage(suiteName: suiteName)

        let settings = VocabularySettings(storage: storage)
        let id = settings.add()
        settings.terms[0].word = "Jev"
        settings.terms[0].heardAs = "Jeff"
        let extra = settings.add()
        settings.remove(extra)
        #expect(storage.load().map(\.id) == [id])
        #expect(VocabularySettings(storage: storage).terms == settings.terms)

        let factory = SettingsTranscriptionServiceFactory(defaultsSuiteName: suiteName)
        #expect(try factory.makeService() is AppleSpeechTranscriptionService)
    }

    @Test("Corrections keep word timing, and a misheard phrase becomes one word")
    func correctsTimedTokens() {
        let vocabulary = Vocabulary(terms: [
            VocabularyTerm(word: "Jev", heardAs: "Jeff"),
            VocabularyTerm(word: "Quillow", heardAs: "quill oh"),
        ])
        let tokens = [
            TimedToken(text: "Open", start: 0, end: 0.3, confidence: 0.9),
            TimedToken(text: " Jeff's", start: 0.3, end: 0.6, confidence: 0.4),
            TimedToken(text: " quill", start: 0.7, end: 0.9, confidence: 0.6),
            TimedToken(text: " oh.", start: 0.9, end: 1.2, confidence: 0.5),
        ]

        let corrected = vocabulary.correct(tokens)

        #expect(corrected == [
            TimedToken(text: "Open", start: 0, end: 0.3, confidence: 0.9),
            TimedToken(text: " Jev's", start: 0.3, end: 0.6, confidence: 0.4),
            TimedToken(text: " Quillow.", start: 0.7, end: 1.2, confidence: 0.5),
        ])
        #expect(corrected.map(\.text).joined() == vocabulary.correct(tokens.map(\.text).joined()))
    }

    @Test("Sentences built from tokens carry corrected words")
    func sentenceBuilderAppliesVocabulary() {
        let vocabulary = Vocabulary(terms: [VocabularyTerm(word: "Quillow", heardAs: "quill oh")])
        let tokens = [
            TimedToken(text: "Use", start: 0, end: 0.2),
            TimedToken(text: " quill", start: 0.2, end: 0.4),
            TimedToken(text: " oh.", start: 0.4, end: 0.6),
            TimedToken(text: " Next", start: 1, end: 1.3),
        ]

        let segments = SentenceBuilder.segments(from: tokens, vocabulary: vocabulary)

        #expect(segments.map(\.text) == ["Use Quillow.", "Next"])
        #expect(segments[0].words == [
            TranscribedWord(text: "Use", start: 0, end: 0.2),
            TranscribedWord(text: "Quillow.", start: 0.2, end: 0.6),
        ])
    }

    @Test("Keyterms are every row's word once, including rows with nothing to replace")
    func keyterms() {
        let vocabulary = Vocabulary(terms: [
            VocabularyTerm(word: "Jev", heardAs: "Jeff"),
            VocabularyTerm(word: " Quillow ", heardAs: ""),
            VocabularyTerm(word: "jev", heardAs: "Jeb"),
            VocabularyTerm(word: "", heardAs: "nothing"),
        ])
        #expect(vocabulary.keyterms == ["Jev", "Quillow"])
    }
}

private extension Vocabulary {
    func misheardForms(of index: Int) -> [String] {
        terms[index].misheardForms
    }
}
