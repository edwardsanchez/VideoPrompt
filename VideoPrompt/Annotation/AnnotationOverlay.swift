import SwiftUI

/// The drawing layer shares gesture handling across media without owning a recorder.
@MainActor
protocol AnnotationTarget {
    var imageSize: CGSize { get }
    var isStillImage: Bool { get }
    var canAnnotate: Bool { get }
    var currentFrameKey: Int { get }
    var isPlayingContinuously: Bool { get }
    var visibleMarks: [Mark] { get }
    var allMarks: [Mark] { get }
    func beginMark() -> MarkAnchor?
    func commitMark(_ shape: MarkShape, anchor: MarkAnchor) -> Mark?
}

extension VideoWindowModel: AnnotationTarget {
    var imageSize: CGSize { source.metadata.presentationSize }
    var isStillImage: Bool { source.isStillImage }
    var isPlayingContinuously: Bool { playback?.isPlaying == true && playback?.isScrubbing != true }
    var allMarks: [Mark] { capture.marks }
}

/// Draws marks over the video and turns clicks and drags on the video image into new marks.
///
/// Marks linger for a few seconds after they're drawn or their frame is revisited, then fade.
struct AnnotationOverlay<Target: AnnotationTarget>: View {
    let model: Target
    var revealOnAppear = false

    @State private var surfaceSize: CGSize = .zero
    @State private var draft: DraftMark?
    @State private var isIgnoringGesture = false
    @State private var presence = MarkPresence()

    var body: some View {
        let mapper = VideoCoordinateMapper(surfaceSize: surfaceSize, videoSize: model.imageSize)
        ZStack {
            ForEach(shownMarks) { mark in
                MarkCanvas(shape: mark.shape, mapper: mapper, isDraft: false)
                    .transition(.opacity)
            }
            if let draft {
                MarkCanvas(shape: draft.committedShape(videoSize: mapper.videoRect.size), mapper: mapper, isDraft: true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .gesture(markGesture(mapper: mapper), isEnabled: model.canAnnotate)
        .onGeometryChange(for: CGSize.self) { proxy in
            proxy.size
        } action: { size in
            surfaceSize = size
        }
        .onChange(of: model.canAnnotate) {
            draft = nil
        }
        .onChange(of: model.currentFrameKey, initial: revealOnAppear) {
            let onFrame = model.visibleMarks.map(\.id)
            if !model.isPlayingContinuously {
                // The person moved the timeline: clear the old frame's marks now.
                withAnimation(.smooth(duration: 0.25)) {
                    presence.leaveFrame(keeping: onFrame)
                }
            }
            presence.didReveal(onFrame, at: .now)
        }
        .task(id: presence.nextExpiry) {
            await fadeExpiredMarks()
        }
        .accessibilityElement()
        .accessibilityAddTraits(.isImage)
        .accessibilityLabel(model.isStillImage ? "Image" : "Video")
        .accessibilityValue(markCountDescription)
        .accessibilityHint(model.canAnnotate ? "Click to place a point, or drag to draw a rectangle." : "")
        .accessibilityIdentifier("video.surface")
    }

    /// Marks currently lingering on screen.
    private var shownMarks: [Mark] {
        let onFrame = Set(model.visibleMarks.map(\.id))
        return model.allMarks.filter { presence.isVisible($0.id, isOnCurrentFrame: onFrame.contains($0.id)) }
    }

    private var markCountDescription: String {
        let count = model.visibleMarks.count
        return count == 1 ? "1 mark on this frame" : "\(count) marks on this frame"
    }

    private func fadeExpiredMarks() async {
        guard let expiry = presence.nextExpiry else { return }
        let delay = expiry.timeIntervalSinceNow
        if delay > 0 {
            do {
                try await Task.sleep(for: .seconds(delay))
            } catch {
                return
            }
        }
        withAnimation(.smooth(duration: MarkPresence.fadeDuration)) {
            presence.expire(at: .now)
        }
    }

    private func markGesture(mapper: VideoCoordinateMapper) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                if draft == nil, !isIgnoringGesture {
                    // Mouse-down: ignore the letterbox, and anchor to the frame on screen now.
                    guard let start = mapper.normalizedPoint(for: value.startLocation),
                          let anchor = model.beginMark()
                    else {
                        isIgnoringGesture = true
                        return
                    }
                    draft = DraftMark(anchor: anchor, start: start, current: start)
                }
                draft?.current = mapper.clampedNormalizedPoint(for: value.location)
            }
            .onEnded { value in
                defer {
                    draft = nil
                    isIgnoringGesture = false
                }
                guard var finished = draft else { return }
                finished.current = mapper.clampedNormalizedPoint(for: value.location)
                if let mark = model.commitMark(finished.committedShape(videoSize: mapper.videoRect.size), anchor: finished.anchor) {
                    presence.didDraw(mark.id, at: .now)
                }
            }
    }
}

/// One mark, drawn in surface coordinates.
private struct MarkCanvas: View {
    let shape: MarkShape
    let mapper: VideoCoordinateMapper
    let isDraft: Bool

    var body: some View {
        Canvas { context, _ in
            MarkRenderer.draw(shape, in: &context, mapper: mapper, isDraft: isDraft)
        }
        .allowsHitTesting(false)
    }
}

/// A mark being drawn. The anchor is fixed when the gesture begins.
///
/// Releasing without dragging places a point; a drag draws a rectangle.
nonisolated struct DraftMark: Sendable, Equatable {
    var anchor: MarkAnchor
    var start: NormalizedPoint
    var current: NormalizedPoint

    /// Drags shorter than this, in points, count as a click.
    static let minimumDragLength: Double = 4

    /// The mark the gesture makes: drawn live while dragging and committed on mouse-up.
    func committedShape(videoSize: CGSize) -> MarkShape {
        let dx = (current.x - start.x) * videoSize.width
        let dy = (current.y - start.y) * videoSize.height
        guard (dx * dx + dy * dy).squareRoot() >= Self.minimumDragLength else { return .point(start) }
        return .rectangle(NormalizedRect(corner: start, corner: current))
    }
}

enum MarkRenderer {
    static let color = Color(red: 1, green: 0.23, blue: 0.19)

    static func draw(_ shape: MarkShape, in context: inout GraphicsContext, mapper: VideoCoordinateMapper, isDraft: Bool) {
        let lineWidth: CGFloat = 3
        let outline = GraphicsContext.Shading.color(.black.opacity(0.45))
        let fill = GraphicsContext.Shading.color(color.opacity(isDraft ? 0.8 : 1))

        func stroke(_ path: Path) {
            context.stroke(path, with: outline, style: StrokeStyle(lineWidth: lineWidth + 2, lineCap: .round, lineJoin: .round))
            context.stroke(path, with: fill, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
        }

        switch shape {
        case .point(let point):
            let center = mapper.surfacePoint(for: point)
            let ring = Path(ellipseIn: CGRect(x: center.x - 9, y: center.y - 9, width: 18, height: 18))
            stroke(ring)
            context.fill(Path(ellipseIn: CGRect(x: center.x - 3, y: center.y - 3, width: 6, height: 6)), with: fill)

        case .rectangle(let rect):
            stroke(Path(mapper.surfaceRect(for: rect)))
        }
    }
}
