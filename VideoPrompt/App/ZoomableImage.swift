import SwiftUI

struct ZoomableImage<Target: AnnotationTarget>: View {
    let bitmap: CGImage
    let model: Target
    var isBatch = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var size: CGSize = .zero
    @State private var zoom = ImageZoom()
    @GestureState private var pinch: ImageZoom?
    @State private var cursor: CGPoint?
    @State private var panStart: ImageZoom?

    var body: some View {
        let fit = VideoCoordinateMapper(surfaceSize: size, videoSize: model.imageSize).fitRect
        ImagePresentation(bitmap: bitmap, model: model, isBatch: isBatch, size: size, onPan: pan, zoom: pinch ?? zoom)
            .background {
                ScrollWheelReader { translation in
                    zoom = zoom.panned(by: translation, in: fit, surface: size)
                }
            }
            .onGeometryChange(for: CGSize.self, of: { $0.size }) { size = $0 }
            .onContinuousHover { phase in
                switch phase {
                case .active(let location): cursor = location
                case .ended: cursor = nil
                }
            }
            .simultaneousGesture(
                MagnifyGesture(minimumScaleDelta: 0)
                    .updating($pinch) { value, state, _ in
                        state = zoom.magnified(by: value.magnification, at: value.startLocation, in: fit)
                    }
                    .onEnded { value in
                        zoom = zoom.magnified(by: value.magnification, at: value.startLocation, in: fit)
                    }
            )
            .focusedSceneValue(\.imageZoom, ImageZoomActions(
                step: { factor in animate(to: zoom.magnified(by: factor, at: cursor, in: fit)) },
                fit: { animate(to: ImageZoom()) }
            ))
    }

    /// Follows a drag by its total translation, so the image stays with the pointer
    /// after it passes an edge and returns. `nil` ends the drag.
    private func pan(_ translation: CGSize?) {
        guard let translation else {
            panStart = nil
            return
        }
        let start = panStart ?? zoom
        panStart = start
        let fit = VideoCoordinateMapper(surfaceSize: size, videoSize: model.imageSize).fitRect
        zoom = start.panned(by: translation, in: fit, surface: size)
    }

    private func animate(to value: ImageZoom) {
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.22)) {
            zoom = value
        }
    }
}

/// Interpolate a single transform so hit testing, the bitmap, and marks all
/// use the same image coordinates throughout a keyboard zoom.
private struct ImagePresentation<Target: AnnotationTarget>: View, Animatable {
    let bitmap: CGImage
    let model: Target
    let isBatch: Bool
    let size: CGSize
    let onPan: (CGSize?) -> Void
    nonisolated var zoom: ImageZoom

    @GestureState private var drag: CGSize?

    nonisolated var animatableData: ImageZoom.AnimatableData {
        get { zoom.animatableData }
        set { zoom.animatableData = newValue }
    }

    var body: some View {
        let mapper = VideoCoordinateMapper(surfaceSize: size, videoSize: model.imageSize, zoom: zoom)
        let rect = mapper.videoRect
        // Dragging draws marks while recording. Otherwise it moves the image.
        let overflows = ImageScrollBar.overflows(rect.minX, rect.width, in: size.width)
            || ImageScrollBar.overflows(rect.minY, rect.height, in: size.height)
        let canDrag = overflows && !model.canAnnotate
        AnnotationOverlay(model: model, mapper: mapper, revealOnAppear: isBatch)
            .background {
                Image(decorative: bitmap, scale: 1)
                    .resizable()
                    .frame(width: rect.width, height: rect.height)
                    .background(isBatch ? Color.white : Color.clear)
                    .position(x: rect.midX, y: rect.midY)
                    .allowsHitTesting(false)
            }
            .clipped()
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .updating($drag) { value, state, _ in state = value.translation },
                isEnabled: canDrag
            )
            .onChange(of: drag) { onPan(drag) }
            .pointerStyle(canDrag ? (drag == nil ? .grabIdle : .grabActive) : nil)
            .overlay(alignment: .bottomLeading) {
                ImageScrollBar(axis: .horizontal, start: rect.minX, length: rect.width, extent: size.width, onPan: onPan)
            }
            .overlay(alignment: .topTrailing) {
                ImageScrollBar(axis: .vertical, start: rect.minY, length: rect.height, extent: size.height, onPan: onPan)
            }
    }
}

private struct ImageZoomActions {
    let step: (CGFloat) -> Void
    let fit: () -> Void
}

private extension FocusedValues {
    @Entry var imageZoom: ImageZoomActions?
}

struct ImageZoomCommands: Commands {
    @FocusedValue(\.imageZoom) private var zoom

    var body: some Commands {
        CommandGroup(after: .toolbar) {
            Button("Zoom In") { zoom?.step(1.25) }
                .keyboardShortcut("+")
                .disabled(zoom == nil)
            Button("Zoom Out") { zoom?.step(1 / 1.25) }
                .keyboardShortcut("-")
                .disabled(zoom == nil)
            Button("Zoom to Fit") { zoom?.fit() }
                .keyboardShortcut("0")
                .disabled(zoom == nil)
        }
    }
}
