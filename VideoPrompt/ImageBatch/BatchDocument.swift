import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// A separate document type lets macOS reopen a review.
@MainActor @Observable
final class BatchDocument: ReadableDocument {
    static let readableContentTypes = [UTType(exportedAs: "app.amorfati.videoprompt.image-batch")]
    private(set) var model: ImageBatchModel?
    nonisolated let root: URL

    init(root: URL) {
        self.root = root
    }

    nonisolated func reader(configuration: sending ReadConfiguration) -> sending Reader {
        Reader(root: root)
    }

    nonisolated struct Reader: DocumentReader {
        let root: URL

        @concurrent
        func read(from source: sending URL, progress: consuming Subprogress) async throws -> sending BatchSnapshot {
            try await BatchStore.open(source, in: root)
        }
    }

    func apply(snapshot: sending BatchSnapshot, previous: sending BatchSnapshot?) async throws {
        model?.close()
        model = ImageBatchModel(snapshot: snapshot, makeRecorder: AppDependencies.makeRecorder(destination:),
                                factory: AppDependencies.makeTranscriptionFactory())
    }
}

struct OpenBatchCommands: Commands {
    @Environment(\.openDocument) private var openDocument

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("Open Image Batch…") {
                Task { await openBatch() }
            }
        }
    }

    private func openBatch() async {
        let panel = NSOpenPanel()
        panel.title = "Open Image Batch"
        panel.allowedContentTypes = [.png, .jpeg]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        guard await panel.begin() == .OK else { return }
        do {
            let document = try await BatchStore.create(urls: panel.urls, in: AppDependencies.batchDirectory)
            try await openDocument(at: document)
        } catch {
            NSAlert(error: error).runModal()
        }
    }
}

extension FocusedValues {
    @Entry var imageBatch: ImageBatchModel?
}

struct BatchFeedbackCommands: View {
    let model: ImageBatchModel

    var body: some View {
        Button(model.recordTitle, action: model.toggleRecording)
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .disabled(!model.canRecord)
        Button("Retry Transcription", action: model.retryTranscription)
            .disabled(model.transcriptionError == nil)
        if !model.isSingleImage {
            Divider()
            Button("Previous Image") { model.select(model.index - 1) }
                .keyboardShortcut(.upArrow, modifiers: [])
                .disabled(model.index == 0 || model.isFinishing)
            Button("Next Image") { model.select(model.index + 1) }
                .keyboardShortcut(.downArrow, modifiers: [])
                .disabled(model.index + 1 == model.images.count || model.isFinishing)
            Button(model.isApproved ? "Revoke Approval" : "Approve Image", action: model.toggleApproval)
                .keyboardShortcut("a", modifiers: [])
                .disabled(model.isFinishing)
            Button(model.isExcluded ? "Undo Exclusion" : "Exclude Image", action: model.toggleExclusion)
                .keyboardShortcut("x", modifiers: [])
                .disabled(model.isFinishing)
        }
        Divider()
        Button("Finish Review", action: model.finishReview)
            .keyboardShortcut("e", modifiers: [.command, .shift])
            .disabled(!model.canFinish)
        if model.isSingleImage {
            Button("Discard Feedback…", action: model.requestDiscard)
                .disabled(!model.canDiscard)
        }
    }
}
