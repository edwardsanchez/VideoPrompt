import AVFoundation
import CoreMedia
import Foundation
import OSLog
import Speech

/// A run of recognized text, usually one word, with its audio time range and confidence when
/// the engine reported them.
nonisolated struct SpeechRecognitionRun: Sendable, Equatable {
    var text: String
    var start: Double?
    var end: Double?
    var confidence: Double?

    init(text: String, start: Double? = nil, end: Double? = nil, confidence: Double? = nil) {
        self.text = text
        self.start = start
        self.end = end
        self.confidence = confidence
    }
}

/// One final result from a speech engine, in seconds since the recording started.
nonisolated struct SpeechRecognitionResult: Sendable, Equatable {
    var start: Double
    var end: Double
    var runs: [SpeechRecognitionRun]

    var text: String { runs.map(\.text).joined() }
}

/// The Speech framework calls behind `AppleSpeechTranscriptionService`, injectable for tests.
nonisolated protocol SpeechRecognitionEngine: Sendable {
    var isAvailable: Bool { get async }
    func supportedLocale(equivalentTo locale: Locale) async -> Locale?
    /// Makes sure recognition assets for `locale` are installed, downloading them if needed.
    func prepareAssets(for locale: Locale) async throws
    /// Final results for the recording, in recording order.
    func recognize(fileAt url: URL, locale: Locale) async throws -> [SpeechRecognitionResult]
}

nonisolated enum AppleSpeechTranscriptionError: LocalizedError, Equatable {
    case speechUnavailable
    case unsupportedLocale(String)
    case assetsUnavailable(String)
    case engineFailure

    var errorDescription: String? {
        switch self {
        case .speechUnavailable:
            "On-device speech recognition isn’t available on this Mac."
        case .unsupportedLocale(let identifier):
            "Apple Speech doesn’t support the language \(identifier). Change the system language to one it supports and try again."
        case .assetsUnavailable(let identifier):
            "The speech model for \(identifier) couldn’t be installed. Check your internet connection and try again."
        case .engineFailure:
            "Apple Speech couldn’t transcribe the recording."
        }
    }
}

/// Transcribes recordings on this Mac with `SpeechAnalyzer` and `SpeechTranscriber`.
nonisolated struct AppleSpeechTranscriptionService: TranscriptionService {
    private static let logger = Logger(subsystem: "app.amorfati.VideoPrompt", category: "AppleSpeechTranscription")

    private let locale: Locale
    private let vocabulary: Vocabulary
    private let engine: any SpeechRecognitionEngine

    init(locale: Locale = .current, vocabulary: Vocabulary = Vocabulary(), engine: any SpeechRecognitionEngine = SpeechAnalyzerEngine()) {
        self.locale = locale
        self.vocabulary = vocabulary
        self.engine = engine
    }

    @concurrent
    func transcribe(_ audio: RecordedAudio) async throws -> TranscriptionOutput {
        guard await engine.isAvailable else { throw AppleSpeechTranscriptionError.speechUnavailable }
        guard let resolved = await engine.supportedLocale(equivalentTo: locale) else {
            throw AppleSpeechTranscriptionError.unsupportedLocale(locale.identifier(.bcp47))
        }
        let identifier = resolved.identifier(.bcp47)

        do {
            try await engine.prepareAssets(for: resolved)
        } catch let error as AppleSpeechTranscriptionError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw AppleSpeechTranscriptionError.assetsUnavailable(identifier)
        }

        let results: [SpeechRecognitionResult]
        do {
            results = try await engine.recognize(fileAt: audio.url, locale: resolved)
        } catch let error as AppleSpeechTranscriptionError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            Self.logger.error("Speech recognition failed: \(String(describing: type(of: error)), privacy: .public)")
            throw AppleSpeechTranscriptionError.engineFailure
        }

        let segments = Self.segments(from: results, vocabulary: vocabulary)
        Self.logger.debug("Recognized \(segments.count, privacy: .public) segments")
        return TranscriptionOutput(transcriber: Self.transcriberName, locale: identifier, segments: segments)
    }

    static let transcriberName = "Apple Speech"

    /// Converts engine results into sentence-sized segments in recording order, with word timing.
    ///
    /// A result without any timed runs becomes one segment spanning the result's range, without
    /// words. An untimed run inside a timed result takes the time where the previous run ended.
    static func segments(from results: [SpeechRecognitionResult], vocabulary: Vocabulary = Vocabulary()) -> [TranscribedSegment] {
        var segments: [TranscribedSegment] = []
        for result in results.sorted(by: { $0.start < $1.start }) {
            let hasRunTimes = result.runs.contains { $0.start != nil && $0.end != nil }
            guard hasRunTimes else {
                let text = vocabulary.correct(result.text).trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    segments.append(TranscribedSegment(text: text, start: result.start, end: max(result.start, result.end)))
                }
                continue
            }

            var tokens: [TimedToken] = []
            var lastEnd = result.start
            for run in result.runs {
                let start = run.start ?? lastEnd
                let end = max(start, run.end ?? start)
                lastEnd = end
                for piece in sentencePieces(of: run.text) {
                    tokens.append(TimedToken(text: piece, start: start, end: end, confidence: run.confidence))
                }
            }
            segments += SentenceBuilder.segments(from: tokens, vocabulary: vocabulary)
        }
        return segments
    }

    /// Splits text after each sentence terminator, keeping terminators and trailing spaces with their sentence.
    private static func sentencePieces(of text: String) -> [String] {
        var pieces: [String] = []
        var current = ""
        var sawTerminator = false
        for character in text {
            if sawTerminator, !character.isWhitespace, !SentenceBuilder.sentenceTerminators.contains(character) {
                pieces.append(current)
                current = ""
                sawTerminator = false
            }
            current.append(character)
            if SentenceBuilder.sentenceTerminators.contains(character) { sawTerminator = true }
        }
        if !current.isEmpty { pieces.append(current) }
        return pieces
    }
}

/// The production engine, backed by `SpeechAnalyzer` and `SpeechTranscriber`.
nonisolated struct SpeechAnalyzerEngine: SpeechRecognitionEngine {
    var isAvailable: Bool {
        get async { SpeechTranscriber.isAvailable }
    }

    func supportedLocale(equivalentTo locale: Locale) async -> Locale? {
        await SpeechTranscriber.supportedLocale(equivalentTo: locale)
    }

    @concurrent
    func prepareAssets(for locale: Locale) async throws {
        let modules: [any SpeechModule] = [Self.makeTranscriber(locale: locale)]
        if await AssetInventory.status(forModules: modules) == .installed { return }
        if let request = try await AssetInventory.assetInstallationRequest(supporting: modules) {
            try await request.downloadAndInstall()
        }
        guard await AssetInventory.status(forModules: modules) == .installed else {
            throw AppleSpeechTranscriptionError.assetsUnavailable(locale.identifier(.bcp47))
        }
    }

    @concurrent
    func recognize(fileAt url: URL, locale: Locale) async throws -> [SpeechRecognitionResult] {
        let transcriber = Self.makeTranscriber(locale: locale)
        let results = transcriber.results
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let audioFile = try AVAudioFile(forReading: url)

        async let collected = Self.collect(results)
        do {
            if let lastSample = try await analyzer.analyzeSequence(from: audioFile) {
                try await analyzer.finalizeAndFinish(through: lastSample)
            } else {
                await analyzer.cancelAndFinishNow()
            }
        } catch {
            await analyzer.cancelAndFinishNow()
            throw error
        }
        return try await collected
    }

    private static func makeTranscriber(locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange, .transcriptionConfidence])
    }

    private static func collect(_ results: SpeechTranscriber.Results) async throws -> [SpeechRecognitionResult] {
        var collected: [SpeechRecognitionResult] = []
        for try await result in results where result.isFinal {
            collected.append(recognitionResult(from: result))
        }
        return collected
    }

    private static func recognitionResult(from result: SpeechTranscriber.Result) -> SpeechRecognitionResult {
        let text = result.text
        let runs = text.runs.map { run in
            let runText = String(text[run.range].characters)
            let range = run[AttributeScopes.SpeechAttributes.TimeRangeAttribute.self]
            let confidence = run[AttributeScopes.SpeechAttributes.ConfidenceAttribute.self]
            return SpeechRecognitionRun(
                text: runText,
                start: range.flatMap { seconds($0.start) },
                end: range.flatMap { seconds($0.end) },
                confidence: confidence
            )
        }
        return SpeechRecognitionResult(
            start: seconds(result.range.start) ?? 0,
            end: seconds(result.range.end) ?? seconds(result.range.start) ?? 0,
            runs: runs
        )
    }

    private static func seconds(_ time: CMTime) -> Double? {
        guard time.isNumeric else { return nil }
        return time.seconds
    }
}
