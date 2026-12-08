import AVFoundation
import Foundation
import Testing
@testable import VideoPrompt

struct FrameIndexTests {
    // MARK: Indexing real media

    @Test(arguments: [AVFileType.mov, AVFileType.mp4])
    func constantFrameRateClipCountsEveryFrame(fileType: AVFileType) async throws {
        let media = try TestMedia()
        let url = try await media.constantFrameRateClip(fileType: fileType)

        let index = try await FrameIndexer.buildIndex(for: url)

        #expect(index.frameCount == TestMedia.constantFrameCount)
        let seconds = index.presentationTimes.map(\.seconds)
        for (stored, written) in zip(seconds, TestMedia.constantTimes) {
            #expect(abs(stored - written) < 1e-6)
        }
    }

    @Test func variableFrameRateClipUsesActualTimestamps() async throws {
        let media = try TestMedia()
        let url = try await media.variableFrameRateClip()

        let index = try await FrameIndexer.buildIndex(for: url)

        #expect(index.frameCount == TestMedia.variableTimes.count)
        #expect(index.presentationTimes.map(\.seconds) .elementsEqual(TestMedia.variableTimes) { abs($0 - $1) < 1e-6 })
        // A uniform-rate assumption would put 0.5 s at frame 2; the written timestamps put it at frame 3.
        #expect(index.frameIndex(at: 0.5) == 3)
        #expect(index.frameIndex(at: 0.51) == 3)
        #expect(index.frameIndex(at: 0.52) == 4)
        #expect(index.frameIndex(at: 1.95) == TestMedia.variableTimes.count - 1)
    }

    @Test func indexingNonVideoFileThrows() async throws {
        let media = try TestMedia()
        let audio = try media.audioOnlyFile()
        let garbage = try media.garbageFile()

        await #expect(throws: (any Error).self) { try await FrameIndexer.buildIndex(for: audio) }
        await #expect(throws: (any Error).self) { try await FrameIndexer.buildIndex(for: garbage) }
    }

    // MARK: Lookup

    private let index = FrameIndex(presentationTimes: [0, 0.1, 0.15, 0.5, 1.0].map(TestMedia.cmTime))

    @Test func exactPresentationTimeMapsToThatFrame() {
        #expect(index.frameIndex(at: 0) == 0)
        #expect(index.frameIndex(at: 0.1) == 1)
        #expect(index.frameIndex(at: 0.15) == 2)
        #expect(index.frameIndex(at: 0.5) == 3)
        #expect(index.frameIndex(at: 1.0) == 4)
    }

    @Test func timeBetweenFramesMapsToEarlierFrame() {
        #expect(index.frameIndex(at: 0.05) == 0)
        #expect(index.frameIndex(at: 0.149) == 1)
        #expect(index.frameIndex(at: 0.4999) == 2)
        #expect(index.frameIndex(at: 0.99) == 3)
    }

    @Test func toleratesTinyClockDrift() {
        #expect(index.frameIndex(at: 0.5 - 1e-7) == 3)
    }

    @Test func timesOutsideTheClipClampToFirstAndLastFrames() {
        #expect(index.frameIndex(at: -1) == 0)
        #expect(index.frameIndex(at: 1.5) == 4)
        #expect(index.frameIndex(at: .infinity) == 4)
    }

    @Test func presentationTimeOfFrameClampsIndex() {
        #expect(index.presentationTime(ofFrame: 3) == TestMedia.cmTime(0.5))
        #expect(index.presentationTime(ofFrame: -5) == TestMedia.cmTime(0))
        #expect(index.presentationTime(ofFrame: 99) == TestMedia.cmTime(1.0))
    }

    @Test func initSortsAndRemovesDuplicatesAndInvalidTimes() {
        let index = FrameIndex(presentationTimes: [
            TestMedia.cmTime(0.5), TestMedia.cmTime(0), .invalid, TestMedia.cmTime(0.5),
            CMTime(value: 1, timescale: 10), TestMedia.cmTime(0.1),
        ])
        #expect(index.presentationTimes.map(\.seconds) == [0, 0.1, 0.5])
        #expect(index.frameCount == 3)
    }

    @Test func emptyIndexReturnsFrameZero() {
        #expect(FrameIndex(presentationTimes: []).frameIndex(at: 3) == 0)
    }
}
