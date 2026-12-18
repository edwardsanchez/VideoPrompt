import AVFoundation
import CoreGraphics
import SwiftUI

/// Converts between the playback surface's coordinates and normalized video-image coordinates.
///
/// The video is aspect-fit inside the surface. Points in the letterbox area are outside the image.
nonisolated struct VideoCoordinateMapper: Sendable, Equatable {
    var surfaceSize: CGSize
    var videoSize: CGSize

    var zoom = ImageZoom()

    /// Drawing and hit testing use the full image rect, including any cropped edges.
    var videoRect: CGRect { zoom.rect(in: fitRect) }

    var fitRect: CGRect {
        guard surfaceSize.width > 0, surfaceSize.height > 0, videoSize.width > 0, videoSize.height > 0 else {
            return .zero
        }
        return AVMakeRect(aspectRatio: videoSize, insideRect: CGRect(origin: .zero, size: surfaceSize))
    }

    /// The normalized point for a surface location, or `nil` when it falls in the letterbox.
    func normalizedPoint(for location: CGPoint) -> NormalizedPoint? {
        let rect = videoRect
        guard rect.width > 0, rect.height > 0 else { return nil }
        let x = (location.x - rect.minX) / rect.width
        let y = (location.y - rect.minY) / rect.height
        // Allow floating-point drift so points mapped from the image edge round-trip.
        let tolerance = 1e-9
        guard (-tolerance...(1 + tolerance)).contains(x), (-tolerance...(1 + tolerance)).contains(y) else { return nil }
        return NormalizedPoint(x: min(max(x, 0), 1), y: min(max(y, 0), 1))
    }

    /// The normalized point for a surface location, clamped to the image edge. Used while dragging.
    func clampedNormalizedPoint(for location: CGPoint) -> NormalizedPoint {
        let rect = videoRect
        guard rect.width > 0, rect.height > 0 else { return NormalizedPoint(x: 0, y: 0) }
        let x = (location.x - rect.minX) / rect.width
        let y = (location.y - rect.minY) / rect.height
        return NormalizedPoint(x: min(max(x, 0), 1), y: min(max(y, 0), 1))
    }

    /// The surface location for a normalized point.
    func surfacePoint(for point: NormalizedPoint) -> CGPoint {
        let rect = videoRect
        return CGPoint(x: rect.minX + point.x * rect.width, y: rect.minY + point.y * rect.height)
    }

    func surfaceRect(for rect: NormalizedRect) -> CGRect {
        let origin = surfacePoint(for: NormalizedPoint(x: rect.x, y: rect.y))
        return CGRect(x: origin.x, y: origin.y, width: rect.width * videoRect.width, height: rect.height * videoRect.height)
    }
}

/// Zoom is relative to aspect fit. Storing the offset in fitted image units keeps
/// the same part of the image centered when the window or sidebar changes size.
nonisolated struct ImageZoom: Equatable, Sendable, Animatable {
    private(set) var scale: CGFloat = 1
    private var offset: CGSize = .zero

    var animatableData: AnimatablePair<CGFloat, CGSize.AnimatableData> {
        get { AnimatablePair(scale, offset.animatableData) }
        set {
            scale = newValue.first
            offset.animatableData = newValue.second
        }
    }

    func rect(in fit: CGRect) -> CGRect {
        CGRect(x: fit.midX + fit.width * (offset.width - scale / 2),
               y: fit.midY + fit.height * (offset.height - scale / 2),
               width: fit.width * scale, height: fit.height * scale)
    }

    func magnified(by factor: CGFloat, at cursor: CGPoint?, in fit: CGRect) -> Self {
        guard !fit.isEmpty, factor.isFinite, factor > 0 else { return self }
        let next = min(16, max(0.125, scale * factor))
        let ratio = next / scale
        let center = CGPoint(x: fit.midX, y: fit.midY)
        let image = rect(in: fit)
        let fallback = image.contains(center) ? center : CGPoint(x: image.midX, y: image.midY)
        let anchor = cursor.flatMap { image.contains($0) ? $0 : nil } ?? fallback

        // Scale the image center around the anchor. Only an explicit Zoom to Fit
        // should recenter the image if the pointer moves between zoom steps.
        var result = self
        result.scale = next
        result.offset.width = offset.width * ratio + (anchor.x - center.x) / fit.width * (1 - ratio)
        result.offset.height = offset.height * ratio + (anchor.y - center.y) / fit.height * (1 - ratio)
        return result
    }
}
