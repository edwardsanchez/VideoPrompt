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

nonisolated enum OpenAITranscriptionError: LocalizedError, Equatable {
    case missingAPIKey
    case rejectedAPIKey
    case httpError(status: Int, message: String?)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            "Add an OpenAI API key in Settings, or switch to Apple Speech."
        case .rejectedAPIKey:
            "OpenAI rejected the API key. Check the key in Settings."
        case .httpError(let status, let message):
            if let message, !message.isEmpty {
                "OpenAI couldn’t transcribe the recording (\(status)): \(message)"
            } else {
                "OpenAI couldn’t transcribe the recording (HTTP \(status))."
            }
        case .invalidResponse:
            "OpenAI returned a response the app couldn’t read."
        }
    }
}

/// Transcribes app-detected speech chunks with OpenAI's `gpt-transcribe`, which returns text without timestamps.
/// Only the recorded microphone audio is uploaded.
nonisolated struct OpenAITranscriptionService: TranscriptionService {
    static let model = "gpt-transcribe"
    static let endpoint = URL(string: "https://api.openai.com/v1/audio/transcriptions")!
    static let maximumConcurrentRequests = 4

    private static let logger = Logger(subsystem: "app.amorfati.VideoPrompt", category: "OpenAITranscription")

    private let apiKey: String
    private let httpClient: any HTTPClient
    private let chunker: SpeechChunker
    private let maximumConcurrentRequests: Int

    init(
        apiKey: String,
        httpClient: any HTTPClient = URLSession.shared,
        chunker: SpeechChunker = SpeechChunker(),
        maximumConcurrentRequests: Int = OpenAITranscriptionService.maximumConcurrentRequests
    ) {
        self.apiKey = apiKey
        self.httpClient = httpClient
        self.chunker = chunker
        self.maximumConcurrentRequests = min(Self.maximumConcurrentRequests, max(1, maximumConcurrentRequests))
    }

    @concurrent
    func transcribe(_ audio: RecordedAudio) async throws -> TranscriptionOutput {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw OpenAITranscriptionError.missingAPIKey }

        let chunks = try await chunker.chunks(in: audio.url)
        Self.logger.debug("Transcribing \(chunks.count, privacy: .public) speech chunks")

        var texts = [String?](repeating: nil, count: chunks.count)
        try await withThrowingTaskGroup(of: (Int, String).self) { group in
            var nextIndex = 0
            func addNext() {
                guard nextIndex < chunks.count else { return }
                let index = nextIndex
                let chunk = chunks[index]
                nextIndex += 1
                group.addTask {
                    let text = try await transcribeChunk(chunk, index: index, of: audio.url, apiKey: key)
                    return (index, text)
                }
            }
            for _ in 0..<maximumConcurrentRequests { addNext() }
            while let (index, text) = try await group.next() {
                texts[index] = text
                addNext()
            }
        }

        var segments: [TranscribedSegment] = []
        for (chunk, text) in zip(chunks, texts) {
            let trimmed = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            segments.append(TranscribedSegment(text: trimmed, start: chunk.start, end: chunk.end, alignment: .appChunk))
        }
        return TranscriptionOutput(provider: .openAI, model: Self.model, locale: nil, segments: segments)
    }

    private func transcribeChunk(_ chunk: SpeechChunk, index: Int, of url: URL, apiKey: String) async throws -> String {
        let pcm = try await RecordedAudioReader.monoPCM16(from: url, start: chunk.start, end: chunk.end)
        let wav = WAVEncoder.encode(samples: pcm.samples, sampleRate: pcm.sampleRate)
        let request = Self.makeRequest(wav: wav, fileName: "chunk-\(index).wav", apiKey: apiKey)

        let (data, response) = try await httpClient.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw OpenAITranscriptionError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            Self.logger.error("Transcription request failed with HTTP \(http.statusCode, privacy: .public)")
            if http.statusCode == 401 { throw OpenAITranscriptionError.rejectedAPIKey }
            let message = (try? JSONDecoder().decode(ErrorEnvelope.self, from: data))?.error.message
            throw OpenAITranscriptionError.httpError(status: http.statusCode, message: message)
        }
        guard let body = try? JSONDecoder().decode(TranscriptionBody.self, from: data) else {
            throw OpenAITranscriptionError.invalidResponse
        }
        return body.text
    }

    static func makeRequest(wav: Data, fileName: String, apiKey: String, boundary: String = "VideoPrompt-\(UUID().uuidString)") -> URLRequest {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        var body = Data()
        func appendField(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\n".utf8))
            body.append(Data("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".utf8))
            body.append(Data("\(value)\r\n".utf8))
        }
        appendField("model", model)
        appendField("response_format", "json")
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"\(fileName)\"\r\n".utf8))
        body.append(Data("Content-Type: audio/wav\r\n\r\n".utf8))
        body.append(wav)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        request.httpBody = body
        return request
    }

    private struct TranscriptionBody: Decodable {
        var text: String
    }

    private struct ErrorEnvelope: Decodable {
        struct Detail: Decodable { var message: String? }
        var error: Detail
    }
}
