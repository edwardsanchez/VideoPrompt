import Foundation

/// A finished microphone recording on disk, owned by the app until the capture is saved or discarded.
nonisolated struct RecordedAudio: Sendable, Equatable {
    var url: URL
    /// Length of the recording in seconds.
    var duration: Double
}

/// How precisely a transcript segment's audio times were measured.
nonisolated enum TranscriptAlignment: String, Sendable, Codable, Equatable {
    /// Times reported by the speech engine for this segment.
    case providerSegment = "provider-segment"
    /// Times of an app-recorded speech chunk; the provider returned text only.
    case appChunk = "app-chunk"
}

/// Text spoken between two points in the feedback recording.
nonisolated struct TranscribedSegment: Sendable, Equatable {
    var text: String
    /// Seconds since the feedback recording started.
    var start: Double
    var end: Double
    var alignment: TranscriptAlignment
}

nonisolated enum TranscriptionProviderKind: String, Sendable, Codable, CaseIterable, Identifiable {
    case appleSpeech = "apple-speech"
    case openAI = "openai"

    var id: Self { self }

    var title: String {
        switch self {
        case .appleSpeech: "Apple Speech (on device)"
        case .openAI: "OpenAI"
        }
    }

    /// The `UserDefaults` key for the selected provider.
    static let defaultsKey = "transcriptionProvider"
}

nonisolated struct TranscriptionOutput: Sendable, Equatable {
    var provider: TranscriptionProviderKind
    /// The provider's model identifier, when it has one.
    var model: String?
    /// The locale identifier used for recognition, when known.
    var locale: String?
    /// Segments in recording order.
    var segments: [TranscribedSegment]
}

/// Turns a finished recording into timed transcript segments.
protocol TranscriptionService: Sendable {
    func transcribe(_ audio: RecordedAudio) async throws -> TranscriptionOutput
}

/// Creates the transcription service selected in Settings at the moment a recording is finalized.
protocol TranscriptionServiceFactory: Sendable {
    @MainActor func makeService() throws -> any TranscriptionService
}
