import Foundation
import Testing
@testable import VideoPrompt

/// Returns a canned response and remembers the request.
private final class StubHTTPClient: HTTPClient, @unchecked Sendable {
    let status: Int
    let body: Data
    private let lock = NSLock()
    private var _requests: [URLRequest] = []

    init(status: Int = 200, json: String) {
        self.status = status
        body = Data(json.utf8)
    }

    var requests: [URLRequest] { lock.withLock { _requests } }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        lock.withLock { _requests.append(request) }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        return (body, response)
    }
}

struct ElevenLabsTranscriptionServiceTests {
    private static let response = """
    {
      "language_code": "eng",
      "language_probability": 0.98,
      "text": "Um, they shouldn't crossfade. Jeff too.",
      "words": [
        {"text": "Um,", "type": "word", "start": 0.08, "end": 0.26, "logprob": 0},
        {"text": " ", "type": "spacing", "start": 0.26, "end": 0.5, "logprob": 0},
        {"text": "they", "type": "word", "start": 0.5, "end": 0.7, "logprob": -0.01},
        {"text": " ", "type": "spacing", "start": 0.7, "end": 0.72, "logprob": 0},
        {"text": "shouldn't", "type": "word", "start": 0.72, "end": 1.1, "logprob": -0.89},
        {"text": " ", "type": "spacing", "start": 1.1, "end": 1.12, "logprob": 0},
        {"text": "(laughs)", "type": "audio_event", "start": 1.12, "end": 1.3, "logprob": 0},
        {"text": "crossfade.", "type": "word", "start": 1.3, "end": 1.9, "logprob": 0},
        {"text": " ", "type": "spacing", "start": 1.9, "end": 2.4, "logprob": 0},
        {"text": "Jeff", "type": "word", "start": 2.4, "end": 2.6, "logprob": -0.5},
        {"text": " ", "type": "spacing", "start": 2.6, "end": 2.62, "logprob": 0},
        {"text": "too.", "type": "word", "start": 2.62, "end": 2.9, "logprob": 0}
      ]
    }
    """

    private func recording() throws -> RecordedAudio {
        let url = FileManager.default.temporaryDirectory.appending(path: "elevenlabs-test-\(UUID().uuidString).wav")
        try Data("RIFF fake wav".utf8).write(to: url)
        return RecordedAudio(url: url, duration: 3)
    }

    @Test func turnsScribeWordsIntoTimedSentences() async throws {
        let client = StubHTTPClient(json: Self.response)
        let vocabulary = Vocabulary(terms: [VocabularyTerm(word: "Jev", heardAs: "Jeff")])
        let service = ElevenLabsTranscriptionService(apiKey: "xi-test", vocabulary: vocabulary, httpClient: client)
        let audio = try recording()
        defer { try? FileManager.default.removeItem(at: audio.url) }

        let output = try await service.transcribe(audio)

        #expect(output.transcriber == "ElevenLabs scribe_v3")
        #expect(output.locale == "eng")
        #expect(output.segments.map(\.text) == ["Um, they shouldn't crossfade.", "Jev too."])
        #expect(output.segments.map(\.start) == [0.08, 2.4])
        #expect(output.segments.map(\.end) == [1.9, 2.9])
        let words = output.segments[0].words
        #expect(words.map(\.text) == ["Um,", "they", "shouldn't", "crossfade."])
        #expect(words[2].start == 0.72 && words[2].end == 1.1)
        let confidence = try #require(words[2].confidence)
        #expect(abs(confidence - exp(-0.89)) < 1e-9)
        #expect(words[0].confidence == 1)
    }

    @Test func sendsTheAudioWithWordTimestampsAndVocabularyAsKeyterms() async throws {
        let client = StubHTTPClient(json: Self.response)
        let vocabulary = Vocabulary(terms: [
            VocabularyTerm(word: "Jev", heardAs: "Jeff"),
            VocabularyTerm(word: "Quillow", heardAs: ""),
            VocabularyTerm(word: "a phrase that has far too many words", heardAs: ""),
            VocabularyTerm(word: "[bracketed]", heardAs: ""),
        ])
        let service = ElevenLabsTranscriptionService(apiKey: " xi-test ", vocabulary: vocabulary, locale: Locale(identifier: "en_US"), httpClient: client)
        let audio = try recording()
        defer { try? FileManager.default.removeItem(at: audio.url) }

        _ = try await service.transcribe(audio)

        let request = try #require(client.requests.first)
        #expect(request.url == ElevenLabsTranscriptionService.endpoint)
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "xi-api-key") == "xi-test")
        let body = String(decoding: try #require(request.httpBody), as: UTF8.self)
        func field(_ name: String, _ value: String) -> Bool {
            body.contains("name=\"\(name)\"\r\n\r\n\(value)\r\n")
        }
        #expect(field("model_id", "scribe_v3"))
        #expect(field("timestamps_granularity", "word"))
        #expect(field("language_code", "en"))
        #expect(field("keyterms", "Jev"))
        #expect(field("keyterms", "Quillow"))
        #expect(!body.contains("too many words"))
        #expect(!body.contains("[bracketed]"))
        #expect(body.contains("RIFF fake wav"))
    }

    @Test func missingKeyThrowsBeforeUploading() async throws {
        let client = StubHTTPClient(json: Self.response)
        let service = ElevenLabsTranscriptionService(apiKey: "  ", httpClient: client)
        let audio = try recording()
        defer { try? FileManager.default.removeItem(at: audio.url) }

        await #expect(throws: ElevenLabsTranscriptionError.missingAPIKey) {
            try await service.transcribe(audio)
        }
        #expect(client.requests.isEmpty)
    }

    @Test func rejectedKeyAndServerErrorsAreReported() async throws {
        let audio = try recording()
        defer { try? FileManager.default.removeItem(at: audio.url) }

        let rejected = ElevenLabsTranscriptionService(apiKey: "xi-bad", httpClient: StubHTTPClient(status: 401, json: #"{"detail":{"status":"invalid_api_key","message":"Invalid API key"}}"#))
        await #expect(throws: ElevenLabsTranscriptionError.rejectedAPIKey) {
            try await rejected.transcribe(audio)
        }

        let quota = ElevenLabsTranscriptionService(apiKey: "xi-test", httpClient: StubHTTPClient(status: 429, json: #"{"detail":{"status":"quota_exceeded","message":"Quota exceeded."}}"#))
        await #expect(throws: ElevenLabsTranscriptionError.httpError(status: 429, message: "Quota exceeded.")) {
            try await quota.transcribe(audio)
        }

        let garbage = ElevenLabsTranscriptionService(apiKey: "xi-test", httpClient: StubHTTPClient(json: "not json"))
        await #expect(throws: ElevenLabsTranscriptionError.invalidResponse) {
            try await garbage.transcribe(audio)
        }
    }
}
