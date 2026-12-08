import Foundation

/// A change in what the person was watching, stamped with the feedback recording's clock.
nonisolated struct TimelineEntry: Sendable, Equatable {
    /// Seconds since the feedback recording started.
    var recordingTime: Double
    /// Source video position at that moment.
    var sourceTime: Double
    /// Playback rate from that moment on. Zero while paused.
    var rate: Double
}

/// A stretch of recording time during which the source moved continuously (or stayed paused).
nonisolated struct SourceSpan: Sendable, Equatable {
    var recordingStart: Double
    var recordingEnd: Double
    var sourceStart: Double
    var sourceEnd: Double
}

/// Maps elapsed feedback-recording time to the source video position the person was looking at.
///
/// The recording clock and the source clock are independent: talking while paused keeps
/// pointing at the same frame, and seeks create discontinuities that are preserved in order.
nonisolated struct SourceTimeline: Sendable, Equatable {
    private(set) var entries: [TimelineEntry] = []
    let sourceDuration: Double

    init(sourceDuration: Double, start: PlaybackSnapshot) {
        self.sourceDuration = sourceDuration
        entries = [TimelineEntry(recordingTime: 0, sourceTime: start.time, rate: start.rate)]
    }

    /// Records a new playback state. Entries that don't change the mapping are skipped.
    mutating func record(recordingTime: Double, snapshot: PlaybackSnapshot) {
        let time = max(recordingTime, entries.last?.recordingTime ?? 0)
        let entry = TimelineEntry(recordingTime: time, sourceTime: clamp(snapshot.time), rate: snapshot.rate)
        if let last = entries.last {
            let expected = sourceTime(atRecordingTime: time)
            if last.rate == entry.rate, abs(expected - entry.sourceTime) < 1e-4 {
                return
            }
            if abs(last.recordingTime - time) < 1e-9 {
                entries[entries.count - 1] = entry
                return
            }
        }
        entries.append(entry)
    }

    /// The source position at a recording time, extrapolating playback between entries.
    func sourceTime(atRecordingTime time: Double) -> Double {
        guard let entry = entry(at: time) else { return 0 }
        return clamp(entry.sourceTime + (time - entry.recordingTime) * entry.rate)
    }

    /// The source spans visited during `start...end`, in the order they were visited.
    /// Adjacent spans that continue without a jump are merged.
    func spans(from start: Double, to end: Double) -> [SourceSpan] {
        let lower = max(0, min(start, end))
        let upper = max(lower, max(start, end))
        var result: [SourceSpan] = []

        for (offset, entry) in entries.enumerated() {
            let entryEnd = offset + 1 < entries.count ? entries[offset + 1].recordingTime : .infinity
            let spanStart = max(lower, entry.recordingTime)
            let spanEnd = min(upper, entryEnd)
            let isPointQuery = upper - lower < 1e-9
            guard spanStart < spanEnd || (isPointQuery && spanStart <= spanEnd && spanStart < entryEnd) else {
                continue
            }
            let span = SourceSpan(
                recordingStart: spanStart,
                recordingEnd: spanEnd,
                sourceStart: clamp(entry.sourceTime + (spanStart - entry.recordingTime) * entry.rate),
                sourceEnd: clamp(entry.sourceTime + (spanEnd - entry.recordingTime) * entry.rate)
            )
            if let last = result.last, abs(last.sourceEnd - span.sourceStart) < 1e-4, last.sourceStart <= span.sourceEnd {
                result[result.count - 1].recordingEnd = span.recordingEnd
                result[result.count - 1].sourceEnd = span.sourceEnd
            } else {
                result.append(span)
            }
        }
        return result
    }

    private func entry(at time: Double) -> TimelineEntry? {
        entries.last { $0.recordingTime <= time } ?? entries.first
    }

    private func clamp(_ seconds: Double) -> Double {
        min(max(seconds, 0), sourceDuration)
    }
}
