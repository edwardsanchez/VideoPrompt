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

nonisolated enum MarkShape: Codable, Sendable, Equatable {
    case point(NormalizedPoint)
    case rectangle(NormalizedRect)

    /// The exported mark kind.
    var kind: String {
        switch self {
        case .point: "point"
        case .rectangle: "rectangle"
        }
    }
}

/// Where and when a mark was anchored: captured when the click or drag began.
nonisolated struct MarkAnchor: Codable, Sendable, Equatable {
    /// Seconds since the feedback recording started.
    var recordingTime: Double
    /// Source video position on screen when the gesture began.
    var sourceTime: Double
}

nonisolated struct Mark: Codable, Sendable, Equatable, Identifiable {
    var id = UUID()
    var shape: MarkShape
    var anchor: MarkAnchor
}
