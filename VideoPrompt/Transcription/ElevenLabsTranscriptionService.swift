import Foundation
import OSLog

/// Sends HTTP requests. `URLSession` conforms in production; tests inject stubs.
nonisolated protocol HTTPClient: Sendable {
    func data(for request: URLRequest) async throws -> (Data, URLResponse)
}

extension URLSession: HTTPClient {
    nonisolated func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await data(for: request, delegate: nil)
    }
}

nonisolated enum ElevenLabsTranscriptionError: LocalizedError, Equatable {
    case missingAPIKey
    case rejectedAPIKey
    case httpError(status: Int, message: String?)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            "Add an ElevenLabs API key in Settings, or switch to Apple Speech."
        case .rejectedAPIKey:
            "ElevenLabs rejected the API key. Check the key in Settings."
        case .httpError(let status, let message):
            if let message, !message.isEmpty {
                "ElevenLabs couldn’t transcribe the recording (\(status)): \(message)"
            } else {
                "ElevenLabs couldn’t transcribe the recording (HTTP \(status))."
            }
        case .invalidResponse:
            "ElevenLabs returned a response the app couldn’t read."
        }
    }
}

/// Transcribes recordings with ElevenLabs Scribe, which times every word and reports its confidence.
///
/// Only the recorded microphone audio is uploaded. The vocabulary's words go along as keyterms,
/// so Scribe knows how to spell them, and its replacements are applied to the result.
nonisolated struct ElevenLabsTranscriptionService: TranscriptionService {
    static let model = "scribe_v3"
    static let endpoint = URL(string: "https://api.elevenlabs.io/v1/speech-to-text")!
    static let maximumKeyterms = 1000

    private static let logger = Logger(subsystem: "app.amorfati.VideoPrompt", category: "ElevenLabsTranscription")

    private let apiKey: String
    private let vocabulary: Vocabulary
    private let locale: Locale
    private let httpClient: any HTTPClient

    init(apiKey: String, vocabulary: Vocabulary = Vocabulary(), locale: Locale = .current, httpClient: any HTTPClient = URLSession.shared) {
        self.apiKey = apiKey
        self.vocabulary = vocabulary
        self.locale = locale
        self.httpClient = httpClient
    }

    static var transcriberName: String { "ElevenLabs \(model)" }

    @concurrent
    func transcribe(_ audio: RecordedAudio) async throws -> TranscriptionOutput {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw ElevenLabsTranscriptionError.missingAPIKey }

        let audioData = try Data(contentsOf: audio.url)
        let request = makeRequest(audio: audioData, fileName: audio.url.lastPathComponent, apiKey: key)

        let (data, response) = try await httpClient.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ElevenLabsTranscriptionError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            Self.logger.error("Transcription request failed with HTTP \(http.statusCode, privacy: .public)")
            if http.statusCode == 401 { throw ElevenLabsTranscriptionError.rejectedAPIKey }
            throw ElevenLabsTranscriptionError.httpError(status: http.statusCode, message: Self.errorMessage(in: data))
        }
        guard let body = try? JSONDecoder().decode(ResponseBody.self, from: data) else {
            throw ElevenLabsTranscriptionError.invalidResponse
        }

        let segments = Self.segments(from: body, duration: audio.duration, vocabulary: vocabulary)
        Self.logger.debug("Recognized \(segments.count, privacy: .public) segments")
        return TranscriptionOutput(transcriber: Self.transcriberName, locale: body.languageCode, segments: segments)
    }

    /// Vocabulary words that fit ElevenLabs' keyterm rules: at most 50 characters and 5 words,
    /// without `<>{}[]\`.
    static func keyterms(from vocabulary: Vocabulary) -> [String] {
        let forbidden = CharacterSet(charactersIn: "<>{}[]\\")
        return Array(vocabulary.keyterms.filter { term in
            term.count <= 50
                && term.split(whereSeparator: \.isWhitespace).count <= 5
                && term.rangeOfCharacter(from: forbidden) == nil
        }.prefix(maximumKeyterms))
    }

    func makeRequest(audio: Data, fileName: String, apiKey: String) -> URLRequest {
        var form = MultipartForm()
        form.addField("model_id", Self.model)
        form.addField("timestamps_granularity", "word")
        form.addField("tag_audio_events", "false")
        form.addField("diarize", "false")
        if let language = locale.language.languageCode?.identifier {
            form.addField("language_code", language)
        }
        for term in Self.keyterms(from: vocabulary) {
            form.addField("keyterms", term)
        }
        form.addFile("file", fileName: fileName, contentType: "audio/wav", data: audio)

        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 600
        request.setValue(apiKey, forHTTPHeaderField: "xi-api-key")
        request.setValue(form.contentType, forHTTPHeaderField: "Content-Type")
        request.httpBody = form.finish()
        return request
    }

    /// Turns Scribe's word list into sentences. Spacing items become the whitespace before the next
    /// word, and audio events are skipped. A logprob becomes a confidence from 0 to 1.
    static func segments(from body: ResponseBody, duration: Double, vocabulary: Vocabulary) -> [TranscribedSegment] {
        var tokens: [TimedToken] = []
        var spacing = ""
        var lastEnd = 0.0
        for word in body.words {
            switch word.type {
            case "spacing":
                spacing += word.text
            case "word":
                let start = word.start ?? lastEnd
                let end = max(start, word.end ?? start)
                lastEnd = end
                tokens.append(TimedToken(text: spacing + word.text, start: start, end: end, confidence: word.logprob.map { min(1, max(0, exp($0))) }))
                spacing = ""
            default:
                continue
            }
        }
        if tokens.isEmpty {
            let text = vocabulary.correct(body.text).trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? [] : [TranscribedSegment(text: text, start: 0, end: duration)]
        }
        return SentenceBuilder.segments(from: tokens, vocabulary: vocabulary)
    }

    private static func errorMessage(in data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let detail = object["detail"] as? [String: Any] { return detail["message"] as? String }
        if let detail = object["detail"] as? String { return detail }
        if let details = object["detail"] as? [[String: Any]] { return details.first?["msg"] as? String }
        return nil
    }

    struct ResponseBody: Decodable, Equatable {
        var languageCode: String?
        var text: String
        var words: [Word]

        enum CodingKeys: String, CodingKey {
            case languageCode = "language_code"
            case text
            case words
        }
    }

    struct Word: Decodable, Equatable {
        var text: String
        var type: String
        var start: Double?
        var end: Double?
        var logprob: Double?
    }
}

/// Builds a `multipart/form-data` body.
private nonisolated struct MultipartForm {
    let boundary = "VideoPrompt-\(UUID().uuidString)"
    private var body = Data()

    var contentType: String { "multipart/form-data; boundary=\(boundary)" }

    mutating func addField(_ name: String, _ value: String) {
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
    }

    mutating func addFile(_ name: String, fileName: String, contentType: String, data: Data) {
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"; filename=\"\(fileName)\"\r\nContent-Type: \(contentType)\r\n\r\n".utf8))
        body.append(data)
        body.append(Data("\r\n".utf8))
    }

    func finish() -> Data {
        body + Data("--\(boundary)--\r\n".utf8)
    }
}
