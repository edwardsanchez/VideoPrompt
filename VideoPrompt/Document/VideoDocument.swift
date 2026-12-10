import AVFoundation
import Foundation
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// A read-only video opened from disk. The app never writes to the source file.
@Observable
final class VideoDocument: ReadableDocument {
    static let readableContentTypes: [UTType] = [.movie, .png, .jpeg]

    let configuration: URLDocumentConfiguration
    private(set) var metadata: VideoMetadata?

    init(configuration: URLDocumentConfiguration) {
        self.configuration = configuration
    }

    /// The playable source, available once the file has been validated.
    var source: VideoSource? {
        guard let metadata, let url = configuration.fileURL else { return nil }
        return VideoSource(url: url, metadata: metadata)
    }

    nonisolated func reader(configuration: sending ReadConfiguration) -> sending Reader {
        Reader()
    }

    func apply(snapshot: sending VideoMetadata, previous: sending VideoMetadata?) async throws {
        metadata = snapshot
    }

    nonisolated struct Reader: DocumentReader {
        @concurrent
        func read(from source: sending URL, progress: consuming Subprogress) async throws -> sending VideoMetadata {
            try await VideoMetadata.load(from: source)
        }
    }
}
