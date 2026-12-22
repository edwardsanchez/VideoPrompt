import CoreMedia
import Foundation
import Testing
@testable import VideoPrompt

// MARK: - Fixtures

/// A recorder whose clock the test controls. Stopping writes a tiny placeholder file.
@MainActor
final class ManualClockRecorder: AudioRecording {
    var onInterruption: ((AudioRecordingError) -> Void)?
    var destination: URL?
    var permissionGranted = true
    var currentTime: Double = 0
    var level: Double = 0
    private(set) var isRecording = false
    private(set) var recordedFiles: [URL] = []

    func requestPermission() async -> Bool { permissionGranted }

    func start() throws(AudioRecordingError) {
        isRecording = true
        currentTime = 0
    }

    func stop() throws(AudioRecordingError) -> RecordedAudio {
        guard isRecording else { throw .notRecording }
        isRecording = false
        let url = destination ?? CaptureStorage.newAudioURL()
        FileManager.default.createFile(atPath: url.path(percentEncoded: false), contents: Data([0, 1, 2, 3]))
        recordedFiles.append(url)
        return RecordedAudio(url: url, duration: currentTime)
    }

    func cancel() {
        isRecording = false
    }
}

/// Returns whatever the test sets, so both provider shapes can be exercised deterministically.
@MainActor
final class StubTranscription: TranscriptionServiceFactory {
    var result: Result<TranscriptionOutput, StubTranscriptionError>
    private(set) var requestedAudio: [RecordedAudio] = []

    init(_ result: Result<TranscriptionOutput, StubTranscriptionError>) {
        self.result = result
    }

    func makeService() throws -> any TranscriptionService {
        Service(result: result) { [weak self] audio in self?.requestedAudio.append(audio) }
    }

    struct Service: TranscriptionService {
        let result: Result<TranscriptionOutput, StubTranscriptionError>
        let onRequest: @MainActor @Sendable (RecordedAudio) -> Void

        func transcribe(_ audio: RecordedAudio) async throws -> TranscriptionOutput {
            await onRequest(audio)
            return try result.get()
        }
    }
}

struct StubTranscriptionError: LocalizedError, Equatable {
    var errorDescription: String? { "The fixture provider failed." }
}

/// The parts of a window the capture controller talks to, wired with fixtures.
@MainActor
final class CaptureHarness {
    static let fps: Int32 = 30
    static let frameCount = 1800

    let recorder = ManualClockRecorder()
    let transcription: StubTranscription
    let frameIndex = FrameIndex(presentationTimes: (0..<CaptureHarness.frameCount).map { CMTime(value: CMTimeValue($0), timescale: CaptureHarness.fps) })
    var playback = PlaybackSnapshot(time: 0, rate: 0)
    var clock = Date(timeIntervalSince1970: 1_800_000_000)
    /// The video's folder, where feedback is saved. Each harness gets its own.
    let directory: URL
    let source: VideoSource
    lazy var capture = FeedbackCaptureController(
        source: source,
        recorder: recorder,
        transcriptionFactory: transcription,
        frameIndex: { [frameIndex] in frameIndex },
        playbackSnapshot: { [unowned self] in self.playback },
        now: { [unowned self] in self.clock }
    )

    /// `createDirectory: false` leaves the video's folder missing, so saving fails.
    init(segments: [TranscribedSegment], createDirectory: Bool = true) {
        transcription = StubTranscription(.success(TranscriptionOutput(locale: "en_US", segments: segments)))
        directory = FileManager.default.temporaryDirectory.appending(path: "VideoPromptTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        if createDirectory {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        source = VideoSource(
            url: directory.appending(path: "Demo Recording.mov"),
            metadata: VideoMetadata(duration: 60, presentationSize: CGSize(width: 1920, height: 1080), nominalFrameRate: 30)
        )
    }

    isolated deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Where the first save of a recording lands.
    var defaultSaveURL: URL { directory.appending(path: "Demo Recording Feedback.json") }

    /// The file the last recording was saved to.
    func savedData() throws -> Data {
        try Data(contentsOf: try #require(capture.lastSavedURL))
    }

    /// Source time of a one-based frame number.
    static func time(ofFrame number: Int) -> Double {
        Double(number - 1) / Double(fps)
    }

    /// Moves the source while recording, as the playback controller would report it.
    func move(toFrame number: Int, at recordingTime: Double, rate: Double = 0) {
        recorder.currentTime = recordingTime
        playback = PlaybackSnapshot(time: Self.time(ofFrame: number), rate: rate)
        capture.playbackDidChange(playback)
    }

    func record(_ body: () -> Void) async throws -> FeedbackExport {
        await capture.beginRecording()
        #expect(capture.phase == .recording)
        body()
        capture.finishReview()
        await capture.waitForFinalization()
        // Saved files are read back; a capture waiting on a choice still holds its data.
        let data = if let pending = capture.exportData { pending } else { try savedData() }
        return try FeedbackExport.decoder().decode(FeedbackExport.self, from: data)
    }
}

// MARK: - Tests

@MainActor
@Suite("Feedback capture and alignment")
struct FeedbackCaptureTests {
    @Test("Talking while paused keeps pointing at the paused frame")
    func pausedSpeechStaysOnFrame() async throws {
        let harness = CaptureHarness(segments: [
            TranscribedSegment(text: "This button is misaligned.", start: 0.4, end: 8.0),
        ])
        harness.playback = PlaybackSnapshot(time: CaptureHarness.time(ofFrame: 1300), rate: 0)

        let export = try await harness.record {
            harness.recorder.currentTime = 8.2
        }

        let segment = try #require(export.transcript.first)
        #expect(segment.text == "This button is misaligned.")
        #expect(segment.audioStartSeconds == 0.4)
        #expect(segment.audioEndSeconds == 8.0)
        #expect(segment.sourceSpans.count == 1)
        #expect(segment.sourceSpans[0].start.frame == 1300)
        #expect(segment.sourceSpans[0].end.frame == 1300)
        #expect(segment.sourceSpans[0].start.timestamp == "00:00:43.300")
        #expect(export.recording.durationSeconds == 8.2)
        // Saved next to the video without asking.
        #expect(harness.capture.phase == .idle)
        #expect(harness.capture.lastSavedURL == harness.defaultSaveURL)
        #expect(FileManager.default.fileExists(atPath: harness.defaultSaveURL.path(percentEncoded: false)))
    }

    @Test("A backward scrub mid-comment keeps both locations in visit order")
    func backwardScrubPreservesBothAnchors() async throws {
        let harness = CaptureHarness(segments: [
            TranscribedSegment(text: "Here, and compare it with the earlier screen.", start: 1.0, end: 6.0),
            TranscribedSegment(text: "That one is right.", start: 6.5, end: 8.0),
        ])
        harness.playback = PlaybackSnapshot(time: CaptureHarness.time(ofFrame: 1300), rate: 0)

        let export = try await harness.record {
            harness.move(toFrame: 900, at: 3.0)
            harness.recorder.currentTime = 9.0
        }

        #expect(export.transcript.map(\.index) == [0, 1])
        let spans = export.transcript[0].sourceSpans
        #expect(spans.map(\.start.frame) == [1300, 900])
        #expect(spans.map(\.audioStartSeconds) == [1.0, 3.0])
        #expect(spans.map(\.audioEndSeconds) == [3.0, 6.0])
        #expect(export.transcript[1].sourceSpans.map(\.start.frame) == [900])
    }

    @Test("Words, their confidence and the engine are exported with each sentence")
    func wordsAreExported() async throws {
        let harness = CaptureHarness(segments: [
            TranscribedSegment(text: "They shouldn't fade.", start: 1.0, end: 2.2, words: [
                TranscribedWord(text: "They", start: 1.0, end: 1.31234, confidence: 0.95),
                TranscribedWord(text: "shouldn't", start: 1.31234, end: 1.8, confidence: 0.412345),
                TranscribedWord(text: "fade.", start: 1.8, end: 2.2),
            ]),
        ])
        harness.transcription.result = .success(TranscriptionOutput(
            transcriber: "ElevenLabs scribe_v3", locale: "eng", segments: try harness.transcription.result.get().segments
        ))

        let export = try await harness.record { harness.recorder.currentTime = 3 }
        let data = try harness.savedData()
        let text = try #require(String(data: data, encoding: .utf8))

        #expect(export.recording.transcriber == "ElevenLabs scribe_v3")
        let words = try #require(export.transcript.first?.words)
        #expect(words.map(\.text) == ["They", "shouldn't", "fade."])
        #expect(words.map(\.audioStartSeconds) == [1.0, 1.312, 1.8])
        #expect(words.map(\.confidence) == [0.95, 0.412, nil])
        // A missing confidence is left out rather than written as null.
        #expect(!text.contains("\"confidence\" : null"))
    }

    @Test("Navigation covers the whole recording, including silent stepping between sentences")
    func navigationIncludesSilences() async throws {
        let harness = CaptureHarness(segments: [
            TranscribedSegment(text: "First.", start: 0.5, end: 1.5),
            TranscribedSegment(text: "This transition.", start: 6.0, end: 7.0),
        ])
        harness.playback = PlaybackSnapshot(time: CaptureHarness.time(ofFrame: 100), rate: 0)

        let export = try await harness.record {
            harness.move(toFrame: 101, at: 2.0)
            harness.move(toFrame: 102, at: 3.0)
            harness.move(toFrame: 103, at: 4.0)
            harness.recorder.currentTime = 8.0
        }

        #expect(export.navigation.map(\.start.frame) == [100, 101, 102, 103])
        #expect(export.navigation.first?.audioStartSeconds == 0)
        #expect(export.navigation.last?.audioEndSeconds == 8.0)
        // The sentences only see what was on screen while they were spoken.
        #expect(export.transcript.map { $0.sourceSpans.map(\.start.frame) } == [[100], [103]])
    }

    @Test("Speech during playback spans the frames that played")
    func playingSpeechSpansPlayedRange() async throws {
        let harness = CaptureHarness(segments: [
            TranscribedSegment(text: "Watch the spinner.", start: 2.0, end: 4.0),
        ])
        harness.playback = PlaybackSnapshot(time: 10, rate: 1)

        let export = try await harness.record {
            harness.recorder.currentTime = 5
        }

        let span = try #require(export.transcript.first?.sourceSpans.first)
        #expect(export.transcript[0].sourceSpans.count == 1)
        #expect(span.start.seconds == 12)
        #expect(span.end.seconds == 14)
        #expect(span.start.frame == 361)
        #expect(span.end.frame == 421)
    }

    @Test("Point and rectangle marks export with their anchors and geometry")
    func allMarkKinds() async throws {
        let harness = CaptureHarness(segments: [])
        harness.playback = PlaybackSnapshot(time: CaptureHarness.time(ofFrame: 100), rate: 0)

        let export = try await harness.record {
            harness.recorder.currentTime = 1.5
            let pointAnchor = try! #require(harness.capture.makeAnchor(sourceTime: harness.playback.time))
            harness.capture.addMark(.point(NormalizedPoint(x: 0.25, y: 0.75)), anchor: pointAnchor)

            harness.move(toFrame: 200, at: 2.0)
            harness.recorder.currentTime = 2.5
            let rectAnchor = try! #require(harness.capture.makeAnchor(sourceTime: harness.playback.time))
            harness.capture.addMark(.rectangle(NormalizedRect(corner: NormalizedPoint(x: 0.6, y: 0.5), corner: NormalizedPoint(x: 0.1, y: 0.2))), anchor: rectAnchor)

            harness.recorder.currentTime = 3.25
            let secondPointAnchor = try! #require(harness.capture.makeAnchor(sourceTime: harness.playback.time))
            harness.capture.addMark(.point(NormalizedPoint(x: 0.9, y: 0.05)), anchor: secondPointAnchor)
            harness.recorder.currentTime = 4
        }

        #expect(export.marks.map(\.kind) == ["point", "rectangle", "point"])
        #expect(export.marks.map(\.audioTimeSeconds) == [1.5, 2.5, 3.25])
        #expect(export.marks.map(\.source.frame) == [100, 200, 200])

        #expect(export.marks[0].point == FeedbackExport.Point(x: 0.25, y: 0.75))
        #expect(export.marks[0].rectangle == nil)
        #expect(export.marks[1].rectangle == FeedbackExport.Rectangle(x: 0.1, y: 0.2, width: 0.5, height: 0.3))
        #expect(export.marks[1].point == nil)
        #expect(export.marks[2].point == FeedbackExport.Point(x: 0.9, y: 0.05))
    }

    @Test("Marks are only accepted while recording")
    func marksRequireRecording() async throws {
        let harness = CaptureHarness(segments: [])
        #expect(harness.capture.makeAnchor(sourceTime: 1) == nil)
        harness.capture.addMark(.point(NormalizedPoint(x: 0.5, y: 0.5)), anchor: MarkAnchor(recordingTime: 0, sourceTime: 0))
        #expect(harness.capture.marks.isEmpty)
    }

    @Test("Consecutive recordings on one video ask before replacing, and Keep Both numbers the file")
    func consecutiveRecordingsKeepBoth() async throws {
        let harness = CaptureHarness(segments: [
            TranscribedSegment(text: "Feedback.", start: 0, end: 1),
        ])

        harness.playback = PlaybackSnapshot(time: CaptureHarness.time(ofFrame: 10), rate: 0)
        let first = try await harness.record {
            harness.recorder.currentTime = 1
            harness.capture.addMark(.point(NormalizedPoint(x: 0.1, y: 0.1)), anchor: harness.capture.makeAnchor(sourceTime: harness.playback.time)!)
            harness.recorder.currentTime = 2
        }
        let firstAudio = try #require(harness.recorder.recordedFiles.last)
        #expect(harness.capture.phase == .idle)
        #expect(harness.capture.marks.isEmpty)
        #expect(harness.capture.lastSavedURL == harness.defaultSaveURL)
        #expect(!FileManager.default.fileExists(atPath: firstAudio.path(percentEncoded: false)))

        harness.clock = harness.clock.addingTimeInterval(120)
        harness.playback = PlaybackSnapshot(time: CaptureHarness.time(ofFrame: 500), rate: 0)
        let second = try await harness.record {
            harness.recorder.currentTime = 0.5
            harness.capture.addMark(.rectangle(NormalizedRect(corner: NormalizedPoint(x: 0.2, y: 0.2), corner: NormalizedPoint(x: 0.8, y: 0.8))), anchor: harness.capture.makeAnchor(sourceTime: harness.playback.time)!)
            harness.recorder.currentTime = 3
        }

        // The name is taken, so nothing is written until the person chooses.
        let conflict = try #require(harness.capture.saveConflict)
        #expect(conflict.fileName == "Demo Recording Feedback.json")
        #expect(conflict.keepBothName == "Demo Recording Feedback 2.json")
        #expect(harness.capture.phase == .readyToSave)
        #expect(!harness.capture.canRecord)

        harness.capture.resolveSaveConflict(replace: false)
        await harness.capture.waitForFinalization()

        let secondURL = harness.directory.appending(path: "Demo Recording Feedback 2.json")
        #expect(harness.capture.lastSavedURL == secondURL)
        #expect(harness.capture.phase == .idle)
        let reloadedFirst = try FeedbackExport.decoder().decode(FeedbackExport.self, from: Data(contentsOf: harness.defaultSaveURL))
        let reloadedSecond = try FeedbackExport.decoder().decode(FeedbackExport.self, from: Data(contentsOf: secondURL))
        #expect(reloadedFirst == first)
        #expect(reloadedSecond == second)
        #expect(first.marks.map(\.kind) == ["point"])
        #expect(second.marks.map(\.kind) == ["rectangle"])
        #expect(second.marks[0].source.frame == 500)
        #expect(first.recording.startedAt != second.recording.startedAt)
        #expect(harness.transcription.requestedAudio.count == 2)
    }

    @Test("Replace overwrites the existing feedback file")
    func replaceOverwrites() async throws {
        let harness = CaptureHarness(segments: [TranscribedSegment(text: "New.", start: 0, end: 1)])
        try Data("old".utf8).write(to: harness.defaultSaveURL)

        let export = try await harness.record { harness.recorder.currentTime = 1 }
        #expect(harness.capture.saveConflict != nil)
        #expect(try Data(contentsOf: harness.defaultSaveURL) == Data("old".utf8))

        harness.capture.resolveSaveConflict(replace: true)
        await harness.capture.waitForFinalization()

        #expect(harness.capture.lastSavedURL == harness.defaultSaveURL)
        let saved = try FeedbackExport.decoder().decode(FeedbackExport.self, from: Data(contentsOf: harness.defaultSaveURL))
        #expect(saved == export)
        let files = try FileManager.default.contentsOfDirectory(atPath: harness.directory.path(percentEncoded: false))
        #expect(files == ["Demo Recording Feedback.json"])
    }

    @Test("Dismissing the question keeps the feedback, and Save asks again")
    func dismissedConflictCanBeSavedLater() async throws {
        let harness = CaptureHarness(segments: [TranscribedSegment(text: "New.", start: 0, end: 1)])
        try Data("old".utf8).write(to: harness.defaultSaveURL)
        try Data("older".utf8).write(to: harness.directory.appending(path: "Demo Recording Feedback 2.json"))

        _ = try await harness.record { harness.recorder.currentTime = 1 }
        harness.capture.dismissSaveConflict()
        #expect(harness.capture.phase == .readyToSave)
        #expect(harness.capture.canSave)
        #expect(harness.capture.hasTakes)

        harness.capture.save()
        await harness.capture.waitForFinalization()
        #expect(harness.capture.saveConflict?.keepBothName == "Demo Recording Feedback 3.json")

        harness.capture.resolveSaveConflict(replace: false)
        await harness.capture.waitForFinalization()
        #expect(harness.capture.lastSavedURL?.lastPathComponent == "Demo Recording Feedback 3.json")
        #expect(try Data(contentsOf: harness.defaultSaveURL) == Data("old".utf8))
    }

    @Test("A transcription failure keeps the capture to retry or discard")
    func transcriptionFailureRetry() async throws {
        let harness = CaptureHarness(segments: [])
        harness.transcription.result = .failure(StubTranscriptionError())

        await harness.capture.beginRecording()
        harness.recorder.currentTime = 2
        harness.capture.addMark(.point(NormalizedPoint(x: 0.5, y: 0.5)), anchor: harness.capture.makeAnchor(sourceTime: 0)!)
        harness.capture.finishReview()
        await harness.capture.waitForFinalization()

        #expect(harness.capture.phase == .paused)
        #expect(harness.capture.transcriptionError == "The fixture provider failed.")
        #expect(harness.capture.canRetryTranscription)
        #expect(harness.capture.canRecord)
        #expect(!harness.capture.canFinish)
        #expect(harness.capture.marks.count == 1)

        harness.transcription.result = .success(TranscriptionOutput(locale: "en-GB", segments: [
            TranscribedSegment(text: "Second try.", start: 0.2, end: 1.8),
        ]))
        harness.capture.retryTranscription()
        await harness.capture.waitForFinalization()
        #expect(harness.capture.phase == .paused)
        harness.capture.finishReview()
        await harness.capture.waitForFinalization()

        #expect(harness.capture.phase == .idle)
        let export = try FeedbackExport.decoder().decode(FeedbackExport.self, from: try harness.savedData())
        #expect(export.recording.locale == "en-GB")
        #expect(export.transcript.map(\.text) == ["Second try."])
        #expect(harness.transcription.requestedAudio.count == 2)
        #expect(harness.transcription.requestedAudio[0] == harness.transcription.requestedAudio[1])
    }

    @Test("A failed save keeps the capture to try again or discard")
    func saveFailureKeepsCapture() async throws {
        let harness = CaptureHarness(segments: [TranscribedSegment(text: "Hi.", start: 0, end: 1)], createDirectory: false)
        _ = try await harness.record { harness.recorder.currentTime = 1 }

        guard case .saveFailed = harness.capture.phase else {
            Issue.record("Expected saveFailed, got \(harness.capture.phase)")
            return
        }
        #expect(harness.capture.canSave)
        #expect(harness.capture.hasTakes)
        #expect(!harness.capture.canRecord)

        try FileManager.default.createDirectory(at: harness.directory, withIntermediateDirectories: true)
        harness.capture.save()
        await harness.capture.waitForFinalization()
        #expect(harness.capture.phase == .idle)
        #expect(harness.capture.lastSavedURL == harness.defaultSaveURL)
    }

    @Test("Discarding after a failed save deletes the audio")
    func discardAfterSaveFailure() async throws {
        let harness = CaptureHarness(segments: [TranscribedSegment(text: "Hi.", start: 0, end: 1)], createDirectory: false)
        _ = try await harness.record { harness.recorder.currentTime = 1 }

        let audio = try #require(harness.capture.takes.first?.audio.url)
        harness.capture.discard()
        #expect(harness.capture.phase == .idle)
        #expect(harness.capture.exportData == nil)
        #expect(harness.capture.lastSavedURL == nil)
        #expect(harness.capture.canRecord)
        #expect(!FileManager.default.fileExists(atPath: audio.path(percentEncoded: false)))
    }

    @Test("Pausing transcribes a take, and finishing exports every take on one clock")
    func pauseResumeAndFinish() async throws {
        let harness = CaptureHarness(segments: [
            TranscribedSegment(text: "One take.", start: 1, end: 2.5, words: [
                TranscribedWord(text: "One", start: 1, end: 1.5), TranscribedWord(text: "take.", start: 1.5, end: 2.5),
            ]),
        ])
        let capture = harness.capture
        #expect(capture.recordTitle == "Start Recording")
        #expect(!capture.canFinish)
        harness.playback = PlaybackSnapshot(time: CaptureHarness.time(ofFrame: 100), rate: 0)
        await capture.beginRecording()
        #expect(capture.recordTitle == "Pause Recording")
        harness.recorder.currentTime = 1
        capture.addMark(.point(NormalizedPoint(x: 0.1, y: 0.1)), anchor: try #require(capture.makeAnchor(sourceTime: harness.playback.time)))
        harness.recorder.currentTime = 4
        capture.toggleRecording()
        #expect(capture.phase == .paused)
        #expect(capture.recordTitle == "Resume Recording")
        #expect(capture.elapsed == 4)
        await capture.waitForFinalization()
        // Transcribed while paused, but nothing is saved until the review is finished.
        #expect(harness.transcription.requestedAudio.count == 1)
        #expect(capture.phase == .paused && capture.canFinish && capture.marks.count == 1)
        #expect(!FileManager.default.fileExists(atPath: harness.defaultSaveURL.path(percentEncoded: false)))

        // Moving around while paused isn't part of the recording, and marks need a live take.
        harness.move(toFrame: 300, at: 4)
        harness.move(toFrame: 500, at: 4)
        #expect(capture.makeAnchor(sourceTime: 0) == nil)

        await capture.beginRecording()
        #expect(capture.elapsed == 4)
        harness.recorder.currentTime = 2
        capture.addMark(.point(NormalizedPoint(x: 0.2, y: 0.2)), anchor: try #require(capture.makeAnchor(sourceTime: harness.playback.time)))
        harness.move(toFrame: 600, at: 3)
        harness.recorder.currentTime = 5
        let audio = { harness.recorder.recordedFiles }
        capture.finishReview()
        await capture.waitForFinalization()

        let export = try FeedbackExport.decoder().decode(FeedbackExport.self, from: harness.savedData())
        #expect(export.recording.durationSeconds == 9)
        #expect(export.transcript.map(\.audioStartSeconds) == [1, 5])
        #expect(export.transcript.map { $0.words.map(\.audioStartSeconds) } == [[1, 1.5], [5, 5.5]])
        #expect(export.transcript.map { $0.sourceSpans.map(\.start.frame) } == [[100], [500]])
        #expect(export.marks.map(\.audioTimeSeconds) == [1, 6])
        #expect(export.marks.map(\.source.frame) == [100, 500])
        #expect(export.navigation.map(\.start.frame) == [100, 500, 600])
        #expect(export.navigation.map(\.audioStartSeconds) == [0, 4, 7])
        #expect(export.notes.contains { $0.contains("2 takes") })
        #expect(capture.phase == .idle && capture.recordTitle == "Start Recording")
        #expect(audio().count == 2)
        #expect(audio().allSatisfy { !FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) })
    }

    @Test("Resuming before earlier takes are transcribed still exports them all")
    func resumeWithoutWaiting() async throws {
        let harness = CaptureHarness(segments: [TranscribedSegment(text: "Take.", start: 0, end: 1)])
        for _ in 0..<3 {
            await harness.capture.beginRecording()
            harness.recorder.currentTime = 2
            harness.capture.pause()
        }
        harness.capture.finishReview()
        await harness.capture.waitForFinalization()
        let export = try FeedbackExport.decoder().decode(FeedbackExport.self, from: harness.savedData())
        #expect(export.transcript.map(\.audioStartSeconds) == [0, 2, 4])
    }

    @Test("A paused review can be discarded, and a denied resume keeps it")
    func pausedReviewIsKeptOrDiscarded() async throws {
        let harness = CaptureHarness(segments: [])
        await harness.capture.beginRecording()
        harness.recorder.currentTime = 2
        harness.capture.pause()
        harness.recorder.permissionGranted = false
        await harness.capture.beginRecording()
        #expect(harness.capture.phase == .paused)
        #expect(harness.capture.takes.count == 1)
        harness.capture.discard()
        #expect(harness.capture.phase == .idle)
        #expect(harness.capture.takes.isEmpty)
        let audio = try #require(harness.recorder.recordedFiles.first)
        #expect(!FileManager.default.fileExists(atPath: audio.path(percentEncoded: false)))
    }

    @Test("Denied microphone access shows an alert and doesn't record")
    func permissionDenied() async {
        let harness = CaptureHarness(segments: [])
        harness.recorder.permissionGranted = false
        await harness.capture.beginRecording()
        #expect(harness.capture.phase == .idle)
        #expect(harness.capture.alert != nil)
        #expect(!harness.recorder.isRecording)
    }

    @Test("A discarded finalization ignores its late result")
    func lateResultAfterDiscardIsIgnored() async throws {
        let harness = CaptureHarness(segments: [TranscribedSegment(text: "Late.", start: 0, end: 1)])
        await harness.capture.beginRecording()
        harness.recorder.currentTime = 1
        harness.capture.finishReview()
        #expect(harness.capture.phase == .finalizing)
        harness.capture.discard()
        await harness.capture.waitForFinalization()
        #expect(harness.capture.phase == .idle)
        #expect(harness.capture.exportData == nil)
        #expect(harness.capture.lastSavedURL == nil)
        #expect(!FileManager.default.fileExists(atPath: harness.defaultSaveURL.path(percentEncoded: false)))
    }

    @Test("The export is pretty-printed JSON with the source file and schema version")
    func exportFormatting() async throws {
        let harness = CaptureHarness(segments: [TranscribedSegment(text: "Hello.", start: 0, end: 1)])
        let export = try await harness.record { harness.recorder.currentTime = 1 }
        let data = try harness.savedData()
        let text = try #require(String(data: data, encoding: .utf8))

        #expect(text.contains("\n  \"schemaVersion\" : 3"))
        #expect(text.contains("\"path\" : \"\(harness.source.url.path(percentEncoded: false))\""))
        #expect(export.schemaVersion == FeedbackExport.currentSchemaVersion)
        #expect(export.source.fileName == "Demo Recording.mov")
        #expect(export.source.frameCount == CaptureHarness.frameCount)
        #expect(export.source.width == 1920 && export.source.height == 1080)
        // Keys are sorted, so the same capture always produces the same bytes.
        let marksRange = try #require(text.range(of: "\"marks\""))
        let schemaRange = try #require(text.range(of: "\"schemaVersion\""))
        #expect(marksRange.lowerBound < schemaRange.lowerBound)
        #expect(try export.encoded() == data)
    }
}
