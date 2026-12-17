import SwiftUI

struct BatchStage: View {
    let model: ImageBatchModel
    let index: Int
    @State private var bitmap: CGImage?
    @State private var failure: String?

    var body: some View {
        let image = model.images[index]
        ZStack {
            if let bitmap {
                Image(decorative: bitmap, scale: 1)
                    .resizable()
                    .aspectRatio(image.size.width / image.size.height, contentMode: .fit)
                    .background(.white)
                    .allowsHitTesting(false)
                AnnotationOverlay(
                    model: BatchAnnotationTarget(model: model, index: index, takeID: model.progress.takes.last?.id),
                    revealOnAppear: true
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
                bitmap = try await image.decode(maxPixels: 8192)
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

    var imageSize: CGSize { model.images[index].size }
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
