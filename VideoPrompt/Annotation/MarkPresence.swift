import Foundation

/// Decides which marks are drawn over the video.
///
/// A mark stays fully visible for a few seconds after it's drawn, then fades so the picture is
/// clear for the next shape. Returning to a mark's frame shows it again for the same time.
/// Seeking, scrubbing, or stepping to another frame hides marks from the old frame at once.
/// While the video plays, a mark that was just drawn keeps lingering on later frames. Every mark is still exported.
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

    /// Hides every mark except `ids` right away, for when the person moves to another frame.
    mutating func leaveFrame(keeping ids: some Sequence<UUID>) {
        let kept = Set(ids)
        visibleUntil = visibleUntil.filter { kept.contains($0.key) }
        recentlyDrawn.formIntersection(kept)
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
