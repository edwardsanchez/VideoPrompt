import Foundation
import Testing
@testable import VideoPrompt

/// Records requests and answers each one with a canned response.
actor StubHTTPClient: HTTPClient {
    typealias Responder = @Sendable (URLRequest) throws -> (Int, Data)

    private let responder: Responder
    private let delay: Duration
    private(set) var requests: [URLRequest] = []
    private(set) var maximumInFlight = 0
    private var inFlight = 0

    init(delay: Duration = .zero, responder: @escaping Responder) {
        self.delay = delay
        self.responder = responder
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        requests.append(request)
        inFlight += 1
        maximumInFlight = max(maximumInFlight, inFlight)
        defer { inFlight -= 1 }
        if delay > .zero { try await Task.sleep(for: delay) }
        let (status, body) = try responder(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        return (body, response)
    }
}

private func bodyText(of request: URLRequest) -> String {
    String(decoding: request.httpBody ?? Data(), as: Unicode.ASCII.self)
}

/// The chunk index from the uploaded file name, `chunk-N.wav`.
private func chunkIndex(of request: URLRequest) -> Int? {
    let body = bodyText(of: request)
    guard let range = body.range(of: #"filename="chunk-(\d+)\.wav""#, options: .regularExpression) else { return nil }
    return Int(body[range].filter(\.isNumber))
}

private func json(_ object: [String: Any]) -> Data {
    try! JSONSerialization.data(withJSONObject: object)
}

struct OpenAITranscriptionServiceTests {
    @Test func uploadsEachChunkAndKeepsRecordingOrder() async throws {
        let audio = try TranscriptionTestAudio()
        let bursts: [ClosedRange<Double>] = [1.0...2.0, 4.0...5.0, 7.0...8.0, 10.0...11.0, 13.0...14.0, 16.0...17.0]
        let recording = try audio.recording(duration: 18, bursts: bursts)
        let client = StubHTTPClient(delay: .milliseconds(30)) { request in
            let index = chunkIndex(of: request) ?? -1
            return (200, json(["text": " Chunk \(index) ", "languages": [["code": "en"]]]))
        }
        let service = OpenAITranscriptionService(apiKey: "sk-test", httpClient: client)

        let output = try await service.transcribe(recording)

        #expect(output.provider == .openAI)
        #expect(output.model == "gpt-transcribe")
        #expect(output.segments.map(\.text) == (0..<6).map { "Chunk \($0)" })
        #expect(output.segments.allSatisfy { $0.alignment == .appChunk })
        for (segment, burst) in zip(output.segments, bursts) {
            #expect(abs(segment.start - (burst.lowerBound - 0.2)) <= 0.05)
            #expect(abs(segment.end - (burst.upperBound + 0.2)) <= 0.05)
        }
        #expect(await client.requests.count == 6)
        let maximumInFlight = await client.maximumInFlight
        #expect(maximumInFlight <= 4)
        #expect(maximumInFlight > 1)
    }

    @Test func requestIsAuthorizedMultipartWithModelAndWAVFile() async throws {
        let audio = try TranscriptionTestAudio()
        let recording = try audio.recording(duration: 3, bursts: [1.0...2.0])
        let client = StubHTTPClient { _ in (200, json(["text": "Hello."])) }

        _ = try await OpenAITranscriptionService(apiKey: "sk-test", httpClient: client).transcribe(recording)

        let request = try #require(await client.requests.first)
        #expect(request.url == URL(string: "https://api.openai.com/v1/audio/transcriptions"))
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test")
        let contentType = try #require(request.value(forHTTPHeaderField: "Content-Type"))
        #expect(contentType.hasPrefix("multipart/form-data; boundary="))
        let boundary = String(contentType.dropFirst("multipart/form-data; boundary=".count))

        let body = bodyText(of: request)
        #expect(body.hasPrefix("--\(boundary)\r\n"))
        #expect(body.hasSuffix("\r\n--\(boundary)--\r\n"))
        #expect(body.contains("Content-Disposition: form-data; name=\"model\"\r\n\r\ngpt-transcribe\r\n"))
        #expect(body.contains("Content-Disposition: form-data; name=\"response_format\"\r\n\r\njson\r\n"))
        #expect(body.contains("Content-Disposition: form-data; name=\"file\"; filename=\"chunk-0.wav\"\r\nContent-Type: audio/wav\r\n\r\nRIFF"))
        #expect(body.contains("WAVEfmt "))

        // The uploaded clip covers the padded chunk, 0.8–2.2 s at 16 kHz.
        let data = try #require(request.httpBody)
        let riff = try #require(data.range(of: Data("RIFF".utf8)))
        let dataLength = data.littleEndian(UInt32.self, at: riff.lowerBound - data.startIndex + 40)
        #expect(abs(Int(dataLength) - 22_400 * 2) <= 2 * 16_000 / 10)
    }

    @Test func emptyTextsAreSkipped() async throws {
        let audio = try TranscriptionTestAudio()
        let recording = try audio.recording(duration: 6, bursts: [1.0...2.0, 4.0...5.0])
        let client = StubHTTPClient { request in
            (200, json(["text": chunkIndex(of: request) == 0 ? "  " : "Second"]))
        }

        let output = try await OpenAITranscriptionService(apiKey: "sk-test", httpClient: client).transcribe(recording)

        #expect(output.segments.map(\.text) == ["Second"])
        #expect(abs(output.segments[0].start - 3.8) <= 0.05)
    }

    @Test func silentRecordingMakesNoRequests() async throws {
        let audio = try TranscriptionTestAudio()
        let recording = try audio.recording(duration: 3, bursts: [])
        let client = StubHTTPClient { _ in (200, json(["text": "unexpected"])) }

        let output = try await OpenAITranscriptionService(apiKey: "sk-test", httpClient: client).transcribe(recording)

        #expect(output.segments.isEmpty)
        #expect(await client.requests.isEmpty)
    }

    @Test func missingKeyThrowsBeforeUploading() async throws {
        let audio = try TranscriptionTestAudio()
        let recording = try audio.recording(duration: 3, bursts: [1.0...2.0])
        let client = StubHTTPClient { _ in (200, json(["text": "unexpected"])) }

        await #expect(throws: OpenAITranscriptionError.missingAPIKey) {
            try await OpenAITranscriptionService(apiKey: "  ", httpClient: client).transcribe(recording)
        }
        #expect(await client.requests.isEmpty)
    }

    @Test func unauthorizedMapsToRejectedKey() async throws {
        let audio = try TranscriptionTestAudio()
        let recording = try audio.recording(duration: 3, bursts: [1.0...2.0])
        let client = StubHTTPClient { _ in (401, json(["error": ["message": "Incorrect API key provided"]])) }

        await #expect(throws: OpenAITranscriptionError.rejectedAPIKey) {
            try await OpenAITranscriptionService(apiKey: "sk-bad", httpClient: client).transcribe(recording)
        }
    }

    @Test func httpErrorCarriesServerMessage() async throws {
        let audio = try TranscriptionTestAudio()
        let recording = try audio.recording(duration: 3, bursts: [1.0...2.0])
        let client = StubHTTPClient { _ in (429, json(["error": ["message": "Rate limit reached", "type": "requests"]])) }

        await #expect(throws: OpenAITranscriptionError.httpError(status: 429, message: "Rate limit reached")) {
            try await OpenAITranscriptionService(apiKey: "sk-test", httpClient: client).transcribe(recording)
        }
        #expect(OpenAITranscriptionError.httpError(status: 429, message: "Rate limit reached").localizedDescription.contains("Rate limit reached"))
    }

    @Test func httpErrorWithoutJSONHasNoMessage() async throws {
        let audio = try TranscriptionTestAudio()
        let recording = try audio.recording(duration: 3, bursts: [1.0...2.0])
        let client = StubHTTPClient { _ in (502, Data("<html>Bad gateway</html>".utf8)) }

        await #expect(throws: OpenAITranscriptionError.httpError(status: 502, message: nil)) {
            try await OpenAITranscriptionService(apiKey: "sk-test", httpClient: client).transcribe(recording)
        }
    }

    @Test func malformedSuccessIsInvalidResponse() async throws {
        let audio = try TranscriptionTestAudio()
        let recording = try audio.recording(duration: 3, bursts: [1.0...2.0])
        let client = StubHTTPClient { _ in (200, json(["transcript": "wrong shape"])) }

        await #expect(throws: OpenAITranscriptionError.invalidResponse) {
            try await OpenAITranscriptionService(apiKey: "sk-test", httpClient: client).transcribe(recording)
        }
    }
}
