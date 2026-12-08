import Foundation
import Testing
@testable import VideoPrompt

private struct StubSpeechEngine: SpeechRecognitionEngine {
    struct Failure: Error {}

    var available = true
    var supported: Locale? = Locale(identifier: "en-US")
    var assetsFail = false
    var recognitionFails = false
    var results: [SpeechRecognitionResult] = []

    var isAvailable: Bool { get async { available } }

    func supportedLocale(equivalentTo locale: Locale) async -> Locale? { supported }

    func prepareAssets(for locale: Locale) async throws {
        if assetsFail { throw Failure() }
    }

    func recognize(fileAt url: URL, locale: Locale) async throws -> [SpeechRecognitionResult] {
        if recognitionFails { throw Failure() }
        return results
    }
}

struct AppleSpeechSegmentConversionTests {
    private typealias Run = SpeechRecognitionRun

    @Test func splitsResultIntoSentencesUsingRunTimes() {
        let result = SpeechRecognitionResult(start: 1.0, end: 6.0, runs: [
            Run(text: "Make", start: 1.0, end: 1.3),
            Run(text: " the", start: 1.3, end: 1.5),
            Run(text: " logo", start: 1.5, end: 1.9),
            Run(text: " bigger.", start: 1.9, end: 2.4),
            Run(text: " Why", start: 3.0, end: 3.2),
            Run(text: " is", start: 3.2, end: 3.4),
            Run(text: " this", start: 3.4, end: 3.6),
            Run(text: " blue?", start: 3.6, end: 4.0),
            Run(text: " Fix", start: 4.5, end: 4.8),
            Run(text: " it", start: 4.8, end: 5.1),
        ])

        let segments = AppleSpeechTranscriptionService.segments(from: [result])

        #expect(segments == [
            TranscribedSegment(text: "Make the logo bigger.", start: 1.0, end: 2.4, alignment: .providerSegment),
            TranscribedSegment(text: "Why is this blue?", start: 3.0, end: 4.0, alignment: .providerSegment),
            TranscribedSegment(text: "Fix it", start: 4.5, end: 5.1, alignment: .providerSegment),
        ])
    }

    @Test func splitsSentencesInsideOneRun() {
        let result = SpeechRecognitionResult(start: 0, end: 3, runs: [
            Run(text: "Okay. Next", start: 0.5, end: 1.5),
            Run(text: " shot!", start: 1.5, end: 2.0),
        ])

        let segments = AppleSpeechTranscriptionService.segments(from: [result])

        #expect(segments.map(\.text) == ["Okay.", "Next shot!"])
        #expect(segments.map(\.start) == [0.5, 0.5])
        #expect(segments.map(\.end) == [1.5, 2.0])
    }

    @Test func untimedResultFallsBackToResultRange() {
        let result = SpeechRecognitionResult(start: 2, end: 5, runs: [Run(text: "One. Two.")])

        let segments = AppleSpeechTranscriptionService.segments(from: [result])

        #expect(segments == [TranscribedSegment(text: "One. Two.", start: 2, end: 5, alignment: .providerSegment)])
    }

    @Test func untimedRunsInsideATimedSentenceUseTimedNeighbors() {
        let result = SpeechRecognitionResult(start: 0, end: 4, runs: [
            Run(text: "Hello", start: 1, end: 1.5),
            Run(text: " "),
            Run(text: "there.", start: 1.6, end: 2),
            Run(text: " Um"),
        ])

        let segments = AppleSpeechTranscriptionService.segments(from: [result])

        #expect(segments == [
            TranscribedSegment(text: "Hello there.", start: 1, end: 2, alignment: .providerSegment),
            TranscribedSegment(text: "Um", start: 0, end: 4, alignment: .providerSegment),
        ])
    }

    @Test func dropsEmptyResultsAndSortsByStart() {
        let results = [
            SpeechRecognitionResult(start: 5, end: 6, runs: [Run(text: "Later.", start: 5, end: 6)]),
            SpeechRecognitionResult(start: 3, end: 4, runs: [Run(text: "  ", start: 3, end: 4)]),
            SpeechRecognitionResult(start: 1, end: 2, runs: []),
            SpeechRecognitionResult(start: 0, end: 1, runs: [Run(text: "First.", start: 0.1, end: 0.9)]),
        ]

        let segments = AppleSpeechTranscriptionService.segments(from: results)

        #expect(segments.map(\.text) == ["First.", "Later."])
    }
}

struct AppleSpeechTranscriptionServiceTests {
    private let recording = RecordedAudio(url: URL(filePath: "/nonexistent/recording.wav"), duration: 4)

    @Test func returnsSegmentsWithResolvedLocale() async throws {
        let engine = StubSpeechEngine(results: [
            SpeechRecognitionResult(start: 0, end: 2, runs: [
                SpeechRecognitionRun(text: "Looks", start: 0.2, end: 0.6),
                SpeechRecognitionRun(text: " good.", start: 0.6, end: 1.1),
            ]),
        ])
        let service = AppleSpeechTranscriptionService(locale: Locale(identifier: "en_US"), engine: engine)

        let output = try await service.transcribe(recording)

        #expect(output == TranscriptionOutput(
            provider: .appleSpeech,
            model: nil,
            locale: "en-US",
            segments: [TranscribedSegment(text: "Looks good.", start: 0.2, end: 1.1, alignment: .providerSegment)]
        ))
    }

    @Test func unavailableSpeechThrows() async {
        let service = AppleSpeechTranscriptionService(engine: StubSpeechEngine(available: false))
        await #expect(throws: AppleSpeechTranscriptionError.speechUnavailable) {
            try await service.transcribe(recording)
        }
    }

    @Test func unsupportedLocaleThrows() async {
        let service = AppleSpeechTranscriptionService(locale: Locale(identifier: "tlh"), engine: StubSpeechEngine(supported: nil))
        await #expect(throws: AppleSpeechTranscriptionError.unsupportedLocale("tlh")) {
            try await service.transcribe(recording)
        }
    }

    @Test func assetFailureThrowsAssetsUnavailable() async {
        let service = AppleSpeechTranscriptionService(engine: StubSpeechEngine(assetsFail: true))
        await #expect(throws: AppleSpeechTranscriptionError.assetsUnavailable("en-US")) {
            try await service.transcribe(recording)
        }
    }

    @Test func engineErrorThrowsEngineFailure() async {
        let service = AppleSpeechTranscriptionService(engine: StubSpeechEngine(recognitionFails: true))
        await #expect(throws: AppleSpeechTranscriptionError.engineFailure) {
            try await service.transcribe(recording)
        }
    }
}
