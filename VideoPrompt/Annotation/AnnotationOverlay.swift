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
    /// Changes when recording starts or stops, which ends a gesture in progress.
    var captureID: UUID? { get }
    /// Marks stay on screen instead of fading.
    var keepsMarksVisible: Bool { get }
    var highlightedMark: UUID? { get }
    /// Labels each mark, in the order of `allMarks`.
    var numbersMarks: Bool { get }
    func beginMark() -> MarkAnchor?
    func commitMark(_ shape: MarkShape, anchor: MarkAnchor) -> Mark?
}

extension AnnotationTarget {
    var captureID: UUID? { nil }
    var keepsMarksVisible: Bool { false }
    var highlightedMark: UUID? { nil }
    var numbersMarks: Bool { false }
}

extension VideoWindowModel: AnnotationTarget {
    var imageSize: CGSize { source.metadata.presentationSize }
    var isStillImage: Bool { false }
    var isPlayingContinuously: Bool { playback.isPlaying && !playback.isScrubbing }
    var allMarks: [Mark] { capture.marks }
}

/// Draws marks over the video and turns clicks and drags on the video image into new marks.
///
/// Marks linger for a few seconds after they're drawn or their frame is revisited, then fade.
struct AnnotationOverlay<Target: AnnotationTarget>: View {
    let model: Target
    let mapper: VideoCoordinateMapper
    var revealOnAppear = false

    @State private var draft: DraftMark?
    @State private var isIgnoringGesture = false
    @State private var presence = MarkPresence()

    var body: some View {
        ZStack {
            ForEach(shownMarks, id: \.mark.id) { item in
                MarkCanvas(shape: item.mark.shape, mapper: mapper, isDraft: false, number: item.number,
                           isHighlighted: item.mark.id == model.highlightedMark)
                    .transition(.opacity)
            }
            if let draft {
                MarkCanvas(shape: draft.committedShape(videoSize: mapper.videoRect.size), mapper: mapper, isDraft: true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .gesture(markGesture(mapper: mapper), isEnabled: model.canAnnotate)
        .onChange(of: model.canAnnotate) {
            draft = nil
            // Turning the gesture off mid-drag can skip its end.
            if model.canAnnotate { isIgnoringGesture = false }
        }
        .onChange(of: model.captureID) {
            // The rest of this drag belongs to neither recording.
            if draft != nil { isIgnoringGesture = true }
            draft = nil
        }
        .onChange(of: model.keepsMarksVisible) {
            // Fade them as if they had just been drawn.
            if !model.keepsMarksVisible { presence.didReveal(model.visibleMarks.map(\.id), at: .now) }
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
        .accessibilityValue(surfaceDescription)
        .accessibilityHint(model.canAnnotate ? "Click to place a point, or drag to draw a rectangle." : "")
        .accessibilityIdentifier("video.surface")
    }

    /// Marks currently lingering on screen.
    private var shownMarks: [(mark: Mark, number: Int?)] {
        let onFrame = Set(model.visibleMarks.map(\.id))
        return model.allMarks.enumerated().compactMap { offset, mark in
            let isOnFrame = onFrame.contains(mark.id)
            guard isOnFrame && model.keepsMarksVisible || presence.isVisible(mark.id, isOnCurrentFrame: isOnFrame) else { return nil }
            return (mark, model.numbersMarks ? offset + 1 : nil)
        }
    }

    private var surfaceDescription: String {
        let count = model.visibleMarks.count
        let marks = count == 1 ? "1 mark on this frame" : "\(count) marks on this frame"
        guard model.isStillImage else { return marks }
        return "\(marks), \(Int((mapper.zoom.scale * 100).rounded()))% of fit"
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
    var number: Int?
    var isHighlighted = false

    var body: some View {
        Canvas { context, size in
            MarkRenderer.draw(shape, in: &context, mapper: mapper, isDraft: isDraft, isHighlighted: isHighlighted)
            if let number {
                MarkRenderer.drawBadge(number, for: shape, in: &context, size: size, mapper: mapper)
            }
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

    static func draw(_ shape: MarkShape, in context: inout GraphicsContext, mapper: VideoCoordinateMapper, isDraft: Bool, isHighlighted: Bool = false) {
        let lineWidth: CGFloat = isHighlighted ? 5 : 3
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

    /// The mark's number, beside its top-right corner and kept on screen near the edges.
    static func drawBadge(_ number: Int, for shape: MarkShape, in context: inout GraphicsContext, size: CGSize, mapper: VideoCoordinateMapper) {
        let corner: CGPoint
        switch shape {
        case .point(let point):
            let center = mapper.surfacePoint(for: point)
            corner = CGPoint(x: center.x + 14, y: center.y - 14)
        case .rectangle(let rect):
            let frame = mapper.surfaceRect(for: rect)
            corner = CGPoint(x: frame.maxX, y: frame.minY)
        }
        let text = context.resolve(Text(number, format: .number).font(.system(size: 11, weight: .bold)).foregroundStyle(.white))
        let height: CGFloat = 18
        let width = max(height, text.measure(in: size).width + 9)
        guard size.width > width, size.height > height else { return }
        let frame = CGRect(x: min(max(corner.x - height / 2, 0), size.width - width),
                           y: min(max(corner.y - height / 2, 0), size.height - height), width: width, height: height)
        let badge = Path(roundedRect: frame, cornerRadius: height / 2)
        context.fill(badge, with: .color(color))
        context.stroke(badge, with: .color(.white), lineWidth: 1.5)
        context.draw(text, at: CGPoint(x: frame.midX, y: frame.midY))
    }
}
