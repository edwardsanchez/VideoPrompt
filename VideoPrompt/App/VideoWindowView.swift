import AppKit
import SwiftUI

/// Creates the window model once the document has been validated, and tears it down on close.
struct VideoDocumentView: View {
    let document: VideoDocument
    @State private var model: VideoWindowModel?

    var body: some View {
        Group {
            if let model {
                VideoWindowView(model: model)
            } else {
                ProgressView("Opening…")
                    .frame(minWidth: 520, minHeight: 360)
            }
        }
        .task(id: document.source) {
            guard let source = document.source, model?.source != source else { return }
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
            if let playback = model.playback {
                Divider()
                PlaybackControlsView(playback: playback)
            }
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
                    .help("Save all feedback next to the \(model.source.displayKind) (⇧⌘E)")
                    .accessibilityIdentifier("toolbar.finish")
            }
            .visibilityPriority(.high)
        }
        .focusedSceneValue(\.videoWindow, model)
        .modifier(SaveConflictAlert(capture: model.capture))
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

/// Asks what to do when a feedback file with the same name is already next to the video.
private struct SaveConflictAlert: ViewModifier {
    let capture: FeedbackCaptureController

    func body(content: Content) -> some View {
        content.alert(
            "“\(capture.saveConflict?.fileName ?? "")” already exists.",
            isPresented: Binding(
                get: { capture.saveConflict != nil },
                set: { if !$0 { capture.dismissSaveConflict() } }
            ),
            presenting: capture.saveConflict
        ) { _ in
            Button("Replace", role: .destructive) {
                capture.resolveSaveConflict(replace: true)
            }
            Button("Keep Both") {
                capture.resolveSaveConflict(replace: false)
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
        Group {
            if let image = model.source.metadata.stillImage {
                ZoomableImage(bitmap: image, model: model)
                    .id(model.source.url)
            } else if let playback = model.playback {
                PlayerSurface(player: playback.player)
                    .overlay {
                        AnnotationOverlay(model: model, mapper: VideoCoordinateMapper(
                            surfaceSize: surfaceSize, videoSize: model.imageSize
                        ))
                    }
                    .onGeometryChange(for: CGSize.self, of: { $0.size }) { surfaceSize = $0 }
            }
        }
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
