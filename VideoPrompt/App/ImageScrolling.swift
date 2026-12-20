import AppKit
import SwiftUI

/// Shows which part of a zoomed image is visible along one axis, and drags to move it.
///
/// Only the thumb takes clicks, so marks can still be drawn along the rest of the edge.
struct ImageScrollBar: View {
    let axis: Axis
    /// The image's leading edge and length, in surface points.
    let start: CGFloat
    let length: CGFloat
    let extent: CGFloat
    let onPan: (CGSize?) -> Void

    @GestureState private var drag: CGFloat?
    @State private var isHovering = false

    private static let thickness: CGFloat = 14
    /// Keeps the two thumbs apart in the corner.
    private static let inset: CGFloat = 12

    static func overflows(_ start: CGFloat, _ length: CGFloat, in extent: CGFloat) -> Bool {
        start < -0.5 || start + length > extent + 0.5
    }

    var body: some View {
        let contentStart = min(start, 0)
        let contentLength = max(start + length, extent) - contentStart
        let track = extent - Self.inset * 2
        if Self.overflows(start, length, in: extent), track > 40 {
            let thumb = max(30, track * extent / contentLength)
            let hidden = contentLength - extent
            let position = Self.inset + (track - thumb) * -contentStart / hidden
            let pointsPerThumbPoint = hidden / (track - thumb)
            let isActive = isHovering || drag != nil

            Capsule()
                .fill(.white.opacity(isActive ? 0.95 : 0.7))
                .stroke(.black.opacity(0.45), lineWidth: 1)
                .padding(isActive ? 3 : 4)
                .frame(width: axis == .horizontal ? thumb : Self.thickness,
                       height: axis == .horizontal ? Self.thickness : thumb)
                .contentShape(Rectangle())
                .onHover { isHovering = $0 }
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .global)
                        .updating($drag) { value, state, _ in
                            state = axis == .horizontal ? value.translation.width : value.translation.height
                        }
                )
                .onChange(of: drag) {
                    onPan(drag.map { translation(-$0 * pointsPerThumbPoint) })
                }
                .accessibilityElement()
                .accessibilityLabel(axis == .horizontal ? "Horizontal scroll" : "Vertical scroll")
                .accessibilityValue(Text(Double(-contentStart / hidden), format: .percent.precision(.fractionLength(0))))
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: onPan(translation(-extent / 4))
                    case .decrement: onPan(translation(extent / 4))
                    @unknown default: break
                    }
                    onPan(nil)
                }
                .accessibilityIdentifier(axis == .horizontal ? "image.scroll.horizontal" : "image.scroll.vertical")
                .offset(x: axis == .horizontal ? position : 0, y: axis == .vertical ? position : 0)
        }
    }

    private func translation(_ distance: CGFloat) -> CGSize {
        axis == .horizontal ? CGSize(width: distance, height: 0) : CGSize(width: 0, height: distance)
    }
}

/// Reports trackpad and mouse-wheel scrolling over its bounds. SwiftUI only exposes
/// these events through ScrollView, which can't share the image's zoom transform.
struct ScrollWheelReader: NSViewRepresentable {
    let onScroll: (CGSize) -> Void

    func makeNSView(context: Context) -> ScrollWheelView { ScrollWheelView() }

    func updateNSView(_ view: ScrollWheelView, context: Context) {
        view.onScroll = onScroll
    }

    static func dismantleNSView(_ view: ScrollWheelView, coordinator: ()) {
        view.stopMonitoring()
    }
}

/// SwiftUI's hosting view receives the window's scroll events ahead of embedded views,
/// so watch for them instead of relying on the responder chain.
final class ScrollWheelView: NSView {
    var onScroll: (CGSize) -> Void = { _ in }
    private var monitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopMonitoring()
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, event.window === self.window,
                  self.bounds.contains(self.convert(event.locationInWindow, from: nil)) else { return event }
            // A mouse wheel reports lines rather than points.
            let unit: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 16
            self.onScroll(CGSize(width: event.scrollingDeltaX * unit, height: event.scrollingDeltaY * unit))
            return nil
        }
    }

    func stopMonitoring() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
