import CoreMedia
import Foundation
import Observation
import SwiftUI

/// The single source of truth for one video window. Menu commands, toolbar items, and
/// on-screen controls all call through here.
@Observable
final class VideoWindowModel {
    let source: VideoSource
    let playback: PlaybackController?
    let capture: FeedbackCaptureController

    /// Shows the discard confirmation for this window.
    var isConfirmingDiscard = false

    init(
        source: VideoSource,
        recorder: any AudioRecording,
        transcriptionFactory: any TranscriptionServiceFactory,
        frameIndexBuilder: @escaping @Sendable (URL) async throws -> FrameIndex = FrameIndexer.buildIndex(for:)
    ) {
        self.source = source
        let playback = source.isStillImage ? nil : PlaybackController(source: source, frameIndexBuilder: frameIndexBuilder)
        self.playback = playback
        capture = FeedbackCaptureController(
            source: source,
            recorder: recorder,
            transcriptionFactory: transcriptionFactory,
            frameIndex: { [weak playback] in if source.isStillImage { FrameIndex(presentationTimes: [.zero]) } else { await playback?.waitForFrameIndex() } },
            playbackSnapshot: { [weak playback] in playback?.snapshot() ?? PlaybackSnapshot(time: 0, rate: 0) }
        )
        playback?.onPositionChange = { [weak self] snapshot in
            self?.capture.playbackDidChange(snapshot)
        }
    }

    var canAnnotate: Bool { capture.isRecording }

    /// Marks anchored to the frame currently on screen.
    var visibleMarks: [Mark] {
        let marks = capture.marks
        guard !marks.isEmpty else { return [] }
        guard let playback else { return marks }
        if let index = playback.frameIndex {
            let frame = index.frameIndex(at: playback.currentTime)
            return marks.filter { index.frameIndex(at: $0.anchor.sourceTime) == frame }
        }
        let tolerance = 0.5 / max(source.metadata.nominalFrameRate, 1)
        return marks.filter { abs($0.anchor.sourceTime - playback.currentTime) < tolerance }
    }

    /// Identifies the frame on screen, so views can react when it changes.
    var currentFrameKey: Int {
        guard let playback else { return 0 }
        if let index = playback.frameIndex {
            return index.frameIndex(at: playback.currentTime)
        }
        return Int((playback.currentTime * 1000).rounded())
    }

    // MARK: Annotation

    /// Captures the anchor when a click or drag begins on the video.
    func beginMark() -> MarkAnchor? {
        capture.makeAnchor(sourceTime: playback?.position ?? 0)
    }

    @discardableResult
    func commitMark(_ shape: MarkShape, anchor: MarkAnchor) -> Mark? {
        capture.addMark(shape, anchor: anchor)
    }

    func requestDiscard() {
        guard capture.canDiscard else { return }
        isConfirmingDiscard = true
    }

    // MARK: Lifecycle

    /// Runs when the window closes and releases its model.
    isolated deinit {
        close()
    }

    func close() {
        capture.invalidate()
        playback?.invalidate()
    }
}

extension FocusedValues {
    /// The video window that menu commands act on.
    @Entry var videoWindow: VideoWindowModel?
}
