import Foundation

/// A finished microphone recording on disk, owned by the app until the capture is saved or discarded.
nonisolated struct RecordedAudio: Sendable, Equatable {
    var url: URL
    /// Length of the recording in seconds.
    var duration: Double
}

/// One spoken word, timed by the speech engine.
nonisolated struct TranscribedWord: Codable, Sendable, Equatable {
    /// The word with any attached punctuation, without surrounding whitespace.
    var text: String
    /// Seconds since the feedback recording started.
    var start: Double
    var end: Double
    /// How sure the engine is, from 0 to 1, when it says.
    var confidence: Double?

    init(text: String, start: Double, end: Double, confidence: Double? = nil) {
        self.text = text
        self.start = start
        self.end = end
        self.confidence = confidence
    }
}

/// Text spoken between two points in the feedback recording, timed by the speech engine.
nonisolated struct TranscribedSegment: Codable, Sendable, Equatable {
    var text: String
    /// Seconds since the feedback recording started.
    var start: Double
    var end: Double
    /// The segment's words in order. Empty when the engine didn't time individual words.
    var words: [TranscribedWord]

    init(text: String, start: Double, end: Double, words: [TranscribedWord] = []) {
        self.text = text
        self.start = start
        self.end = end
        self.words = words
    }
}

nonisolated struct TranscriptionOutput: Codable, Sendable, Equatable {
    /// The engine that produced the transcript, such as `Apple Speech`, when known.
    var transcriber: String?
    /// The locale or language identifier used for recognition, when known.
    var locale: String?
    /// Segments in recording order.
    var segments: [TranscribedSegment]

    init(transcriber: String? = nil, locale: String?, segments: [TranscribedSegment]) {
        self.transcriber = transcriber
        self.locale = locale
        self.segments = segments
    }
}

/// Turns a finished recording into timed transcript segments.
protocol TranscriptionService: Sendable {
    func transcribe(_ audio: RecordedAudio) async throws -> TranscriptionOutput
}

/// Creates the transcription service at the moment a recording is finalized, so it picks up
/// the current Settings.
protocol TranscriptionServiceFactory: Sendable {
    @MainActor func makeService() throws -> any TranscriptionService
}

/// The speech engines a person can choose in Settings.
nonisolated enum TranscriptionProvider: String, Sendable, CaseIterable, Identifiable {
    case appleSpeech = "apple-speech"
    case elevenLabs = "elevenlabs"

    var id: Self { self }

    var title: String {
        switch self {
        case .appleSpeech: "Apple Speech (on this Mac)"
        case .elevenLabs: "ElevenLabs Scribe"
        }
    }

    /// The `UserDefaults` key for the selected provider.
    static let defaultsKey = "transcriptionProvider"
}

/// A piece of recognized speech with its timing: usually one word and the whitespace before it.
nonisolated struct TimedToken: Sendable, Equatable {
    /// The text as recognized, including leading whitespace, so joining tokens rebuilds the transcript.
    var text: String
    var start: Double
    var end: Double
    var confidence: Double?

    init(text: String, start: Double, end: Double, confidence: Double? = nil) {
        self.text = text
        self.start = start
        self.end = end
        self.confidence = confidence
    }
}

/// Groups timed tokens into sentence segments, applying the vocabulary to each sentence.
nonisolated enum SentenceBuilder {
    static let sentenceTerminators: Set<Character> = [".", "?", "!", "…", "。", "？", "！"]

    /// Splits `tokens` after each token that ends a sentence. Tokens must be in recording order.
    static func segments(from tokens: [TimedToken], vocabulary: Vocabulary = Vocabulary()) -> [TranscribedSegment] {
        var segments: [TranscribedSegment] = []
        var sentence: [TimedToken] = []

        func flush() {
            defer { sentence = [] }
            let corrected = vocabulary.correct(sentence)
            let words = corrected.compactMap { token -> TranscribedWord? in
                let text = token.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return nil }
                return TranscribedWord(text: text, start: token.start, end: max(token.start, token.end), confidence: token.confidence)
            }
            guard let first = words.first, let last = words.last else { return }
            let text = corrected.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
            segments.append(TranscribedSegment(text: text, start: first.start, end: max(first.start, last.end), words: words))
        }

        for token in tokens {
            sentence.append(token)
            if endsSentence(token.text) { flush() }
        }
        flush()
        return segments
    }

    static func endsSentence(_ text: String) -> Bool {
        guard let last = text.trimmingCharacters(in: .whitespacesAndNewlines).last else { return false }
        return sentenceTerminators.contains(last)
    }
}
