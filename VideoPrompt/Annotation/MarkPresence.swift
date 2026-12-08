import Foundation

/// Decides which marks are drawn over the video.
///
/// A mark stays fully visible for a few seconds after it's drawn, then fades so the picture is
/// clear for the next shape. Returning to a mark's frame shows it again for the same time.
/// A mark that was just drawn keeps lingering even if playback moves on; a revisited mark only
/// shows while its own frame is on screen. Every mark is still exported.
nonisolated struct MarkPresence: Equatable, Sendable {
    static let lingerDuration: TimeInterval = 3.5
    /// How long the fade-out animation takes after the linger ends.
    static let fadeDuration: TimeInterval = 0.6

    private(set) var visibleUntil: [UUID: Date] = [:]
    private(set) var recentlyDrawn: Set<UUID> = []

    /// Shows a mark that was just committed.
    mutating func didDraw(_ id: UUID, at now: Date) {
        visibleUntil[id] = now.addingTimeInterval(Self.lingerDuration)
        recentlyDrawn.insert(id)
    }

    /// Shows the marks anchored to a frame that just came on screen.
    mutating func didReveal(_ ids: some Sequence<UUID>, at now: Date) {
        let until = now.addingTimeInterval(Self.lingerDuration)
        for id in ids {
            visibleUntil[id] = max(visibleUntil[id] ?? until, until)
        }
    }

    /// Removes marks whose linger has ended.
    mutating func expire(at now: Date) {
        for (id, until) in visibleUntil where until <= now {
            visibleUntil[id] = nil
            recentlyDrawn.remove(id)
        }
    }

    /// The earliest moment a visible mark should start fading.
    var nextExpiry: Date? { visibleUntil.values.min() }

    func isVisible(_ id: UUID, isOnCurrentFrame: Bool) -> Bool {
        guard visibleUntil[id] != nil else { return false }
        return isOnCurrentFrame || recentlyDrawn.contains(id)
    }
}
