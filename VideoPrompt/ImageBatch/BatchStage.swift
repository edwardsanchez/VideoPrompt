import SwiftUI

struct BatchStage: View {
    let model: ImageBatchModel
    let index: Int
    @State private var preview: BatchImage.Preview?
    @State private var failure: String?

    var body: some View {
        let image = model.images[index]
        ZStack {
            if let preview {
                ZoomableImage(
                    bitmap: preview.bitmap,
                    model: BatchAnnotationTarget(
                        model: model, index: index, takeID: model.progress.takes.last?.id, imageSize: preview.sourceSize
                    ),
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
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black)
        .overlay {
            if model.isRecording {
                Rectangle()
                    .strokeBorder(.red.opacity(0.7), lineWidth: 2)
                    .allowsHitTesting(false)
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

/// A gesture belongs to the image and take in which it began.
private struct BatchAnnotationTarget: AnnotationTarget {
    let model: ImageBatchModel
    let index: Int
    let takeID: UUID?
    let imageSize: CGSize

    var isStillImage: Bool { true }
    var canAnnotate: Bool { model.isRecording && model.index == index }
    var currentFrameKey: Int { index }
    var isPlayingContinuously: Bool { false }
    var visibleMarks: [Mark] { model.marks(for: index) }
    var allMarks: [Mark] { visibleMarks }

    func beginMark() -> MarkAnchor? { model.beginMark() }

    func commitMark(_ shape: MarkShape, anchor: MarkAnchor) -> Mark? {
        model.commitMark(shape, anchor: anchor, image: index, takeID: takeID)
    }
}
