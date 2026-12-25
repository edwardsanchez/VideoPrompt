import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers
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

@MainActor
struct StillImageTests {
    private func makeImage(at url: URL, type: UTType, orientation: Int = 1) throws {
        let context = try #require(CGContext(data: nil, width: 120, height: 80, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 120, height: 80))
        let image = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyOrientation: orientation] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
    }

    @Test(arguments: ["png", "jpg", "jpeg"])
    func opensAndRecordsStillImages(ext: String) async throws {
        let media = try TestMedia()
        let url = media.directory.appending(path: "Design.\(ext)")
        let orientation = ext == "png" ? 1 : 6
        try makeImage(at: url, type: ext == "png" ? .png : .jpeg, orientation: orientation)
        let original = try Data(contentsOf: url)
        let metadata = try await VideoMetadata.load(from: url)
        #expect(metadata.presentationSize == (orientation == 1 ? CGSize(width: 120, height: 80) : CGSize(width: 80, height: 120)))
        let source = VideoSource(url: url, metadata: metadata)
        #expect(source.isStillImage)
        #expect(metadata.duration == 0)
        let recorder = ManualClockRecorder()
        let snapshot = try await BatchStore.openImage(url, in: media.directory.appending(path: "Reviews"))
        let model = ImageBatchModel(snapshot: snapshot, makeRecorder: { destination in
            recorder.destination = destination
            return recorder
        }, factory: StubTranscription(.success(TranscriptionOutput(locale: "en_US", segments: [
            TranscribedSegment(text: "Move this here.", start: 0, end: 4)
        ]))))
        defer { model.close() }
        await model.beginRecording()
        recorder.currentTime = 1
        let point = try #require(model.beginMark())
        model.commitMark(.point(NormalizedPoint(x: 0.2, y: 0.3)), anchor: point, image: 0, takeID: model.liveTakeID)
        recorder.currentTime = 2
        let rect = try #require(model.beginMark())
        model.commitMark(.rectangle(NormalizedRect(x: 0.4, y: 0.5, width: 0.2, height: 0.3)), anchor: rect,
                         image: 0, takeID: model.liveTakeID)
        #expect(model.marks(for: 0).count == 2)
        recorder.currentTime = 4
        model.finishReview()
        try #require(await waitUntil { model.savedFile != nil })
        let saved = try #require(model.savedFile)
        #expect(saved.lastPathComponent == "Design Feedback.json")
        let exported = try FeedbackExport.decoder().decode(FeedbackExport.self, from: Data(contentsOf: saved))
        #expect(exported.source.mediaType == "image")
        #expect(exported.source.frameCount == 1)
        #expect(exported.source.durationSeconds == 0)
        #expect(exported.marks.map(\.audioTimeSeconds) == [1, 2])
        #expect(exported.marks.map(\.source.frame) == [1, 1])
        #expect(exported.marks.allSatisfy { $0.source.seconds == 0 })
        #expect(exported.transcript.first?.sourceSpans.first?.start.frame == 1)
        #expect(exported.transcript.first?.sourceSpans.first?.audioEndSeconds == 4)
        #expect(exported.navigation.count == 1)
        #expect(exported.navigation.first?.end.seconds == 0)
        #expect(try Data(contentsOf: url) == original)
    }

    @Test(arguments: ["png", "jpg"])
    func damagedImageIsRejected(ext: String) async throws {
        let media = try TestMedia()
        let url = media.directory.appending(path: "broken.\(ext)")
        try Data("not an image".utf8).write(to: url)
        await #expect(throws: VideoOpenError.unreadable(fileName: url.lastPathComponent)) {
            try await VideoMetadata.load(from: url)
        }
    }
}
