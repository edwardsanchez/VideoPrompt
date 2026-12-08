import CoreGraphics
import Foundation

/// A point in the visible video image. `x` and `y` run from 0 to 1 with the origin at the top left.
nonisolated struct NormalizedPoint: Sendable, Equatable, Hashable, Codable {
    var x: Double
    var y: Double
}

nonisolated struct NormalizedRect: Sendable, Equatable, Hashable, Codable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    /// The rectangle spanned by two corners, in any order.
    init(corner a: NormalizedPoint, corner b: NormalizedPoint) {
        x = min(a.x, b.x)
        y = min(a.y, b.y)
        width = abs(a.x - b.x)
        height = abs(a.y - b.y)
    }
}

nonisolated enum AnnotationTool: String, Sendable, CaseIterable, Identifiable, Codable {
    case point
    case rectangle
    case arrow

    var id: Self { self }

    var title: String {
        switch self {
        case .point: "Point"
        case .rectangle: "Rectangle"
        case .arrow: "Arrow"
        }
    }

    var systemImage: String {
        switch self {
        case .point: "smallcircle.filled.circle"
        case .rectangle: "rectangle.dashed"
        case .arrow: "arrow.up.right"
        }
    }

    var gestureDescription: String {
        switch self {
        case .point: "Click the video"
        case .rectangle: "Hold S and drag"
        case .arrow: "Hold A and drag"
        }
    }
}

nonisolated enum MarkShape: Sendable, Equatable {
    case point(NormalizedPoint)
    case rectangle(NormalizedRect)
    /// Origin first, then the destination the arrow points to.
    case arrow(origin: NormalizedPoint, destination: NormalizedPoint)

    var tool: AnnotationTool {
        switch self {
        case .point: .point
        case .rectangle: .rectangle
        case .arrow: .arrow
        }
    }
}

/// Where and when a mark was anchored: captured when the click or drag began.
nonisolated struct MarkAnchor: Sendable, Equatable {
    /// Seconds since the feedback recording started.
    var recordingTime: Double
    /// Source video position on screen when the gesture began.
    var sourceTime: Double
}

nonisolated struct Mark: Sendable, Equatable, Identifiable {
    var id = UUID()
    var shape: MarkShape
    var anchor: MarkAnchor
}
