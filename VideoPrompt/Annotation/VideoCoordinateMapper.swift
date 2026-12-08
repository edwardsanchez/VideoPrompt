import AVFoundation
import CoreGraphics

/// Converts between the playback surface's coordinates and normalized video-image coordinates.
///
/// The video is aspect-fit inside the surface. Points in the letterbox area are outside the image.
nonisolated struct VideoCoordinateMapper: Sendable, Equatable {
    var surfaceSize: CGSize
    var videoSize: CGSize

    /// The rectangle the video image occupies inside the surface, top-left origin.
    var videoRect: CGRect {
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
