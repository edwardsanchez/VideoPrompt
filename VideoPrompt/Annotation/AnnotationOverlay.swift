import SwiftUI

/// Draws marks over the video and turns clicks and drags on the video image into new marks.
///
/// Marks linger for a few seconds after they're drawn or their frame is revisited, then fade.
struct AnnotationOverlay: View {
    let model: VideoWindowModel

    @State private var surfaceSize: CGSize = .zero
    @State private var draft: DraftMark?
    @State private var isIgnoringGesture = false
    @State private var presence = MarkPresence()

    var body: some View {
        let mapper = VideoCoordinateMapper(surfaceSize: surfaceSize, videoSize: model.source.metadata.presentationSize)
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
        .onChange(of: model.currentFrameKey) {
            let onFrame = model.visibleMarks.map(\.id)
            if !model.playback.isPlaying || model.playback.isScrubbing {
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
        .accessibilityLabel("Video")
        .accessibilityValue(markCountDescription)
        .accessibilityHint(model.canAnnotate ? "Click to place a point. Drag to draw a \(model.selectedTool.title.lowercased()). Press S for rectangles or A for arrows." : "")
        .accessibilityIdentifier("video.surface")
    }

    /// Marks currently lingering on screen.
    private var shownMarks: [Mark] {
        let onFrame = Set(model.visibleMarks.map(\.id))
        return model.capture.marks.filter { presence.isVisible($0.id, isOnCurrentFrame: onFrame.contains($0.id)) }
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
                    draft = DraftMark(tool: model.selectedTool, anchor: anchor, start: start, current: start)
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

/// A mark being drawn. The tool and anchor are fixed when the gesture begins.
///
/// Releasing without dragging places a point whichever tool is selected; a drag draws the tool's shape.
nonisolated struct DraftMark: Sendable, Equatable {
    var tool: AnnotationTool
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
        switch tool {
        case .rectangle:
            return .rectangle(NormalizedRect(corner: start, corner: current))
        case .arrow:
            return .arrow(origin: start, destination: current)
        }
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

        case .arrow(let origin, let destination):
            let start = mapper.surfacePoint(for: origin)
            let end = mapper.surfacePoint(for: destination)
            let originDot = Path(ellipseIn: CGRect(x: start.x - 6, y: start.y - 6, width: 12, height: 12))
            context.fill(originDot, with: outline)
            context.fill(Path(ellipseIn: CGRect(x: start.x - 5, y: start.y - 5, width: 10, height: 10)), with: fill)

            var shaft = Path()
            shaft.move(to: start)
            shaft.addLine(to: end)
            stroke(shaft)

            let angle = atan2(end.y - start.y, end.x - start.x)
            let headLength: CGFloat = 16
            let spread: CGFloat = .pi / 7
            var head = Path()
            head.move(to: end)
            head.addLine(to: CGPoint(x: end.x - headLength * cos(angle - spread), y: end.y - headLength * sin(angle - spread)))
            head.addLine(to: CGPoint(x: end.x - headLength * cos(angle + spread), y: end.y - headLength * sin(angle + spread)))
            head.closeSubpath()
            context.stroke(head, with: outline, style: StrokeStyle(lineWidth: 2, lineJoin: .round))
            context.fill(head, with: fill)
        }
    }
}
