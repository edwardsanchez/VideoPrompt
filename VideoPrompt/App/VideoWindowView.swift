import AppKit
import SwiftUI

/// Creates the window model once the document has been validated, and tears it down on close.
struct VideoDocumentView: View {
    let document: VideoDocument
    @State private var model: VideoWindowModel?

    var body: some View {
        Group {
            if let source = document.source, let image = source.metadata.stillImage {
                ImageDocumentView(url: source.url, bitmap: image)
                    .id(source.url)
            } else if let model {
                VideoWindowView(model: model)
            } else {
                ProgressView("Opening…")
                    .frame(minWidth: 520, minHeight: 360)
            }
        }
        .task(id: document.source) {
            guard let source = document.source, !source.isStillImage, model?.source != source else { return }
            model?.close()
            model = VideoWindowModel(
                source: source,
                recorder: AppDependencies.makeRecorder(),
                transcriptionFactory: AppDependencies.makeTranscriptionFactory()
            )
        }
    }
}

struct VideoWindowView: View {
    @Bindable var model: VideoWindowModel
    @State private var width: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            CaptureBanner(model: model)
            VideoStage(model: model)
            Divider()
            PlaybackControlsView(playback: model.playback)
        }
        .frame(minWidth: 520, minHeight: 360)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width = $0 }
        .toolbar {
            ToolbarSpacer(.flexible, placement: .primaryAction)
            ToolbarItem(placement: .primaryAction) {
                RecordingStatus(session: model.capture, compact: width < 620)
                    .accessibilityIdentifier("capture.status")
            }
            .sharedBackgroundVisibility(.hidden)
            ToolbarItem(placement: .primaryAction) {
                RecordButton(session: model.capture)
                    .accessibilityIdentifier("toolbar.record")
            }
            .visibilityPriority(.high)
            ToolbarItem(placement: .primaryAction) {
                FinishReviewButton(session: model.capture)
                    .help("Save all feedback next to the video (⇧⌘E)")
                    .accessibilityIdentifier("toolbar.finish")
            }
            .visibilityPriority(.high)
        }
        .focusedSceneValue(\.videoWindow, model)
        .modifier(SaveConflictAlert(conflict: model.capture.saveConflict, dismiss: model.capture.dismissSaveConflict,
                                    resolve: model.capture.resolveSaveConflict(replace:)))
        .confirmationDialog(
            "Discard this feedback?",
            isPresented: $model.isConfirmingDiscard
        ) {
            Button("Discard Feedback", role: .destructive) {
                model.capture.discard()
            }
        } message: {
            Text("The recording, transcript, and marks will be deleted. The original file isn’t affected.")
        }
        .alert(
            model.capture.alert?.title ?? "",
            isPresented: Binding(
                get: { model.capture.alert != nil },
                set: { if !$0 { model.capture.alert = nil } }
            ),
            presenting: model.capture.alert
        ) { _ in
            Button("OK") {}
        } message: { alert in
            Text(alert.message)
        }
    }
}

/// Asks what to do when a feedback file with the same name is already next to the source.
struct SaveConflictAlert: ViewModifier {
    let conflict: SaveConflict?
    let dismiss: () -> Void
    let resolve: (_ replace: Bool) -> Void

    func body(content: Content) -> some View {
        content.alert(
            "“\(conflict?.fileName ?? "")” already exists.",
            isPresented: Binding(
                get: { conflict != nil },
                set: { if !$0 { dismiss() } }
            ),
            presenting: conflict
        ) { _ in
            Button("Replace", role: .destructive) {
                resolve(true)
            }
            Button("Keep Both") {
                resolve(false)
            }
            .keyboardShortcut(.defaultAction)
        } message: { conflict in
            Text("There’s already feedback with this name in the source file’s folder. Replace it, or keep both and save this one as “\(conflict.keepBothName)”.")
        }
    }
}

/// The video, its letterbox, and the annotation layer.
private struct VideoStage: View {
    let model: VideoWindowModel

    @State private var surfaceSize: CGSize = .zero

    var body: some View {
        PlayerSurface(player: model.playback.player)
            .overlay {
                AnnotationOverlay(model: model, mapper: VideoCoordinateMapper(
                    surfaceSize: surfaceSize, videoSize: model.imageSize
                ))
            }
            .onGeometryChange(for: CGSize.self, of: { $0.size }) { surfaceSize = $0 }
        .background(.black)
        .overlay {
            if model.capture.isRecording {
                Rectangle()
                    .strokeBorder(.red.opacity(0.7), lineWidth: 2)
                    .allowsHitTesting(false)
            }
        }
        .frame(minHeight: 160)
    }
}
