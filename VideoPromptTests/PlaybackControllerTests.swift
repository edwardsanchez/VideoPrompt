import AVFoundation
import Foundation
import Testing
@testable import VideoPrompt

@MainActor
final class SnapshotRecorder {
    private(set) var snapshots: [PlaybackSnapshot] = []
    func append(_ snapshot: PlaybackSnapshot) { snapshots.append(snapshot) }
}

@MainActor
@Suite(.serialized)
struct PlaybackControllerTests {
    private func makeController(url: URL) async throws -> PlaybackController {
        let metadata = try await VideoMetadata.load(from: url)
        return PlaybackController(source: VideoSource(url: url, metadata: metadata))
    }

    /// Waits until the in-flight exact seek to `target` has landed.
    private func settle(_ controller: PlaybackController, at target: Double) async -> Bool {
        await waitUntil {
            abs(controller.player.currentTime().seconds - target) < 1e-6
                && abs(controller.currentTime - target) < 1e-6
                && abs(controller.position - target) < 1e-6
        }
    }

    private func step(_ controller: PlaybackController, by delta: Int, expectingFrame frame: Int, index: FrameIndex,
                      sourceLocation: SourceLocation = #_sourceLocation) async {
        controller.stepFrame(by: delta)
        let target = index.presentationTimes[frame].seconds
        let settled = await settle(controller, at: target)
        #expect(settled, "Seek to frame \(frame) didn't settle", sourceLocation: sourceLocation)
        #expect(controller.currentFrameNumber == frame + 1, sourceLocation: sourceLocation)
        #expect(CMTimeCompare(controller.player.currentTime(), index.presentationTimes[frame]) == 0,
                "Player at \(controller.player.currentTime().seconds), expected \(target)", sourceLocation: sourceLocation)
    }

    // MARK: Indexing

    @Test func frameIndexBecomesReadyForConstantFrameRateClip() async throws {
        let media = try TestMedia()
        let controller = try await makeController(url: try await media.constantFrameRateClip())
        defer { controller.invalidate() }

        let index = try #require(await controller.waitForFrameIndex())

        #expect(index.frameCount == TestMedia.constantFrameCount)
        #expect(controller.frameIndexState == .ready(index))
        #expect(controller.frameCount == TestMedia.constantFrameCount)
        #expect(controller.currentFrameNumber == 1)
    }

    @Test func failedIndexingIsReported() async throws {
        struct Failure: LocalizedError { var errorDescription: String? { "boom" } }
        let media = try TestMedia()
        let url = try await media.constantFrameRateClip()
        let metadata = try await VideoMetadata.load(from: url)
        let controller = PlaybackController(source: VideoSource(url: url, metadata: metadata)) { _ in throw Failure() }
        defer { controller.invalidate() }

        #expect(await controller.waitForFrameIndex() == nil)
        #expect(controller.frameIndexState == .failed("boom"))
        #expect(controller.currentFrameNumber == nil)
        #expect(controller.frameCount == nil)
    }

    // MARK: Stepping

    @Test func steppingConstantFrameRateLandsOnExactFrames() async throws {
        let media = try TestMedia()
        let controller = try await makeController(url: try await media.constantFrameRateClip())
        defer { controller.invalidate() }
        let index = try #require(await controller.waitForFrameIndex())

        await step(controller, by: 1, expectingFrame: 1, index: index)
        await step(controller, by: 1, expectingFrame: 2, index: index)
        await step(controller, by: 5, expectingFrame: 7, index: index)
        await step(controller, by: -1, expectingFrame: 6, index: index)
    }

    @Test func steppingVariableFrameRateVisitsEveryWrittenTimestamp() async throws {
        let media = try TestMedia()
        let controller = try await makeController(url: try await media.variableFrameRateClip())
        defer { controller.invalidate() }
        let index = try #require(await controller.waitForFrameIndex())
        #expect(index.frameCount == TestMedia.variableTimes.count)

        for frame in 1..<index.frameCount {
            await step(controller, by: 1, expectingFrame: frame, index: index)
        }
        for frame in stride(from: index.frameCount - 2, through: 0, by: -1) {
            await step(controller, by: -1, expectingFrame: frame, index: index)
        }
    }

    @Test func steppingClampsAtBothEnds() async throws {
        let media = try TestMedia()
        let controller = try await makeController(url: try await media.constantFrameRateClip())
        defer { controller.invalidate() }
        let index = try #require(await controller.waitForFrameIndex())
        let last = index.frameCount - 1

        await step(controller, by: -1, expectingFrame: 0, index: index)

        controller.seek(to: controller.duration)
        #expect(await settle(controller, at: controller.duration))
        #expect(controller.currentFrameNumber == index.frameCount)

        await step(controller, by: 1, expectingFrame: last, index: index)
        await step(controller, by: 10, expectingFrame: last, index: index)
        await step(controller, by: -1, expectingFrame: last - 1, index: index)
    }

    @Test func rapidStepsCoalesceToTheLatestTarget() async throws {
        let media = try TestMedia()
        let controller = try await makeController(url: try await media.variableFrameRateClip())
        defer { controller.invalidate() }
        let index = try #require(await controller.waitForFrameIndex())

        for _ in 0..<4 { controller.stepFrame(by: 1) }
        #expect(controller.currentFrameNumber == 5)
        #expect(await settle(controller, at: index.presentationTimes[4].seconds))
        #expect(controller.currentFrameNumber == 5)
    }

    // MARK: Seeking

    @Test(arguments: [true, false])
    func releasingScrubberStaysPaused(startPlaying: Bool) async throws {
        let media = try TestMedia()
        let controller = try await makeController(url: try await media.constantFrameRateClip())
        defer { controller.invalidate() }
        _ = try #require(await controller.waitForFrameIndex())
        let recorder = SnapshotRecorder()
        controller.onPositionChange = { recorder.append($0) }
        if startPlaying {
            controller.play()
            try #require(await waitUntil { controller.player.currentTime().seconds > 0.1 })
        }

        controller.beginScrubbing()
        controller.scrub(to: 1.5)
        controller.scrub(to: 1.0)
        controller.endScrubbing()

        #expect(!controller.isScrubbing)
        #expect(!controller.isPlaying)
        #expect(controller.player.rate == 0)
        #expect(recorder.snapshots.last == PlaybackSnapshot(time: 1, rate: 0))
        #expect(await settle(controller, at: 1))
        #expect(controller.currentFrameNumber == 31)
        controller.togglePlayPause()
        #expect(await waitUntil { controller.player.currentTime().seconds > 1.1 })
    }

    @Test func seekUpdatesCurrentFrame() async throws {
        let media = try TestMedia()
        let controller = try await makeController(url: try await media.constantFrameRateClip())
        defer { controller.invalidate() }
        _ = try #require(await controller.waitForFrameIndex())
        let recorder = SnapshotRecorder()
        controller.onPositionChange = { recorder.append($0) }

        controller.seek(to: 1.0)
        #expect(controller.currentFrameNumber == 31)
        #expect(await settle(controller, at: 1.0))
        #expect(controller.currentFrameNumber == 31)
        #expect(recorder.snapshots.last == PlaybackSnapshot(time: 1.0, rate: 0))

        controller.seek(to: 1.01)
        #expect(await settle(controller, at: 1.01))
        #expect(controller.currentFrameNumber == 31)

        controller.seek(to: -4)
        #expect(await settle(controller, at: 0))
        #expect(controller.currentFrameNumber == 1)
    }

    @Test func seekOnVariableFrameRateClipUsesWrittenTimestamps() async throws {
        let media = try TestMedia()
        let controller = try await makeController(url: try await media.variableFrameRateClip())
        defer { controller.invalidate() }
        _ = try #require(await controller.waitForFrameIndex())

        controller.seek(to: 0.5)
        #expect(await settle(controller, at: 0.5))
        #expect(controller.currentFrameNumber == 4)

        controller.seek(to: 0.51)
        #expect(await settle(controller, at: 0.51))
        #expect(controller.currentFrameNumber == 4)
    }

    // MARK: Transport

    @Test func playThenPauseReportsThroughCallback() async throws {
        let media = try TestMedia()
        let controller = try await makeController(url: try await media.constantFrameRateClip())
        defer { controller.invalidate() }
        let index = try #require(await controller.waitForFrameIndex())
        let recorder = SnapshotRecorder()
        controller.onPositionChange = { recorder.append($0) }

        controller.play()
        #expect(controller.isPlaying)
        #expect(recorder.snapshots.last?.rate == 1)
        #expect(await waitUntil { controller.player.currentTime().seconds > 0.2 })

        controller.togglePlayPause()
        #expect(!controller.isPlaying)
        let paused = try #require(recorder.snapshots.last)
        #expect(paused.rate == 0)
        #expect(paused.time > 0.2)
        #expect(paused.time == controller.currentTime)
        #expect(controller.currentFrameNumber == index.frameIndex(at: controller.currentTime) + 1)
        #expect(recorder.snapshots.count == 2)
    }

    @Test func playbackStopsAtEndAndReportsIt() async throws {
        let media = try TestMedia()
        let controller = try await makeController(url: try await media.constantFrameRateClip())
        defer { controller.invalidate() }
        _ = try #require(await controller.waitForFrameIndex())
        let recorder = SnapshotRecorder()

        controller.seek(to: 1.8)
        #expect(await settle(controller, at: 1.8))
        controller.onPositionChange = { recorder.append($0) }
        controller.play()

        let stopped = await waitUntil(timeout: .seconds(5)) { !controller.isPlaying }
        #expect(stopped, "player rate \(controller.player.rate), time \(controller.player.currentTime().seconds), timeControl \(controller.player.timeControlStatus.rawValue), currentTime \(controller.currentTime)")
        #expect(recorder.snapshots.last?.rate == 0)
        #expect(controller.currentFrameNumber == TestMedia.constantFrameCount)
    }

    @Test func stepWhilePlayingPauses() async throws {
        let media = try TestMedia()
        let controller = try await makeController(url: try await media.constantFrameRateClip())
        defer { controller.invalidate() }
        _ = try #require(await controller.waitForFrameIndex())

        controller.play()
        #expect(await waitUntil { controller.player.currentTime().seconds > 0.1 })
        controller.stepFrame(by: 1)
        #expect(!controller.isPlaying)
        #expect(controller.player.rate == 0)
    }

    @Test func invalidateIsSafeAndRepeatable() async throws {
        let media = try TestMedia()
        let controller = try await makeController(url: try await media.constantFrameRateClip())
        _ = await controller.waitForFrameIndex()
        let recorder = SnapshotRecorder()
        controller.onPositionChange = { recorder.append($0) }
        controller.play()

        controller.invalidate()
        controller.invalidate()

        #expect(controller.player.rate == 0)
        #expect(controller.onPositionChange == nil)
        controller.seek(to: 1)
        controller.stepFrame(by: 1)
        #expect(recorder.snapshots.count == 1)
    }

    @Test func invalidateDuringIndexingDoesNotCrash() async throws {
        let media = try TestMedia()
        let controller = try await makeController(url: try await media.variableFrameRateClip())
        controller.invalidate()
        _ = await controller.waitForFrameIndex()
    }
}
