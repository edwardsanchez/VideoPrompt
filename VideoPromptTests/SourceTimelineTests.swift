import Foundation
import Testing
@testable import VideoPrompt

struct SourceTimelineTests {
    private func paused(_ time: Double) -> PlaybackSnapshot { PlaybackSnapshot(time: time, rate: 0) }
    private func playing(_ time: Double) -> PlaybackSnapshot { PlaybackSnapshot(time: time, rate: 1) }

    @Test func talkingWhilePausedStaysOnOneFrame() {
        let timeline = SourceTimeline(sourceDuration: 10, start: paused(3))

        let spans = timeline.spans(from: 0, to: 8)

        #expect(spans == [SourceSpan(recordingStart: 0, recordingEnd: 8, sourceStart: 3, sourceEnd: 3)])
        #expect(timeline.sourceTime(atRecordingTime: 7.5) == 3)
    }

    @Test func backwardScrubWhilePausedKeepsVisitOrder() {
        var timeline = SourceTimeline(sourceDuration: 10, start: paused(5))
        timeline.record(recordingTime: 2, snapshot: paused(1))

        let spans = timeline.spans(from: 0, to: 4)

        #expect(spans == [
            SourceSpan(recordingStart: 0, recordingEnd: 2, sourceStart: 5, sourceEnd: 5),
            SourceSpan(recordingStart: 2, recordingEnd: 4, sourceStart: 1, sourceEnd: 1),
        ])
    }

    @Test func backwardSeekWhilePlayingKeepsVisitOrder() {
        var timeline = SourceTimeline(sourceDuration: 10, start: playing(1))
        timeline.record(recordingTime: 3, snapshot: playing(0.5))

        let spans = timeline.spans(from: 0, to: 5)

        #expect(spans.count == 2)
        #expect(spans.first.map { approx($0, SourceSpan(recordingStart: 0, recordingEnd: 3, sourceStart: 1, sourceEnd: 4)) } == true)
        #expect(spans.last.map { approx($0, SourceSpan(recordingStart: 3, recordingEnd: 5, sourceStart: 0.5, sourceEnd: 2.5)) } == true)
    }

    @Test func playingExtrapolatesAtRate() {
        var timeline = SourceTimeline(sourceDuration: 10, start: playing(2))
        #expect(abs(timeline.sourceTime(atRecordingTime: 1.5) - 3.5) < 1e-9)

        timeline.record(recordingTime: 4, snapshot: PlaybackSnapshot(time: 6, rate: 2))
        #expect(abs(timeline.sourceTime(atRecordingTime: 5) - 8) < 1e-9)
    }

    @Test func playThenPauseMergesIntoOneSpan() {
        var timeline = SourceTimeline(sourceDuration: 10, start: playing(1))
        timeline.record(recordingTime: 2, snapshot: paused(3))

        let spans = timeline.spans(from: 0, to: 5)

        #expect(spans == [SourceSpan(recordingStart: 0, recordingEnd: 5, sourceStart: 1, sourceEnd: 3)])
    }

    @Test func pauseThenPlayThenPauseMergesIntoOneSpan() {
        var timeline = SourceTimeline(sourceDuration: 10, start: paused(2))
        timeline.record(recordingTime: 3, snapshot: playing(2))
        timeline.record(recordingTime: 5, snapshot: paused(4))

        let spans = timeline.spans(from: 0, to: 8)

        #expect(spans == [SourceSpan(recordingStart: 0, recordingEnd: 8, sourceStart: 2, sourceEnd: 4)])
    }

    @Test func redundantSnapshotsDoNotAddEntries() {
        var timeline = SourceTimeline(sourceDuration: 10, start: playing(1))
        timeline.record(recordingTime: 1, snapshot: playing(2))
        timeline.record(recordingTime: 2, snapshot: playing(3))

        #expect(timeline.entries.count == 1)
    }

    @Test func snapshotsAtTheSameRecordingTimeReplaceTheLastEntry() {
        var timeline = SourceTimeline(sourceDuration: 10, start: paused(1))
        timeline.record(recordingTime: 2, snapshot: paused(4))
        timeline.record(recordingTime: 2, snapshot: paused(6))

        #expect(timeline.entries.count == 2)
        #expect(timeline.sourceTime(atRecordingTime: 3) == 6)
    }

    @Test func positionsClampToSourceDuration() {
        var timeline = SourceTimeline(sourceDuration: 10, start: playing(9))
        #expect(timeline.sourceTime(atRecordingTime: 5) == 10)
        #expect(timeline.spans(from: 0, to: 5).last?.sourceEnd == 10)

        timeline.record(recordingTime: 6, snapshot: paused(12))
        #expect(timeline.entries.last?.sourceTime == 10)
        timeline.record(recordingTime: 7, snapshot: paused(-3))
        #expect(timeline.entries.last?.sourceTime == 0)
    }

    @Test func spansClipToRequestedRange() {
        var timeline = SourceTimeline(sourceDuration: 10, start: playing(0))
        timeline.record(recordingTime: 4, snapshot: paused(8))

        let spans = timeline.spans(from: 1, to: 6)

        #expect(spans.count == 2)
        #expect(spans.first.map { approx($0, SourceSpan(recordingStart: 1, recordingEnd: 4, sourceStart: 1, sourceEnd: 4)) } == true)
        #expect(spans.last.map { approx($0, SourceSpan(recordingStart: 4, recordingEnd: 6, sourceStart: 8, sourceEnd: 8)) } == true)
    }

    @Test func pointQueryReturnsOneSpan() {
        var timeline = SourceTimeline(sourceDuration: 10, start: paused(5))
        timeline.record(recordingTime: 2, snapshot: paused(1))

        #expect(timeline.spans(from: 3, to: 3) == [SourceSpan(recordingStart: 3, recordingEnd: 3, sourceStart: 1, sourceEnd: 1)])
        #expect(timeline.spans(from: 2, to: 2).map(\.sourceStart) == [1])
    }

    @Test func outOfOrderRecordingTimesDoNotGoBackwards() {
        var timeline = SourceTimeline(sourceDuration: 10, start: paused(5))
        timeline.record(recordingTime: 4, snapshot: paused(2))
        timeline.record(recordingTime: 3, snapshot: paused(7))

        #expect(timeline.entries.map(\.recordingTime) == [0, 4])
        #expect(timeline.sourceTime(atRecordingTime: 4) == 7)
    }

    private func approx(_ a: SourceSpan, _ b: SourceSpan, tolerance: Double = 1e-9) -> Bool {
        abs(a.recordingStart - b.recordingStart) < tolerance
            && abs(a.recordingEnd - b.recordingEnd) < tolerance
            && abs(a.sourceStart - b.sourceStart) < tolerance
            && abs(a.sourceEnd - b.sourceEnd) < tolerance
    }
}
