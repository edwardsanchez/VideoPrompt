import Foundation

/// The JSON handoff file for a coding agent: one per feedback recording.
///
/// Field order is preserved in the encoded file so it reads top to bottom: source, recording,
/// transcript, then marks.
nonisolated struct FeedbackExport: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1

    var schemaVersion: Int
    var generator: String
    var exportedAt: Date
    var notes: [String]
    var source: Source
    var recording: Recording
    var transcript: [TranscriptSegment]
    var marks: [Mark]

    struct Source: Codable, Equatable, Sendable {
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
        var transcriptionProvider: String
        var transcriptionModel: String?
        var locale: String?
        /// `provider-segment` when the speech engine reported timing for each segment,
        /// `app-chunk` when the app timed bounded speech chunks and the provider returned text only.
        var alignment: String
    }

    /// A position in the source video.
    struct SourcePosition: Codable, Equatable, Sendable {
        var seconds: Double
        /// `HH:MM:SS.mmm`
        var timestamp: String
        /// One-based frame number, or `null` if the frame index couldn't be built.
        var frame: Int?
    }

    /// A continuous stretch of the source watched while a segment was spoken.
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
        var alignment: String
        /// Source locations in the order they were visited while this segment was spoken.
        var sourceSpans: [SourceSpan]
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

    struct Arrow: Codable, Equatable, Sendable {
        var origin: Point
        var destination: Point
    }

    struct Mark: Codable, Equatable, Sendable {
        var index: Int
        /// `point`, `rectangle`, or `arrow`.
        var kind: String
        var audioTimeSeconds: Double
        var source: SourcePosition
        var point: Point?
        var rectangle: Rectangle?
        var arrow: Arrow?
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
