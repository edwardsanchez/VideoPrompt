import AppKit
import Foundation
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import VideoPrompt

@MainActor
struct ImageBatchTests {
    private func makeImage(_ url: URL, type: UTType = .png, orientation: Int = 1, width: Int = 120, height: Int = 80) throws {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try #require(context.makeImage()), [kCGImagePropertyOrientation: orientation] as CFDictionary)
        #expect(CGImageDestinationFinalize(dest))
    }

    private func document(in root: URL) async throws -> URL {
        let a = root.appending(path: "First design.png")
        let b = root.appending(path: "Rotation.jpg")
        try makeImage(a)
        try makeImage(b, type: .jpeg, orientation: 6)
        return try await BatchStore.create(urls: [a, b, a], in: root)
    }

    private func window(_ snapshot: BatchSnapshot, mic: ManualClockRecorder,
                        factory: any TranscriptionServiceFactory) -> ImageBatchModel {
        ImageBatchModel(snapshot: snapshot, makeRecorder: { url in
            mic.destination = url
            return mic
        }, factory: factory)
    }

    @Test func externalOpenGroupsOnlyImagesFromOneRequest() async throws {
        let media = try TestMedia()
        let root = media.directory
        let a = root.appending(path: "Zebra.JPEG")
        let b = root.appending(path: "Apple.png")
        let video = root.appending(path: "Clip.mov")
        let saved = root.appending(path: "Review.vpbatch")
        try makeImage(a, type: .jpeg)
        try makeImage(b)
        for files in [[a], [b], [video], [saved], [a, b, video], [saved, a]] {
            let result = try await DocumentOpenDelegate.documents(for: files, in: root)
            #expect(result == files)
        }
        let result = try await DocumentOpenDelegate.documents(for: [a, b], in: root)
        try #require(result.count == 1)
        let snapshot = try await BatchStore.open(result[0], in: root)
        #expect(snapshot.images.map(\.name) == ["Zebra.JPEG", "Apple.png"])
    }

    @Test func opensHeadersAndDecodesOrientedPreviews() async throws {
        let media = try TestMedia()
        let doc = try await document(in: media.directory)
        let snapshot = try await BatchStore.open(doc, in: media.directory)
        #expect(snapshot.images.map(\.name) == ["First design.png", "Rotation.jpg"])
        #expect(snapshot.images.map(\.size) == [CGSize(width: 120, height: 80), CGSize(width: 80, height: 120)])
        let thumbnail = try await snapshot.images[1].decode(maxPixels: 60)
        #expect(thumbnail.bitmap.width == 40 && thumbnail.bitmap.height == 60)
        #expect(thumbnail.sourceSize == CGSize(width: 80, height: 120))
        let detail = try await snapshot.images[1].decode(maxPixels: 8192)
        #expect(detail.bitmap.width == 80 && detail.bitmap.height == 120)
        let broken = try media.garbageFile()
        await #expect(throws: VideoOpenError.self) { try await BatchStore.create(urls: [broken], in: media.directory) }
        await #expect(throws: CocoaError.self) { try await BatchStore.create(urls: [], in: media.directory) }
        await #expect(throws: CocoaError.self) { try await BatchStore.open(doc, in: media.directory.appending(path: "elsewhere")) }
    }

    @Test func replacedImageUsesCurrentAspectRatioAndExportDimensions() async throws {
        let media = try TestMedia()
        let doc = try await document(in: media.directory)
        let original = try Data(contentsOf: doc)
        let snapshot = try await BatchStore.open(doc, in: media.directory)
        let url = snapshot.images[0].url
        try makeImage(url, width: 100, height: 400)
        let replacement = try Data(contentsOf: url)
        let image = try await snapshot.images[0].decode(maxPixels: 8192)
        #expect(image.bitmap.width == 100 && image.bitmap.height == 400)
        let thumbnail = try await snapshot.images[0].decode(maxPixels: 128)
        #expect(thumbnail.bitmap.width == 32 && thumbnail.bitmap.height == 128)
        #expect(thumbnail.sourceSize == CGSize(width: 100, height: 400))

        var reopened = try await BatchStore.open(doc, in: media.directory)
        let mark = Mark(shape: .point(.init(x: 0.75, y: 0.5)), anchor: .init(recordingTime: 0, sourceTime: 0))
        reopened.progress.takes = [.init(id: UUID(), startedAt: .now, visits: [.init(image: 0, time: 0)],
                                         marks: [.init(image: 0, mark: mark)], duration: 1)]
        let model = window(reopened, mic: ManualClockRecorder(), factory: StubTranscription(.failure(StubTranscriptionError())))
        defer { model.close() }
        let frame = CGRect(x: 0, y: 0, width: 400, height: 240)
        let host = NSHostingView(rootView: BatchStage(model: model, index: 0).frame(width: 400, height: 240))
        let offscreen = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        offscreen.contentView = host
        defer { offscreen.contentView = nil }
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        func pixel(_ x: Int) -> NSColor? {
            bitmap.colorAt(x: x * bitmap.pixelsWide / 400, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB)
        }
        try #require(await waitUntil {
            host.layoutSubtreeIfNeeded()
            host.cacheDisplay(in: host.bounds, to: bitmap)
            guard let left = pixel(180), let point = pixel(215) else { return false }
            // The saved mark is three quarters across the 60-point-wide image.
            return left.redComponent > 0.9 && point.redComponent > 0.9 && point.greenComponent < 0.4
        })
        // A 1:4 image fits into 60 × 240 points, centered at x = 200.
        #expect(try #require(pixel(168)).redComponent < 0.1)
        #expect(try #require(pixel(172)).redComponent > 0.9)
        #expect(try #require(pixel(228)).redComponent > 0.9)
        #expect(try #require(pixel(232)).redComponent < 0.1)

        let folder = try await BatchExport.write(snapshot, in: media.directory)
        let feedback = try FeedbackExport.decoder().decode(FeedbackExport.self, from: Data(
            contentsOf: folder.appending(component: "001 First design Feedback.json")))
        #expect(feedback.source.width == 100 && feedback.source.height == 400)
        struct Review: Decodable { let images: [FeedbackExport] }
        let review = try FeedbackExport.decoder().decode(Review.self, from: Data(contentsOf: folder.appending(path: "Review.json")))
        #expect(review.images.first?.source == feedback.source)
        #expect(try Data(contentsOf: url) == replacement)
        #expect(try Data(contentsOf: doc) == original)
    }

    @Test func exclusionDecision() async throws {
        let media = try TestMedia()
        let doc = try await document(in: media.directory)
        let old = Data(#"{"selection":0,"approved":[0],"takes":[]}"#.utf8)
        try old.write(to: doc.deletingLastPathComponent().appending(path: "Progress.json"))
        let snapshot = try await BatchStore.open(doc, in: media.directory)
        let model = window(snapshot, mic: ManualClockRecorder(), factory: StubTranscription(.failure(StubTranscriptionError())))
        #expect(model.isApproved && !model.isExcluded)
        model.toggleExclusion()
        #expect(model.index == 1 && model.progress.approved.isEmpty)
        model.toggleExclusion()
        #expect(model.isExcluded && model.index == 1)
        model.toggleApproval()
        #expect(model.isApproved && !model.isExcluded)
        model.select(0)
        model.toggleExclusion()
        #expect(model.index == 0 && !model.isExcluded)
        model.toggleExclusion()
        model.close()
        let saved = try await BatchStore.open(doc, in: media.directory)
        #expect(saved.progress.excluded == [0] && saved.progress.approved == [1])
        let resumed = window(saved, mic: ManualClockRecorder(), factory: StubTranscription(.failure(StubTranscriptionError())))
        defer { resumed.close() }
        resumed.finishReview()
        try #require(await waitUntil { resumed.exportedFolder != nil })
        let folder = try #require(resumed.exportedFolder)
        let data = try Data(contentsOf: folder.appending(path: "Review.json"))
        let review = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let items = try #require(review["images"] as? [[String: Any]])
        #expect(items.compactMap { $0["excluded"] as? Bool } == [true, false])
        #expect(items.compactMap { $0["approved"] as? Bool } == [false, true])
        let name = try #require(items.first?["feedbackFile"] as? String)
        let individual = try Data(contentsOf: folder.appending(path: name))
        let item = try #require(JSONSerialization.jsonObject(with: individual) as? [String: Any])
        #expect(item["excluded"] as? Bool == true)
        #expect(FileManager.default.fileExists(atPath: saved.images[0].url.path))
    }

    @Test func approvalsAdvanceRevokeStayInBoundsAndSurviveClosingWithoutSpeech() async throws {
        let media = try TestMedia()
        let doc = try await document(in: media.directory)
        let snapshot = try await BatchStore.open(doc, in: media.directory)
        let mic = ManualClockRecorder()
        let service = StubTranscription(.failure(StubTranscriptionError()))
        let model = window(snapshot, mic: mic, factory: service)
        model.select(-1)
        #expect(model.index == 0 && !model.isApproved)
        #expect(model.beginMark() == nil)
        model.toggleApproval()
        #expect(model.index == 1 && !model.isApproved)
        model.toggleApproval()
        #expect(model.index == 1 && model.isApproved)
        model.select(2)
        #expect(model.index == 1)
        model.selection = 0
        #expect(model.isApproved)
        model.toggleApproval()
        #expect(!model.isApproved && model.index == 0)
        model.selection = 1
        model.close()
        let restored = try await BatchStore.open(doc, in: media.directory)
        #expect(restored.progress.approved == [1])
        #expect(restored.progress.selection == 1)
        let resumed = window(restored, mic: mic, factory: service)
        resumed.finishReview()
        try #require(await waitUntil { resumed.exportedFolder != nil })
        #expect(service.requestedAudio.isEmpty)
        #expect(!mic.isRecording)
        let folder = try #require(resumed.exportedFolder)
        let original = try Data(contentsOf: folder.appending(path: "Review.json"))
        resumed.toggleApproval()
        resumed.finishReview()
        try #require(await waitUntil { resumed.exportedFolder != nil })
        #expect(resumed.exportedFolder?.lastPathComponent == "Image Batch Feedback 2")
        #expect(try Data(contentsOf: folder.appending(path: "Review.json")) == original)
        resumed.close()
    }

    @Test func timedWordsMarksRevisitsAndPauseShareOneAudioClock() async throws {
        let media = try TestMedia()
        let doc = try await document(in: media.directory)
        let snapshot = try await BatchStore.open(doc, in: media.directory)
        let original = try snapshot.images.map { try Data(contentsOf: $0.url) }
        let mic = ManualClockRecorder()
        let factory = StubTranscription(.success(TranscriptionOutput(locale: "en-US", segments: [
            .init(text: "Thicker here then smaller.", start: 0, end: 6, words: [
                .init(text: "Thicker", start: 0, end: 1, confidence: 0.75),
                .init(text: "here", start: 1.5, end: 2.5),
                .init(text: "then", start: 3, end: 3.5),
                .init(text: "smaller.", start: 5, end: 6)
            ])
        ])))
        let model = window(snapshot, mic: mic, factory: factory)
        await model.beginRecording()
        let takeID = try #require(model.progress.takes.first?.id)
        mic.currentTime = 1
        let anchor = try #require(model.beginMark())
        mic.currentTime = 2
        model.select(1)
        model.commitMark(.point(.init(x: 0.2, y: 0.3)), anchor: anchor, image: 0, takeID: takeID)
        #expect(model.marks(for: 1).isEmpty)
        mic.currentTime = 3
        model.commitMark(.rectangle(.init(x: 0.3, y: 0.4, width: 0.2, height: 0.2)),
                         anchor: try #require(model.beginMark()), image: 1, takeID: takeID)
        mic.currentTime = 4
        model.select(0)
        #expect(model.marks(for: 0).count == 1)
        mic.currentTime = 6
        model.pause()
        #expect(model.beginMark() == nil)
        #expect(model.recordTitle == "Resume Recording")
        try #require(await waitUntil { model.transcripts.count == 1 })
        #expect(!FileManager.default.fileExists(atPath: snapshot.store.audioURL(takeID).path(percentEncoded: false)))
        #expect(model.exportedFolder == nil)
        model.select(1)
        factory.result = .success(.init(locale: "en-US", segments: [.init(text: "Round it.", start: 0.1, end: 1)]))
        await model.beginRecording()
        #expect(model.commitMark(.point(.init(x: 0, y: 0)), anchor: anchor, image: 0, takeID: takeID) == nil)
        mic.currentTime = 0.5
        model.commitMark(.point(.init(x: 0.5, y: 0.5)), anchor: try #require(model.beginMark()),
                         image: 1, takeID: model.progress.takes.last?.id)
        mic.currentTime = 1
        model.finishReview()
        #expect(!mic.isRecording)
        try #require(await waitUntil { model.exportedFolder != nil })
        let folder = try #require(model.exportedFolder)
        model.close()
        let restored = try await BatchStore.open(doc, in: media.directory)
        #expect(restored.transcripts.count == 2)
        let report = try BatchExport(snapshot: restored)
        let feedback = try report.images.map { item in
            try FeedbackExport.decoder().decode(FeedbackExport.self, from: Data(contentsOf: folder.appending(component: item.feedbackFile)))
        }
        #expect(feedback[0].navigation.map(\.audioStartSeconds) == [0, 4])
        #expect(feedback[0].navigation.map(\.audioEndSeconds) == [2, 6])
        #expect(feedback[1].navigation.map(\.audioStartSeconds) == [2, 6])
        #expect(feedback[0].transcript.map(\.text) == ["Thicker", "smaller."])
        #expect(feedback[0].transcript.first?.words.first?.confidence == 0.75)
        #expect(feedback[1].transcript.map(\.text) == ["here then", "Round it."])
        #expect(feedback[1].transcript.map(\.audioStartSeconds) == [1.5, 6.1])
        #expect(feedback[1].recording.durationSeconds == 7)
        #expect(feedback[0].marks.map(\.audioTimeSeconds) == [1])
        #expect(feedback[1].marks.map(\.audioTimeSeconds) == [3, 6.5])
        #expect(feedback[1].marks.first?.rectangle?.width == 0.2)
        #expect(feedback[1].source.width == 80 && feedback[1].source.height == 120)
        #expect(feedback.map(\.source.path) == snapshot.images.map { $0.url.path(percentEncoded: false) })
        #expect(try snapshot.images.map { try Data(contentsOf: $0.url) } == original)
    }
}

extension ImageBatchTests {
    @Test func microphoneInterruptionPreservesBatchTake() async throws {
        let media = try TestMedia()
        let doc = try await document(in: media.directory)
        let snapshot = try await BatchStore.open(doc, in: media.directory)
        let mic = ManualClockRecorder()
        let model = window(snapshot, mic: mic, factory: StubTranscription(.failure(StubTranscriptionError())))
        await model.beginRecording()
        mic.currentTime = 2
        mic.onInterruption?(.inputUnavailable)
        #expect(!model.isRecording && model.canRecord)
        #expect(model.recordingError?.contains("microphone") == true)
        #expect(model.progress.takes.first?.duration == 2)
        model.close()
    }

    @Test func deniedMicrophoneDoesNotLoseSelectionOrApprovals() async throws {
        let media = try TestMedia()
        let doc = try await document(in: media.directory)
        let snapshot = try await BatchStore.open(doc, in: media.directory)
        let mic = ManualClockRecorder()
        let model = window(snapshot, mic: mic, factory: StubTranscription(.failure(StubTranscriptionError())))
        model.toggleApproval()
        mic.permissionGranted = false
        await model.beginRecording()
        #expect(!model.isRecording && model.canRecord)
        #expect(model.recordingError?.contains("microphone") == true)
        #expect(model.index == 1 && model.progress.approved == [0])
        #expect(model.progress.takes.isEmpty)
        model.close()
    }

    @Test func failedTranscriptionAndClosingLiveKeepRemainingTakesForRetry() async throws {
        let media = try TestMedia()
        let doc = try await document(in: media.directory)
        let snapshot = try await BatchStore.open(doc, in: media.directory)
        let mic = ManualClockRecorder()
        let factory = StubTranscription(.failure(StubTranscriptionError()))
        let model = window(snapshot, mic: mic, factory: factory)
        await model.beginRecording()
        mic.currentTime = 2
        model.finishReview()
        try #require(await waitUntil { model.transcriptionError != nil })
        #expect(model.exportedFolder == nil && !model.canFinish && model.canRecord)
        let first = try #require(mic.recordedFiles.first)
        #expect(FileManager.default.fileExists(atPath: first.path(percentEncoded: false)))
        model.select(1)
        await model.beginRecording()
        mic.currentTime = 1
        model.commitMark(.point(.init(x: 0.1, y: 0.8)), anchor: try #require(model.beginMark()),
                         image: 1, takeID: model.progress.takes.last?.id)
        model.close()
        #expect(!mic.isRecording)
        let restored = try await BatchStore.open(doc, in: media.directory)
        #expect(restored.progress.takes.map(\.duration) == [2, 1])
        #expect(throws: BatchError.self) { try BatchExport(snapshot: restored) }
        let reopened = window(restored, mic: mic, factory: factory)
        #expect(!reopened.isRecording && reopened.index == 1)
        #expect(reopened.marks(for: 1).count == 1)
        reopened.processPendingTakes()
        try #require(await waitUntil { reopened.transcriptionError != nil })
        factory.result = .success(.init(locale: "en", segments: [.init(text: "Fix", start: 0, end: 1)]))
        reopened.retryTranscription()
        try #require(await waitUntil { reopened.transcripts.count == 2 })
        #expect(factory.requestedAudio.suffix(2).map(\.url.lastPathComponent) == mic.recordedFiles.map(\.lastPathComponent))
        #expect(mic.recordedFiles.allSatisfy { !FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) })
        reopened.close()
        let final = try await BatchStore.open(doc, in: media.directory)
        let report = try BatchExport(snapshot: final)
        #expect(report.images.map { $0.feedback.transcript.first?.audioStartSeconds } == [0, 2])
        #expect(report.images[1].feedback.marks.first?.audioTimeSeconds == 3)
    }

    @Test(arguments: [true, false])
    func eachPauseSavesOnlyNewAudioBeforeExport(finishWhileRecording: Bool) async throws {
        let media = try TestMedia()
        let doc = try await document(in: media.directory)
        let snapshot = try await BatchStore.open(doc, in: media.directory)
        let mic = ManualClockRecorder()
        let factory = StubTranscription(.success(.init(locale: "en", segments: [])))
        let model = window(snapshot, mic: mic, factory: factory)
        defer { model.close() }

        let durations: [Double] = [480, 600, 720]
        for (index, duration) in durations.enumerated() {
            await model.beginRecording()
            #expect(mic.currentTime == 0)
            #expect(factory.requestedAudio.count == index)
            factory.result = .success(.init(locale: "en", segments: [
                .init(text: "Take \(index)", start: 0, end: 1)
            ]))
            mic.currentTime = duration
            if finishWhileRecording && index == durations.count - 1 {
                model.finishReview()
            } else {
                model.toggleRecording()
                #expect(model.isTranscribing && !model.isRecording)
                try #require(await waitUntil { model.transcripts.count == index + 1 })
                let saved = try await BatchStore.open(doc, in: media.directory)
                #expect(saved.transcripts == model.transcripts)
                #expect(factory.requestedAudio.map(\.duration) == Array(durations.prefix(index + 1)))
                #expect(model.exportedFolder == nil)
            }
        }
        if !finishWhileRecording { model.finishReview() }
        try #require(await waitUntil { model.exportedFolder != nil })
        #expect(factory.requestedAudio.map(\.duration) == durations)
        #expect(factory.requestedAudio.map(\.url) == mic.recordedFiles)
        #expect(Set(mic.recordedFiles).count == durations.count)
        let review = try BatchExport(snapshot: await BatchStore.open(doc, in: media.directory))
        let feedback = try #require(review.images.first?.feedback)
        #expect(feedback.recording.durationSeconds == 1800)
        #expect(feedback.transcript.map(\.text) == ["Take 0", "Take 1", "Take 2"])
        #expect(feedback.transcript.map(\.audioStartSeconds) == [0, 480, 1080])
    }

    @Test func resumeDuringTranscriptionAndFinishWaitsForAllTakes() async throws {
        let media = try TestMedia()
        let doc = try await document(in: media.directory)
        let snapshot = try await BatchStore.open(doc, in: media.directory)
        let mic = ManualClockRecorder()
        let gate = DelayedTranscription()
        let model = window(snapshot, mic: mic, factory: gate)
        await model.beginRecording()
        mic.currentTime = 2
        model.pause()
        try #require(await waitUntil { gate.waiting != nil })
        model.select(1)
        await model.beginRecording()
        #expect(model.isRecording && model.isTranscribing)
        mic.currentTime = 5
        model.finishReview()
        #expect(model.isFinishing && !model.canRecord && model.exportedFolder == nil)
        model.select(0)
        model.toggleApproval()
        #expect(model.index == 1 && !model.isApproved)
        gate.complete("One")
        try #require(await waitUntil { gate.waiting != nil })
        #expect(model.transcripts.count == 1 && model.exportedFolder == nil)
        gate.complete("Two")
        try #require(await waitUntil { model.exportedFolder != nil })
        model.close()
        let report = try BatchExport(snapshot: await BatchStore.open(doc, in: media.directory))
        #expect(report.images.map { $0.feedback.transcript.first?.text } == ["One", "Two"])
        #expect(report.recordings.map(\.durationSeconds) == [2, 5])
    }

    @Test func closeDuringTranscriptionIgnoresLateResult() async throws {
        let media = try TestMedia()
        let doc = try await document(in: media.directory)
        let snapshot = try await BatchStore.open(doc, in: media.directory)
        let mic = ManualClockRecorder()
        let gate = DelayedTranscription()
        let model = window(snapshot, mic: mic, factory: gate)
        await model.beginRecording()
        mic.currentTime = 1
        model.finishReview()
        try #require(await waitUntil { gate.waiting != nil })
        model.close()
        gate.complete("Late")
        try #require(await waitUntil { !model.isTranscribing })
        let restored = try await BatchStore.open(doc, in: media.directory)
        #expect(restored.transcripts.isEmpty)
        #expect(model.exportedFolder == nil)
        #expect(FileManager.default.fileExists(atPath: try #require(mic.recordedFiles.first).path(percentEncoded: false)))
    }

    @Test func untimedSpeechCrossingImagesIsFlaggedAndNeverDuplicated() async throws {
        let media = try TestMedia()
        let doc = try await document(in: media.directory)
        var snapshot = try await BatchStore.open(doc, in: media.directory)
        let id = UUID()
        snapshot.progress.takes = [.init(id: id, startedAt: .now,
                                         visits: [.init(image: 0, time: 0), .init(image: 1, time: 1)], duration: 3)]
        snapshot.transcripts[id] = .init(locale: "en", segments: [
            .init(text: "First", start: 0, end: 1),
            .init(text: "Check this", start: 0.5, end: 2.5)
        ])
        let report = try BatchExport(snapshot: snapshot)
        #expect(report.images[0].feedback.transcript.map(\.text) == ["First"])
        #expect(report.images[1].feedback.transcript.map(\.text) == ["Check this"])
        #expect(!report.images[0].feedback.notes.contains { $0.contains("Verify the assignment") })
        #expect(report.images[1].feedback.notes.contains { $0.contains("Verify the assignment") })
    }

    @Test func fiveHundredSimilarNamesKeepOrderAndSeparateFiles() async throws {
        let media = try TestMedia()
        let root = media.directory
        let source = root.appending(path: "original.png")
        try makeImage(source)
        let urls = try (0..<500).map { i in
            let image = root.appending(path: String(repeating: "x", count: 48) + "-\(i).png")
            try FileManager.default.linkItem(at: source, to: image)
            return image
        }
        let document = try await BatchStore.create(urls: urls, in: root)
        let snapshot = try await BatchStore.open(document, in: root)
        let model = window(snapshot, mic: ManualClockRecorder(), factory: StubTranscription(.failure(StubTranscriptionError())))
        for _ in 0..<500 { model.toggleApproval() }
        #expect(model.index == 499 && model.isApproved)
        model.toggleApproval()
        model.close()
        let restored = try await BatchStore.open(document, in: root)
        #expect(restored.progress.approved == Set(0..<499))
        #expect(restored.progress.selection == 499)
        let folder = try await BatchExport.write(restored, in: root)
        let report = try BatchExport(snapshot: restored)
        #expect(report.images.map(\.feedback.source.path) == urls.map { $0.standardizedFileURL.path(percentEncoded: false) })
        #expect(Set(report.images.map(\.feedbackFile)).count == 500)
        #expect(try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).count == 501)
    }
}

@MainActor
private final class DelayedTranscription: TranscriptionServiceFactory, TranscriptionService {
    var waiting: CheckedContinuation<TranscriptionOutput, Never>?

    func makeService() throws -> any TranscriptionService { self }

    func transcribe(_ audio: RecordedAudio) async throws -> TranscriptionOutput {
        await withCheckedContinuation { waiting = $0 }
    }

    func complete(_ text: String) {
        waiting?.resume(returning: TranscriptionOutput(locale: "en", segments: [.init(text: text, start: 0, end: 1)]))
        waiting = nil
    }
}

extension ImageBatchTests {
    @Test func autosavePersistsLiveSelectionVisitsAndMarksWithoutClosing() async throws {
        let media = try TestMedia()
        let doc = try await document(in: media.directory)
        let snapshot = try await BatchStore.open(doc, in: media.directory)
        let mic = ManualClockRecorder()
        let model = window(snapshot, mic: mic, factory: StubTranscription(.failure(StubTranscriptionError())))
        await model.beginRecording()
        mic.currentTime = 1
        model.toggleApproval()
        mic.currentTime = 2
        model.commitMark(.point(.init(x: 0.4, y: 0.6)), anchor: try #require(model.beginMark()),
                         image: 1, takeID: model.progress.takes.last?.id)
        let saved = snapshot.store.directory.appending(path: "Progress.json")
        try #require(await waitUntil {
            guard let bytes = try? Data(contentsOf: saved) else { return false }
            return (try? JSONDecoder().decode(BatchProgress.self, from: bytes)) == model.progress
        })
        #expect(mic.isRecording && model.progress.takes.first?.visits.map(\.image) == [0, 1])
        #expect(model.progress.approved == [0])
        #expect(model.index == 1 && model.marks(for: 1).count == 1)
        model.close()
    }

    @Test func failedAutosaveAndUnavailableExportFolderHaveRetryPaths() async throws {
        let media = try TestMedia()
        let root = media.directory.appending(path: "Images", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appending(path: "Revision.png")
        try makeImage(url)
        let doc = try await BatchStore.create(urls: [url], in: media.directory)
        let snapshot = try await BatchStore.open(doc, in: media.directory)
        let model = window(snapshot, mic: ManualClockRecorder(), factory: StubTranscription(.failure(StubTranscriptionError())))
        let moved = media.directory.appending(path: "Moved")
        try FileManager.default.moveItem(at: snapshot.store.directory, to: moved)
        model.toggleApproval()
        try #require(await waitUntil { model.saveError != nil })
        #expect(!model.canFinish && model.isApproved)
        try FileManager.default.moveItem(at: moved, to: snapshot.store.directory)
        model.autosave()
        try #require(await waitUntil { model.saveError == nil })
        try FileManager.default.moveItem(at: root, to: moved)
        model.finishReview()
        try #require(await waitUntil { model.exportError != nil })
        #expect(model.canFinish && model.exportedFolder == nil)
        model.retryExport(in: media.directory)
        try #require(await waitUntil { model.exportedFolder != nil })
        #expect(model.exportError == nil)
        model.close()
        let recovered = try await BatchStore.open(doc, in: media.directory)
        #expect(recovered.progress.approved == [0])
    }
}
