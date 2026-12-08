import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Creates the window model once the document has been validated, and tears it down on close.
struct VideoDocumentView: View {
    let document: VideoDocument
    @State private var model: VideoWindowModel?

    var body: some View {
        Group {
            if let model {
                VideoWindowView(model: model)
            } else {
                ProgressView("Opening video…")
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

    var body: some View {
        @Bindable var capture = model.capture
        VStack(spacing: 0) {
            CaptureBanner(model: model)
            VideoStage(model: model)
            Divider()
            PlaybackControlsView(playback: model.playback)
        }
        .frame(minWidth: 520, minHeight: 360)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                CaptureStatusView(capture: model.capture)
            }
            .sharedBackgroundVisibility(.hidden)
            ToolbarItem(placement: .primaryAction) {
                AnnotationToolPicker(model: model)
            }
            ToolbarItem(placement: .primaryAction) {
                RecordButton(capture: model.capture)
            }
        }
        .focusedSceneValue(\.videoWindow, model)
        .fileExporter(
            isPresented: $capture.isPresentingSaveDialog,
            document: model.capture.exportDocument,
            contentType: .json,
            defaultFilename: model.capture.exportFilename,
            onCompletion: { result in
                model.capture.saveDidComplete(result)
            },
            onCancellation: {
                model.capture.saveDidCancel()
            }
        )
        .fileExporterFilenameLabel("Save Feedback As:")
        .fileDialogDefaultDirectory(model.source.url.deletingLastPathComponent())
        .fileDialogConfirmationLabel("Save")
        .confirmationDialog(
            "Discard this feedback?",
            isPresented: $model.isConfirmingDiscard
        ) {
            Button("Discard Feedback", role: .destructive) {
                model.capture.discard()
            }
        } message: {
            Text("The recording, transcript, and marks will be deleted. The video isn’t affected.")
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

/// The video, its letterbox, and the annotation layer.
private struct VideoStage: View {
    let model: VideoWindowModel

    var body: some View {
        ZStack {
            PlayerSurface(player: model.playback.player)
            AnnotationOverlay(model: model)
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

/// Picks the shape a drag draws. Only available while recording.
struct AnnotationToolPicker: View {
    let model: VideoWindowModel

    var body: some View {
        Picker(
            "Drag Tool",
            selection: Binding(
                get: { model.selectedTool },
                set: { model.selectTool($0) }
            )
        ) {
            ForEach(AnnotationTool.allCases) { tool in
                Label(tool.title, systemImage: tool.systemImage)
                    .help("\(tool.title) (\(tool.shortcutKey.uppercased()))")
                    .tag(tool)
            }
        }
        .pickerStyle(.segmented)
        .labelStyle(.iconOnly)
        .disabled(!model.canAnnotate)
        .help("Drag tool. Click the video for a point; press S then drag for a rectangle, or A then drag for an arrow.")
        .accessibilityIdentifier("toolbar.tool")
    }
}
