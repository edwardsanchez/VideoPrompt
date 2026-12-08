import AVFoundation
import Foundation
import Testing
@testable import VideoPrompt

struct VideoOpeningTests {
    @Test(arguments: [AVFileType.mov, AVFileType.mp4])
    func metadataLoadsForSupportedContainers(fileType: AVFileType) async throws {
        let media = try TestMedia()
        let url = try await media.constantFrameRateClip(fileType: fileType)

        let metadata = try await VideoMetadata.load(from: url)

        #expect(abs(metadata.duration - TestMedia.constantDuration) < 0.01)
        #expect(metadata.presentationSize == TestMedia.size)
        #expect(abs(metadata.nominalFrameRate - Double(TestMedia.constantFrameRate)) < 0.5)
    }

    @Test func variableFrameRateClipOpens() async throws {
        let media = try TestMedia()
        let url = try await media.variableFrameRateClip()

        let metadata = try await VideoMetadata.load(from: url)

        #expect(abs(metadata.duration - TestMedia.variableDuration) < 0.01)
        #expect(metadata.presentationSize == TestMedia.size)
    }

    @Test func garbageFileIsRejectedAsUnsupportedOrUnreadable() async throws {
        let media = try TestMedia()
        let url = try media.garbageFile()

        let error = await #expect(throws: VideoOpenError.self) {
            try await VideoMetadata.load(from: url)
        }
        #expect(error == .unsupported(fileName: "garbage.mov") || error == .unreadable(fileName: "garbage.mov"))
    }

    @Test func audioOnlyFileReportsMissingVideoTrack() async throws {
        let media = try TestMedia()
        let url = try media.audioOnlyFile()

        let error = await #expect(throws: VideoOpenError.self) {
            try await VideoMetadata.load(from: url)
        }
        #expect(error == .noVideoTrack(fileName: "audio-only.m4a"))
    }

    @Test func missingFileIsRejected() async throws {
        let media = try TestMedia()
        let url = media.directory.appending(path: "missing.mov")

        let error = await #expect(throws: VideoOpenError.self) {
            try await VideoMetadata.load(from: url)
        }
        #expect(error == .unreadable(fileName: "missing.mov") || error == .unsupported(fileName: "missing.mov"))
    }

    @Test func errorsDescribeTheFile() {
        let error = VideoOpenError.noVideoTrack(fileName: "clip.m4a")
        #expect(error.errorDescription?.contains("clip.m4a") == true)
        #expect(error.recoverySuggestion != nil)
    }
}
