import AppKit
import SwiftUI

/// Opens a single image together with its unfinished review, if it has one.
struct ImageDocumentView: View {
    let url: URL
    let bitmap: CGImage
    @State private var model: ImageBatchModel?
    @State private var failure: String?
    @State private var attempt = 0

    var body: some View {
        Group {
            if let model {
                ImageReviewView(model: model, bitmap: bitmap)
            } else if let failure {
                ContentUnavailableView {
                    Label("Couldn’t Open Your Saved Feedback", systemImage: "exclamationmark.triangle")
                } description: {
                    Text("\(failure) You can start over. The damaged feedback is kept in VideoPrompt’s Application Support folder.")
                } actions: {
                    Button("Try Again") { attempt += 1 }
                    Button("Start Over", action: startOver)
                }
                .frame(minWidth: 520, minHeight: 360)
            } else {
                ProgressView("Opening…")
                    .frame(minWidth: 520, minHeight: 360)
            }
        }
        .task(id: attempt) {
            guard model == nil else { return }
            do {
                let snapshot = try await BatchStore.openImage(url, in: AppDependencies.imageReviewDirectory)
                guard !Task.isCancelled else { return }
                model = ImageBatchModel(snapshot: snapshot, makeRecorder: AppDependencies.makeRecorder(destination:),
                                        factory: AppDependencies.makeTranscriptionFactory())
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }

    private func startOver() {
        do {
            try BatchStore.setAside(url, in: AppDependencies.imageReviewDirectory)
            failure = nil
            attempt += 1
        } catch {
            failure = error.localizedDescription
        }
    }
}

/// The window for one image: the same review as a batch, saved as one file next to the image.
struct ImageReviewView: View {
    @Bindable var model: ImageBatchModel
    let bitmap: CGImage
    @State private var width: CGFloat = 0
    @AppStorage(NotesSidebar.visibilityKey, store: AppDependencies.settingsDefaults) private var showsNotes = true

    var body: some View {
        VStack(spacing: 0) {
            ImageReviewBanner(model: model)
            ReviewStage(model: model) {
                ZoomableImage(bitmap: bitmap, model: ImageAnnotationTarget(
                    model: model, index: 0, imageSize: CGSize(width: bitmap.width, height: bitmap.height), showsNotes: showsNotes
                ))
            }
            .frame(minHeight: 160)
        }
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width = $0 }
        .modifier(NotesInspector(model: model, isPresented: $showsNotes))
        .toolbar {
            ToolbarSpacer(.flexible, placement: .primaryAction)
            ToolbarItem(placement: .primaryAction) {
                RecordingStatus(session: model, compact: width < 620)
                    .accessibilityIdentifier("capture.status")
            }
            .sharedBackgroundVisibility(.hidden)
            ToolbarItem(placement: .primaryAction) {
                RecordButton(session: model)
                    .accessibilityIdentifier("toolbar.record")
            }
            .visibilityPriority(.high)
            ToolbarItem(placement: .primaryAction) {
                FinishReviewButton(session: model)
                    .help("Save all feedback next to the image (⇧⌘E)")
                    .accessibilityIdentifier("toolbar.finish")
            }
            .visibilityPriority(.high)
        }
        .frame(minWidth: showsNotes ? 740 : 520, minHeight: 360)
        .focusedSceneValue(\.imageBatch, model)
        .onAppear { model.processPendingTakes() }
        .onDisappear { model.close() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            model.close()
        }
        .modifier(SaveConflictAlert(conflict: model.saveConflict, dismiss: model.dismissSaveConflict,
                                    resolve: model.resolveSaveConflict(replace:)))
        .confirmationDialog("Discard this feedback?", isPresented: $model.isConfirmingDiscard) {
            Button("Discard Feedback", role: .destructive, action: model.discard)
        } message: {
            Text("The recording, transcript, notes, and marks will be deleted. The original file isn’t affected.")
        }
        .alert("Recording Error", item: $model.recordingError) { _ in } message: { message in
            Text(message)
        }
    }
}

/// Reports what needs attention before a single image's feedback is saved, or confirms the save.
private struct ImageReviewBanner: View {
    let model: ImageBatchModel

    var body: some View {
        if let message = model.saveError {
            banner("exclamationmark.triangle.fill", .yellow, "Your feedback couldn’t be autosaved.", message) {
                Button("Retry", action: model.autosave)
            }
        } else if let message = model.transcriptionError {
            banner("exclamationmark.triangle.fill", .yellow, "Transcription failed.", message) {
                discardButton
                Button("Retry", action: model.retryTranscription)
                    .accessibilityIdentifier("capture.retry")
            }
        } else if let message = model.exportError {
            banner("exclamationmark.triangle.fill", .yellow, "The feedback file couldn’t be saved.", message) {
                discardButton
                saveButton("Try Again")
            }
        } else if model.isUnsaved {
            banner("doc.badge.ellipsis", .orange, "This feedback hasn’t been saved.",
                   "Save it next to the image as a JSON file for a coding agent, or keep working on it.") {
                discardButton
                saveButton("Save")
            }
        } else if let url = model.savedFile {
            banner("checkmark.circle.fill", .green, "Saved “\(url.lastPathComponent)” next to the image.") {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
        }
    }

    private var discardButton: some View {
        Button("Discard…", role: .destructive, action: model.requestDiscard)
            .disabled(!model.canDiscard)
    }

    private func saveButton(_ title: LocalizedStringKey) -> some View {
        Button(title, action: model.finishReview)
            .disabled(!model.canFinish)
            .accessibilityIdentifier("capture.save")
    }

    private func banner(_ symbol: String, _ tint: Color, _ title: LocalizedStringKey, _ detail: String? = nil,
                        @ViewBuilder actions: () -> some View) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .imageScale(.large)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .fontWeight(.medium)
                if let detail {
                    Text(detail)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            actions()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("capture.banner")
    }
}
