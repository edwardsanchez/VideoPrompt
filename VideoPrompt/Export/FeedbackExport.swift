import Foundation

/// The JSON handoff file for a coding agent: one per feedback recording.
///
/// Keys are sorted in the encoded file, so the same capture always produces the same bytes.
nonisolated struct FeedbackExport: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 4

    var schemaVersion: Int
    var generator: String
    var exportedAt: Date
    var notes: [String]
    var source: Source
    var recording: Recording
    var transcript: [TranscriptSegment]
    var marks: [Mark]
    /// Everything on screen from the start of the recording to its end, in order, including
    /// stretches where nobody was talking.
    var navigation: [SourceSpan]
    /// What the person typed about the whole image.
    var writtenNote: WrittenNote? = nil

    /// Text the person typed.
    struct WrittenNote: Codable, Equatable, Sendable {
        var text: String
        /// How much had been recorded when the text was last edited.
        var audioTimeSeconds: Double
    }

    struct Source: Codable, Equatable, Sendable {
        /// Image or video. Missing in feedback files created before still-image support.
        var mediaType: String? = nil
        var fileName: String
        var path: String
        var durationSeconds: Double
        var duration: String
        /// Number of frames in presentation order, derived from the media's sample timestamps.
        var frameCount: Int?
        var width: Int
        var height: Int
    }

    struct Recording: Codable, Equatable, Sendable {
        var startedAt: Date
        var durationSeconds: Double
        /// The speech recognition locale or language, such as `en-US`.
        var locale: String?
        /// The speech engine, such as `Apple Speech` or `ElevenLabs scribe_v3`.
        var transcriber: String?
    }

    /// A position in the source video.
    struct SourcePosition: Codable, Equatable, Sendable {
        var seconds: Double
        /// `HH:MM:SS.mmm`
        var timestamp: String
        /// One-based frame number, or `null` if the frame index couldn't be built.
        var frame: Int?
    }

    /// A continuous stretch of the source on screen during part of the recording.
    struct SourceSpan: Codable, Equatable, Sendable {
        var audioStartSeconds: Double
        var audioEndSeconds: Double
        var start: SourcePosition
        var end: SourcePosition
    }

    struct TranscriptSegment: Codable, Equatable, Sendable {
        var index: Int
        var text: String
        var audioStartSeconds: Double
        var audioEndSeconds: Double
        /// Source locations in the order they were visited while this segment was spoken.
        var sourceSpans: [SourceSpan]
        /// The segment's words with their timing. Empty when the engine didn't time words.
        var words: [Word]
    }

    struct Word: Codable, Equatable, Sendable {
        var text: String
        var audioStartSeconds: Double
        var audioEndSeconds: Double
        /// From 0 to 1, when the speech engine reports it.
        var confidence: Double?
    }

    struct Point: Codable, Equatable, Sendable {
        var x: Double
        var y: Double
    }

    struct Rectangle: Codable, Equatable, Sendable {
        var x: Double
        var y: Double
        var width: Double
        var height: Double
    }

    struct Mark: Codable, Equatable, Sendable {
        var index: Int
        /// The number shown in the app, from 1. Images only.
        var number: Int?
        /// `point` or `rectangle`.
        var kind: String
        /// Missing for a mark made while the microphone was off.
        var audioTimeSeconds: Double?
        var source: SourcePosition
        var point: Point?
        var rectangle: Rectangle?
        var note: WrittenNote?
    }

    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    func encoded() throws -> Data {
        try Self.encoder().encode(self)
    }
}
