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

/// The shape a drag on the video draws. A click without dragging always places a point.
nonisolated enum AnnotationTool: String, Sendable, CaseIterable, Identifiable, Codable {
    case rectangle
    case arrow

    var id: Self { self }

    var title: String {
        switch self {
        case .rectangle: "Rectangle"
        case .arrow: "Arrow"
        }
    }

    var systemImage: String {
        switch self {
        case .rectangle: "rectangle.dashed"
        case .arrow: "arrow.up.right"
        }
    }

    /// The key that selects this tool while recording.
    var shortcutKey: Character {
        switch self {
        case .rectangle: "s"
        case .arrow: "a"
        }
    }

    var gestureDescription: String {
        switch self {
        case .rectangle: "Press S, then drag"
        case .arrow: "Press A, then drag"
        }
    }
}

nonisolated enum MarkShape: Sendable, Equatable {
    case point(NormalizedPoint)
    case rectangle(NormalizedRect)
    /// Origin first, then the destination the arrow points to.
    case arrow(origin: NormalizedPoint, destination: NormalizedPoint)

    /// The exported mark kind.
    var kind: String {
        switch self {
        case .point: "point"
        case .rectangle: "rectangle"
        case .arrow: "arrow"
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
