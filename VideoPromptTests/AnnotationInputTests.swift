import AppKit
import CoreMedia
import Foundation
import Testing
@testable import VideoPrompt

@Suite("Annotation input")
struct AnnotationInputTests {
    let anchor = MarkAnchor(recordingTime: 1, sourceTime: 2)
    let videoSize = CGSize(width: 400, height: 300)

    @Test("A click commits a point at the mouse-down location")
    func clickMakesPoint() {
        let draft = DraftMark(tool: .point, anchor: anchor, start: NormalizedPoint(x: 0.2, y: 0.3), current: NormalizedPoint(x: 0.6, y: 0.9))
        #expect(draft.committedShape(videoSize: videoSize) == .point(NormalizedPoint(x: 0.2, y: 0.3)))
    }

    @Test("Rectangle drags normalize their corners and ignore tiny drags")
    func rectangleDrag() {
        var draft = DraftMark(tool: .rectangle, anchor: anchor, start: NormalizedPoint(x: 0.75, y: 0.5), current: NormalizedPoint(x: 0.25, y: 0.25))
        #expect(draft.committedShape(videoSize: videoSize) == .rectangle(NormalizedRect(x: 0.25, y: 0.25, width: 0.5, height: 0.25)))

        draft.current = NormalizedPoint(x: 0.755, y: 0.505)
        #expect(draft.committedShape(videoSize: videoSize) == nil)
    }

    @Test("Arrow drags keep origin then destination")
    func arrowDrag() {
        var draft = DraftMark(tool: .arrow, anchor: anchor, start: NormalizedPoint(x: 0.9, y: 0.1), current: NormalizedPoint(x: 0.1, y: 0.8))
        #expect(draft.committedShape(videoSize: videoSize) == .arrow(origin: NormalizedPoint(x: 0.9, y: 0.1), destination: NormalizedPoint(x: 0.1, y: 0.8)))

        draft.current = NormalizedPoint(x: 0.9025, y: 0.1)
        #expect(draft.committedShape(videoSize: videoSize) == nil)
    }

    @Test("S and A select rectangle and arrow; modifiers and text editing are left alone")
    func keyBindings() {
        #expect(AnnotationKeyBinding.tool(characters: "s", modifiers: [], isEditingText: false) == .rectangle)
        #expect(AnnotationKeyBinding.tool(characters: "S", modifiers: [.shift], isEditingText: false) == .rectangle)
        #expect(AnnotationKeyBinding.tool(characters: "a", modifiers: [.capsLock], isEditingText: false) == .arrow)
        #expect(AnnotationKeyBinding.tool(characters: "a", modifiers: [], isEditingText: true) == nil)
        #expect(AnnotationKeyBinding.tool(characters: "s", modifiers: [.command], isEditingText: false) == nil)
        #expect(AnnotationKeyBinding.tool(characters: "a", modifiers: [.option], isEditingText: false) == nil)
        #expect(AnnotationKeyBinding.tool(characters: "d", modifiers: [], isEditingText: false) == nil)
    }
}

@MainActor
@Suite("Video window model")
struct VideoWindowModelTests {
    static let fps: Int32 = 30

    func makeModel(recorder: ManualClockRecorder) -> VideoWindowModel {
        let source = VideoSource(
            url: URL(filePath: "/nonexistent/VideoPromptTests/clip.mov"),
            metadata: VideoMetadata(duration: 10, presentationSize: CGSize(width: 640, height: 360), nominalFrameRate: 30)
        )
        let index = FrameIndex(presentationTimes: (0..<300).map { CMTime(value: CMTimeValue($0), timescale: Self.fps) })
        return VideoWindowModel(
            source: source,
            recorder: recorder,
            transcriptionFactory: StubTranscription(.success(TranscriptionOutput(provider: .appleSpeech, model: nil, locale: nil, segments: []))),
            frameIndexBuilder: { _ in index }
        )
    }

    @Test("Marks anchor to the frame visible when the gesture began and reappear on that frame")
    func marksFollowTheirFrame() async throws {
        let recorder = ManualClockRecorder()
        let model = makeModel(recorder: recorder)
        defer { model.close() }
        _ = await model.playback.waitForFrameIndex()

        model.playback.seek(to: 2.0)
        await model.capture.beginRecording()
        recorder.currentTime = 1.25
        let anchor = try #require(model.beginMark())
        #expect(anchor.sourceTime == 2.0)
        #expect(anchor.recordingTime == 1.25)

        // The person keeps scrubbing before mouse-up; the mark stays on the original frame.
        model.playback.seek(to: 5.0)
        model.commitMark(.point(NormalizedPoint(x: 0.5, y: 0.5)), anchor: anchor)
        #expect(model.visibleMarks.isEmpty)

        model.playback.seek(to: 2.0 + 0.01)
        #expect(model.visibleMarks.count == 1)
        #expect(model.playback.currentFrameNumber == 61)
    }

    @Test("Held keys override the selected tool")
    func heldToolOverridesSelection() {
        let model = makeModel(recorder: ManualClockRecorder())
        defer { model.close() }
        model.selectedTool = .point
        #expect(model.activeTool == .point)
        model.heldTool = .arrow
        #expect(model.activeTool == .arrow)
        model.heldTool = nil
        model.selectedTool = .rectangle
        #expect(model.activeTool == .rectangle)
    }

    @Test("Playback changes while recording reach the timeline")
    func playbackChangesAreRecorded() async throws {
        let recorder = ManualClockRecorder()
        let model = makeModel(recorder: recorder)
        defer { model.close() }
        _ = await model.playback.waitForFrameIndex()
        model.playback.seek(to: 4)
        await model.capture.beginRecording()
        recorder.currentTime = 2
        model.playback.stepFrame(by: -30)
        recorder.currentTime = 3
        model.capture.stopRecording()

        let timeline = try #require(model.capture.pendingCapture?.timeline)
        let spans = timeline.spans(from: 0, to: 3)
        #expect(spans.count == 2)
        #expect(abs(spans[0].sourceStart - 4) < 1e-6)
        #expect(abs(spans[1].sourceStart - 3) < 1e-6)
        #expect(spans[1].recordingStart == 2)
        model.capture.discard()
    }
}

@Suite("Mark presence")
struct MarkPresenceTests {
    let start = Date(timeIntervalSince1970: 1_000)

    @Test("A drawn mark lingers, then expires so the next shape has a clear picture")
    func drawnMarkLingersThenExpires() {
        var presence = MarkPresence()
        let id = UUID()
        presence.didDraw(id, at: start)
        #expect(presence.isVisible(id, isOnCurrentFrame: true))
        // A just-drawn mark keeps lingering even if playback moved to another frame.
        #expect(presence.isVisible(id, isOnCurrentFrame: false))
        #expect(presence.nextExpiry == start.addingTimeInterval(MarkPresence.lingerDuration))

        presence.expire(at: start.addingTimeInterval(MarkPresence.lingerDuration - 0.1))
        #expect(presence.isVisible(id, isOnCurrentFrame: true))
        presence.expire(at: start.addingTimeInterval(MarkPresence.lingerDuration))
        #expect(!presence.isVisible(id, isOnCurrentFrame: true))
        #expect(presence.nextExpiry == nil)
    }

    @Test("Revisiting a frame shows its marks again, only on that frame")
    func revisitedMarksShowOnTheirFrame() {
        var presence = MarkPresence()
        let id = UUID()
        presence.didDraw(id, at: start)
        presence.expire(at: start.addingTimeInterval(10))
        #expect(!presence.isVisible(id, isOnCurrentFrame: true))

        let later = start.addingTimeInterval(20)
        presence.didReveal([id], at: later)
        #expect(presence.isVisible(id, isOnCurrentFrame: true))
        #expect(!presence.isVisible(id, isOnCurrentFrame: false))
        presence.expire(at: later.addingTimeInterval(MarkPresence.lingerDuration))
        #expect(!presence.isVisible(id, isOnCurrentFrame: true))
    }

    @Test("Revealing doesn't shorten a longer linger")
    func revealKeepsLongerLinger() {
        var presence = MarkPresence()
        let id = UUID()
        presence.didReveal([id], at: start.addingTimeInterval(2))
        presence.didReveal([id], at: start)
        #expect(presence.nextExpiry == start.addingTimeInterval(2 + MarkPresence.lingerDuration))
    }
}
