import Foundation
import Observation
import os

/// Runs one feedback recording at a time for a video window: microphone, marks, the
/// recording-to-source timeline, transcription, and saving the file next to the video.
@Observable
final class FeedbackCaptureController {
    enum Phase: Equatable {
        case idle
        case requestingPermission
        case recording
        /// Stopped; transcribing and building the export.
        case finalizing
        /// The export is built but not saved yet: it's being written, a file with its name
        /// exists, or saving was put off.
        case readyToSave
        /// Transcription failed. The capture is kept so it can be retried or discarded.
        case transcriptionFailed(String)
        /// Writing the file failed. The export is kept so saving can be retried.
        case saveFailed(String)
    }

    /// A feedback file with the same name is already next to the video.
    struct SaveConflict: Identifiable, Equatable {
        let id = UUID()
        var fileName: String
        /// The name Keep Both would use, like `Demo Feedback 2.json`.
        var keepBothName: String
    }

    struct Alert: Identifiable, Equatable {
        let id = UUID()
        var title: String
        var message: String
    }

    private(set) var phase: Phase = .idle
    /// Marks for the recording in progress or the capture waiting to be saved.
    private(set) var marks: [Mark] = []
    private(set) var recordingStartedAt: Date?
    private(set) var pendingCapture: CompletedCapture?
    /// The encoded JSON, kept until it's saved or discarded.
    private(set) var exportData: Data?
    private(set) var exportFilename = "Feedback.json"
    private(set) var lastSavedURL: URL?
    private(set) var isSaving = false
    /// Set while asking whether to replace an existing file or keep both.
    var saveConflict: SaveConflict?
    var alert: Alert?

    let source: VideoSource
    @ObservationIgnored private let recorder: any AudioRecording
    @ObservationIgnored private let transcriptionFactory: any TranscriptionServiceFactory
    @ObservationIgnored private let frameIndex: () async -> FrameIndex?
    @ObservationIgnored private let playbackSnapshot: () -> PlaybackSnapshot
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var timeline: SourceTimeline?
    @ObservationIgnored private var startTask: Task<Void, Never>?
    @ObservationIgnored private var finalizeTask: Task<Void, Never>?
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    private static let logger = Logger(subsystem: "app.amorfati.VideoPrompt", category: "Capture")

    init(
        source: VideoSource,
        recorder: any AudioRecording,
        transcriptionFactory: any TranscriptionServiceFactory,
        frameIndex: @escaping () async -> FrameIndex?,
        playbackSnapshot: @escaping () -> PlaybackSnapshot,
        now: @escaping () -> Date = { .now }
    ) {
        self.source = source
        self.recorder = recorder
        self.transcriptionFactory = transcriptionFactory
        self.frameIndex = frameIndex
        self.playbackSnapshot = playbackSnapshot
        self.now = now
    }

    isolated deinit {
        invalidate()
    }

    // MARK: State

    var isRecording: Bool { phase == .recording }

    var isFinalizing: Bool { phase == .finalizing }

    /// A finished capture exists that hasn't been saved or discarded.
    var hasUnsavedCapture: Bool { pendingCapture != nil }

    var canStartRecording: Bool { phase == .idle }

    var canStopRecording: Bool { phase == .recording }

    var canSave: Bool {
        exportData != nil && !isSaving && saveConflict == nil && (phase == .readyToSave || isSaveFailure)
    }

    /// Feedback files go in the video's folder.
    var saveDirectory: URL { source.url.deletingLastPathComponent() }

    var canRetryTranscription: Bool {
        if case .transcriptionFailed = phase { true } else { false }
    }

    var canDiscard: Bool { pendingCapture != nil }

    /// Seconds recorded so far in the current recording.
    var recordingElapsed: Double { isRecording ? recorder.currentTime : 0 }

    /// The microphone's loudness from 0 to 1 while recording.
    var microphoneLevel: Double { isRecording ? recorder.level : 0 }

    var isSaveFailure: Bool {
        if case .saveFailed = phase { true } else { false }
    }

    // MARK: Recording

    func toggleRecording() {
        if canStopRecording {
            stopRecording()
        } else if canStartRecording {
            startRecording()
        }
    }

    func startRecording() {
        guard canStartRecording else { return }
        phase = .requestingPermission
        startTask = Task { await beginRecording() }
    }

    /// Asks for microphone access and starts recording. Exposed for tests that need to await it.
    func beginRecording() async {
        if phase == .idle { phase = .requestingPermission }
        guard phase == .requestingPermission else { return }
        let granted = await recorder.requestPermission()
        guard phase == .requestingPermission else { return }
        guard granted else {
            phase = .idle
            alert = Alert(
                title: AudioRecordingError.permissionDenied.errorDescription ?? "",
                message: AudioRecordingError.permissionDenied.recoverySuggestion ?? ""
            )
            return
        }
        do {
            try recorder.start()
        } catch {
            phase = .idle
            alert = Alert(title: error.errorDescription ?? "", message: error.recoverySuggestion ?? "")
            return
        }
        timeline = SourceTimeline(sourceDuration: source.metadata.duration, start: playbackSnapshot())
        marks = []
        lastSavedURL = nil
        recordingStartedAt = now()
        phase = .recording
        Self.logger.info("Recording started")
    }

    /// Records a change in what the person is watching.
    func playbackDidChange(_ snapshot: PlaybackSnapshot) {
        guard isRecording else { return }
        timeline?.record(recordingTime: recorder.currentTime, snapshot: snapshot)
    }

    /// The anchor for a mark whose gesture begins now.
    func makeAnchor(sourceTime: Double) -> MarkAnchor? {
        guard isRecording else { return nil }
        return MarkAnchor(recordingTime: recorder.currentTime, sourceTime: sourceTime)
    }

    @discardableResult
    func addMark(_ shape: MarkShape, anchor: MarkAnchor) -> Mark? {
        guard isRecording else { return nil }
        let mark = Mark(shape: shape, anchor: anchor)
        marks.append(mark)
        return mark
    }

    func stopRecording() {
        guard isRecording, var timeline, let recordingStartedAt else { return }
        let elapsed = recorder.currentTime
        timeline.record(recordingTime: elapsed, snapshot: playbackSnapshot())
        let audio: RecordedAudio
        do {
            audio = try recorder.stop()
        } catch {
            phase = .idle
            alert = Alert(title: "The recording couldn’t be finished.", message: error.errorDescription ?? "")
            return
        }
        self.timeline = nil
        let capture = CompletedCapture(startedAt: recordingStartedAt, audio: audio, timeline: timeline, marks: marks)
        pendingCapture = capture
        exportFilename = FeedbackExportBuilder.defaultFilename(for: source)
        Self.logger.info("Recording stopped after \(audio.duration, format: .fixed(precision: 1), privacy: .public) s")
        finalize(capture)
    }

    // MARK: Finalizing

    func retryTranscription() {
        guard canRetryTranscription, let pendingCapture else { return }
        finalize(pendingCapture)
    }

    private func finalize(_ capture: CompletedCapture) {
        phase = .finalizing
        finalizeTask?.cancel()
        finalizeTask = Task { await runFinalization(for: capture) }
    }

    /// Waits for transcription, the export, and the save that follows. Exposed for tests.
    func waitForFinalization() async {
        await finalizeTask?.value
        await saveTask?.value
    }

    private func runFinalization(for capture: CompletedCapture) async {
        do {
            let service = try transcriptionFactory.makeService()
            let transcription = try await service.transcribe(capture.audio)
            let index = await frameIndex()
            try Task.checkCancellation()
            guard pendingCapture?.id == capture.id, phase == .finalizing else { return }
            let export = FeedbackExportBuilder.build(
                source: source,
                capture: capture,
                transcription: transcription,
                frameIndex: index,
                exportedAt: now()
            )
            exportData = try export.encoded()
            phase = .readyToSave
            await write(mode: .createNew, for: capture)
        } catch is CancellationError {
            return
        } catch {
            guard pendingCapture?.id == capture.id, phase == .finalizing else { return }
            Self.logger.error("Finalizing failed: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public)")
            phase = .transcriptionFailed(Self.describe(error))
        }
    }

    // MARK: Saving

    /// Saves next to the video, asking first if a file with the same name is there.
    func save() {
        guard canSave, let pendingCapture else { return }
        startSave(mode: .createNew, for: pendingCapture)
    }

    /// Answers the Replace / Keep Both question.
    func resolveSaveConflict(replace: Bool) {
        guard saveConflict != nil, let pendingCapture else { return }
        saveConflict = nil
        startSave(mode: replace ? .replace : .keepBoth, for: pendingCapture)
    }

    /// Closes the question without saving. The banner keeps the feedback available.
    func dismissSaveConflict() {
        saveConflict = nil
    }

    private func startSave(mode: FeedbackFileWriter.Mode, for capture: CompletedCapture) {
        saveTask?.cancel()
        saveTask = Task { await write(mode: mode, for: capture) }
    }

    private func write(mode: FeedbackFileWriter.Mode, for capture: CompletedCapture) async {
        guard let exportData, pendingCapture?.id == capture.id else { return }
        if isSaveFailure { phase = .readyToSave }
        isSaving = true
        defer { if pendingCapture?.id == capture.id { isSaving = false } }
        let directory = saveDirectory
        let fileName = exportFilename
        do {
            let url = try await FeedbackFileWriter.write(exportData, named: fileName, in: directory, mode: mode)
            guard pendingCapture?.id == capture.id else { return }
            Self.logger.info("Feedback saved")
            clearCapture()
            lastSavedURL = url
        } catch CocoaError.fileWriteFileExists where mode == .createNew {
            guard pendingCapture?.id == capture.id else { return }
            saveConflict = SaveConflict(
                fileName: fileName,
                keepBothName: FeedbackFileWriter.keepBothName(for: fileName, in: directory)
            )
        } catch {
            guard pendingCapture?.id == capture.id else { return }
            Self.logger.error("Saving failed: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public)")
            phase = .saveFailed(Self.describe(error))
        }
    }

    /// Throws away the finished capture (or the one being finalized) so a fresh recording can start.
    func discard() {
        guard phase != .recording, phase != .requestingPermission, pendingCapture != nil else { return }
        clearCapture()
    }

    /// Stops everything when the window closes. Unsaved audio is deleted.
    func invalidate() {
        startTask?.cancel()
        finalizeTask?.cancel()
        saveTask?.cancel()
        if isRecording || phase == .requestingPermission {
            recorder.cancel()
        }
        if let pendingCapture { CaptureStorage.remove(pendingCapture.audio) }
        pendingCapture = nil
        timeline = nil
        phase = .idle
    }

    private func clearCapture() {
        finalizeTask?.cancel()
        finalizeTask = nil
        if let pendingCapture { CaptureStorage.remove(pendingCapture.audio) }
        pendingCapture = nil
        exportData = nil
        isSaving = false
        saveConflict = nil
        marks = []
        recordingStartedAt = nil
        phase = .idle
    }

    private static func describe(_ error: any Error) -> String {
        let error = error as NSError
        if let suggestion = error.localizedRecoverySuggestion, !suggestion.isEmpty {
            return "\(error.localizedDescription) \(suggestion)"
        }
        return error.localizedDescription
    }
}
