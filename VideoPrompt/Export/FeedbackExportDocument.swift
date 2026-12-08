import Foundation
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// The encoded feedback JSON, handed to the native Save dialog.
@Observable
final class FeedbackExportDocument: WritableDocument {
    static let writableContentTypes: [UTType] = [.json]

    let data: Data

    init(data: Data) {
        self.data = data
    }

    nonisolated func writer(configuration: sending WriteConfiguration) -> sending Writer {
        Writer()
    }

    func snapshot(contentType: UTType) async throws -> sending Data {
        data
    }

    nonisolated struct Writer: DocumentWriter {
        @concurrent
        func write(snapshot: sending Data, to destination: sending URL, previous: sending Data?, progress: consuming Subprogress) async throws {
            try snapshot.write(to: destination, options: .atomic)
        }
    }
}
