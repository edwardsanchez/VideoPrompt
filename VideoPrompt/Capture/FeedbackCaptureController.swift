import Foundation
import Observation
import os

/// Runs one feedback recording at a time for a video window: microphone, marks, the
/// recording-to-source timeline, transcription, and the save handoff.
@Observable
final class FeedbackCaptureController {
    enum Phase: Equatable {
        case idle
        case requestingPermission
        case recording
        /// Stopped; transcribing and building the export.
        case finalizing
        /// The export is ready and waiting to be saved.
        case readyToSave
        /// Transcription failed. The capture is kept so it can be retried or discarded.
        case transcriptionFailed(String)
        /// Writing the file failed. The export is kept so saving can be retried.
        case saveFailed(String)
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
    private(set) var exportDocument: FeedbackExportDocument?
    private(set) var exportFilename = "Feedback.json"
    private(set) var lastSavedURL: URL?
    var isPresentingSaveDialog = false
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

    var canSave: Bool { exportDocument != nil && (phase == .readyToSave || isSaveFailure) }

    var canRetryTranscription: Bool {
        if case .transcriptionFailed = phase { true } else { false }
    }

    var canDiscard: Bool { pendingCapture != nil }

    /// Seconds recorded so far in the current recording.
    var recordingElapsed: Double { isRecording ? recorder.currentTime : 0 }

    private var isSaveFailure: Bool {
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
        exportFilename = FeedbackExportBuilder.defaultFilename(for: source, startedAt: recordingStartedAt)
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

    /// Transcribes and builds the export. Exposed for tests that need to await it.
    func waitForFinalization() async {
        await finalizeTask?.value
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
            exportDocument = FeedbackExportDocument(data: try export.encoded())
            phase = .readyToSave
            isPresentingSaveDialog = true
        } catch is CancellationError {
            return
        } catch {
            guard pendingCapture?.id == capture.id, phase == .finalizing else { return }
            Self.logger.error("Finalizing failed: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public)")
            phase = .transcriptionFailed(Self.describe(error))
        }
    }

    // MARK: Saving

    func presentSaveDialog() {
        guard canSave else { return }
        isPresentingSaveDialog = true
    }

    func saveDidComplete(_ result: Result<URL, any Error>) {
        isPresentingSaveDialog = false
        switch result {
        case .success(let url):
            lastSavedURL = url
            clearCapture()
        case .failure(let error):
            Self.logger.error("Saving failed: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public)")
            phase = .saveFailed(Self.describe(error))
        }
    }

    func saveDidCancel() {
        isPresentingSaveDialog = false
        if phase != .readyToSave, exportDocument != nil {
            phase = .readyToSave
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
        exportDocument = nil
        isPresentingSaveDialog = false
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
