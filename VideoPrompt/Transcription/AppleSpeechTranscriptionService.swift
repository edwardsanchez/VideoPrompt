import AVFoundation
import CoreMedia
import Foundation
import OSLog
import Speech

/// A run of recognized text, with its audio time range when the engine reported one.
nonisolated struct SpeechRecognitionRun: Sendable, Equatable {
    var text: String
    var start: Double?
    var end: Double?

    init(text: String, start: Double? = nil, end: Double? = nil) {
        self.text = text
        self.start = start
        self.end = end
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
            "Apple Speech doesn’t support the language \(identifier). Choose OpenAI in Settings, or change the system language."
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
    private let engine: any SpeechRecognitionEngine

    init(locale: Locale = .current, engine: any SpeechRecognitionEngine = SpeechAnalyzerEngine()) {
        self.locale = locale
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

        let segments = Self.segments(from: results)
        Self.logger.debug("Recognized \(segments.count, privacy: .public) segments")
        return TranscriptionOutput(provider: .appleSpeech, model: nil, locale: identifier, segments: segments)
    }

    private static let sentenceTerminators: Set<Character> = [".", "?", "!", "…", "。", "？", "！"]

    /// Converts engine results into sentence-sized segments in recording order.
    ///
    /// Sentence times come from the runs' audio time ranges. A result without any timed runs
    /// becomes one segment spanning the result's range.
    static func segments(from results: [SpeechRecognitionResult]) -> [TranscribedSegment] {
        var segments: [TranscribedSegment] = []
        for result in results.sorted(by: { $0.start < $1.start }) {
            let hasRunTimes = result.runs.contains { $0.start != nil && $0.end != nil }
            guard hasRunTimes else {
                appendSegment(text: result.text, start: result.start, end: result.end, to: &segments)
                continue
            }

            var text = ""
            var start: Double?
            var end: Double?
            func flush() {
                appendSegment(text: text, start: start ?? result.start, end: end ?? result.end, to: &segments)
                text = ""
                start = nil
                end = nil
            }

            for run in result.runs {
                for piece in sentencePieces(of: run.text) {
                    text += piece
                    if let runStart = run.start, let runEnd = run.end {
                        start = min(start ?? runStart, runStart)
                        end = max(end ?? runEnd, runEnd)
                    }
                    if endsSentence(piece) { flush() }
                }
            }
            flush()
        }
        return segments
    }

    /// Splits text after each sentence terminator, keeping terminators and trailing spaces with their sentence.
    private static func sentencePieces(of text: String) -> [String] {
        var pieces: [String] = []
        var current = ""
        var sawTerminator = false
        for character in text {
            if sawTerminator, !character.isWhitespace, !sentenceTerminators.contains(character) {
                pieces.append(current)
                current = ""
                sawTerminator = false
            }
            current.append(character)
            if sentenceTerminators.contains(character) { sawTerminator = true }
        }
        if !current.isEmpty { pieces.append(current) }
        return pieces
    }

    private static func endsSentence(_ piece: String) -> Bool {
        guard let last = piece.trimmingCharacters(in: .whitespacesAndNewlines).last else { return false }
        return sentenceTerminators.contains(last)
    }

    private static func appendSegment(text: String, start: Double, end: Double, to segments: inout [TranscribedSegment]) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        segments.append(TranscribedSegment(text: trimmed, start: start, end: max(start, end), alignment: .providerSegment))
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
        SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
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
            return SpeechRecognitionRun(text: runText, start: range.flatMap { seconds($0.start) }, end: range.flatMap { seconds($0.end) })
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
