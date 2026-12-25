import SwiftUI

/// One image of a review, and its annotation layer.
struct BatchStage: View {
    let model: ImageBatchModel
    let index: Int
    /// Marks stay visible while their notes are listed next to them.
    var showsNotes = false
    @State private var preview: BatchImage.Preview?
    @State private var failure: String?

    var body: some View {
        let image = model.images[index]
        ReviewStage(model: model) {
            if let preview {
                ZoomableImage(
                    bitmap: preview.bitmap,
                    model: ImageAnnotationTarget(model: model, index: index, imageSize: preview.sourceSize, showsNotes: showsNotes),
                    isBatch: true
                )
            } else if let failure {
                ContentUnavailableView("Image Unavailable", systemImage: "photo.badge.exclamationmark",
                                       description: Text(failure))
                    .environment(\.colorScheme, .dark)
            } else {
                ProgressView()
            }
        }
        .task(id: image.id) {
            do {
                preview = try await image.decode(maxPixels: 8192)
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }
}

/// The dark area behind an image, outlined while recording.
struct ReviewStage<Content: View>: View {
    let model: ImageBatchModel
    @ViewBuilder let content: Content

    var body: some View {
        ZStack { content }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black)
            .overlay {
                if model.isRecording {
                    Rectangle()
                        .strokeBorder(.red.opacity(0.7), lineWidth: 2)
                        .allowsHitTesting(false)
                }
            }
    }
}

/// A gesture belongs to the image and recording in which it began.
struct ImageAnnotationTarget: AnnotationTarget {
    let model: ImageBatchModel
    let index: Int
    let imageSize: CGSize
    let showsNotes: Bool

    var isStillImage: Bool { true }
    var canAnnotate: Bool { model.canAnnotate && model.index == index }
    var currentFrameKey: Int { index }
    var isPlayingContinuously: Bool { false }
    var visibleMarks: [Mark] { model.marks(for: index) }
    var allMarks: [Mark] { visibleMarks }
    var captureID: UUID? { model.liveTakeID }
    var keepsMarksVisible: Bool { showsNotes && !model.isRecording }
    var highlightedMark: UUID? { model.selectedMark }
    var numbersMarks: Bool { true }

    func beginMark() -> MarkAnchor? { model.beginMark() }

    func commitMark(_ shape: MarkShape, anchor: MarkAnchor) -> Mark? {
        model.commitMark(shape, anchor: anchor, image: index, takeID: model.gestureTakeID)
    }
}
