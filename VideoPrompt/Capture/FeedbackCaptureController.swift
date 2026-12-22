import Foundation
import Observation
import os

/// Runs one review at a time for a video window: microphone, marks, the recording-to-source
/// timeline, transcription, and saving the file next to the video.
///
/// A review is one or more takes. Pausing ends a take and transcribes it in the background, so
/// resuming never waits for speech recognition. Finishing exports every take as one file. Audio
/// times run across the takes, excluding pauses.
@Observable
final class FeedbackCaptureController: RecordingSession {
    enum Phase: Equatable {
        case idle
        case requestingPermission
        case recording
        /// Between takes. The review can be resumed, finished, or discarded.
        case paused
        /// Finished; transcribing what's left and building the export.
        case finalizing
        /// The export is built but not saved yet: it's being written, a file with its name
        /// exists, or saving was put off.
        case readyToSave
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
    /// Marks from every take of the current review.
    private(set) var marks: [Mark] = []
    private(set) var recordingStartedAt: Date?
    /// Completed takes of the current review, in order.
    private(set) var takes: [CapturedTake] = []
    private(set) var isTranscribing = false
    /// Why a take couldn't be transcribed. The takes are kept so it can be retried.
    private(set) var transcriptionError: String?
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
    /// Changes when the review is cleared, so late results from an earlier one are ignored.
    @ObservationIgnored private var reviewID = UUID()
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
        recorder.onInterruption = { [weak self] error in
            guard let self, isRecording else { return }
            pause()
            alert = Alert(title: error.errorDescription ?? "", message: error.recoverySuggestion ?? "")
        }
    }

    isolated deinit {
        invalidate()
    }

    // MARK: State

    var isRecording: Bool { phase == .recording }

    var isRequestingPermission: Bool { phase == .requestingPermission }

    var isFinishing: Bool { phase == .finalizing || isSaving }

    var hasTakes: Bool { !takes.isEmpty }

    /// Everything captured so far, or `nil` before the first take is complete.
    var pendingCapture: CompletedCapture? {
        guard hasTakes, let recordingStartedAt, let timeline else { return nil }
        return CompletedCapture(startedAt: recordingStartedAt, takes: takes, timeline: timeline, marks: marks)
    }

    var canRecord: Bool { phase == .idle || phase == .paused || phase == .recording }

    var canFinish: Bool { (phase == .recording || phase == .paused) && transcriptionError == nil }

    var canSave: Bool {
        exportData != nil && !isSaving && saveConflict == nil && (phase == .readyToSave || isSaveFailure)
    }

    /// Feedback files go in the video's folder.
    var saveDirectory: URL { source.url.deletingLastPathComponent() }

    var canRetryTranscription: Bool { transcriptionError != nil }

    var canDiscard: Bool { hasTakes && phase != .recording && phase != .requestingPermission }

    private var recordedDuration: Double { takes.reduce(0) { $0 + $1.audio.duration } }

    /// Seconds recorded so far across all takes, excluding pauses.
    var elapsed: Double { recordedDuration + (isRecording ? recorder.currentTime : 0) }

    /// The microphone's loudness from 0 to 1 while recording.
    var microphoneLevel: Double { isRecording ? recorder.level : 0 }

    var isSaveFailure: Bool {
        if case .saveFailed = phase { true } else { false }
    }

    // MARK: Recording

    /// Starts, pauses, or resumes.
    func toggleRecording() {
        guard canRecord else { return }
        if isRecording {
            pause()
        } else {
            phase = .requestingPermission
            startTask = Task { await beginRecording() }
        }
    }

    /// Asks for microphone access and starts a take. Exposed for tests that need to await it.
    func beginRecording() async {
        if phase == .idle || phase == .paused { phase = .requestingPermission }
        guard phase == .requestingPermission else { return }
        let granted = await recorder.requestPermission()
        guard phase == .requestingPermission else { return }
        guard granted else {
            phase = hasTakes ? .paused : .idle
            alert = Alert(
                title: AudioRecordingError.permissionDenied.errorDescription ?? "",
                message: AudioRecordingError.permissionDenied.recoverySuggestion ?? ""
            )
            return
        }
        do {
            try recorder.start()
        } catch {
            phase = hasTakes ? .paused : .idle
            alert = Alert(title: error.errorDescription ?? "", message: error.recoverySuggestion ?? "")
            return
        }
        if hasTakes {
            // The source may have moved while paused.
            timeline?.record(recordingTime: recordedDuration, snapshot: playbackSnapshot())
        } else {
            timeline = SourceTimeline(sourceDuration: source.metadata.duration, start: playbackSnapshot())
            marks = []
            recordingStartedAt = now()
        }
        lastSavedURL = nil
        phase = .recording
        Self.logger.info("Recording started")
    }

    /// Records a change in what the person is watching.
    func playbackDidChange(_ snapshot: PlaybackSnapshot) {
        guard isRecording else { return }
        timeline?.record(recordingTime: elapsed, snapshot: snapshot)
    }

    /// The anchor for a mark whose gesture begins now.
    func makeAnchor(sourceTime: Double) -> MarkAnchor? {
        guard isRecording else { return nil }
        return MarkAnchor(recordingTime: elapsed, sourceTime: sourceTime)
    }

    @discardableResult
    func addMark(_ shape: MarkShape, anchor: MarkAnchor) -> Mark? {
        guard isRecording else { return nil }
        let mark = Mark(shape: shape, anchor: anchor)
        marks.append(mark)
        return mark
    }

    /// Ends the current take and transcribes it in the background.
    func pause() {
        guard isRecording else { return }
        timeline?.record(recordingTime: elapsed, snapshot: playbackSnapshot())
        do {
            let audio = try recorder.stop()
            takes.append(CapturedTake(audio: audio))
            phase = .paused
            Self.logger.info("Take ended after \(audio.duration, format: .fixed(precision: 1), privacy: .public) s")
            processPendingTakes()
        } catch {
            phase = hasTakes ? .paused : .idle
            alert = Alert(title: "The recording couldn’t be finished.", message: error.errorDescription ?? "")
        }
    }

    /// Ends the current take if needed, then exports the review once every take is transcribed.
    func finishReview() {
        guard canFinish else { return }
        pause()
        guard phase == .paused else { return }
        phase = .finalizing
        exportFilename = FeedbackExportBuilder.defaultFilename(for: source)
        processPendingTakes()
    }

    // MARK: Finalizing

    func retryTranscription() {
        guard canRetryTranscription else { return }
        transcriptionError = nil
        processPendingTakes()
    }

    /// Waits for transcription, the export, and the save that follows. Exposed for tests.
    func waitForFinalization() async {
        await finalizeTask?.value
        await saveTask?.value
    }

    /// Transcribes takes in order. A run already in progress picks up new takes and a finish.
    private func processPendingTakes() {
        guard !isTranscribing, transcriptionError == nil else { return }
        isTranscribing = takes.contains { $0.transcript == nil }
        guard isTranscribing || phase == .finalizing else { return }
        finalizeTask = Task { await runFinalization(for: reviewID) }
    }

    private func runFinalization(for id: UUID) async {
        do {
            while reviewID == id, let index = takes.firstIndex(where: { $0.transcript == nil }) {
                let service = try transcriptionFactory.makeService()
                let transcript = try await service.transcribe(takes[index].audio)
                guard reviewID == id else { return }
                takes[index].transcript = transcript
            }
            guard reviewID == id else { return }
            isTranscribing = false
            guard phase == .finalizing else { return }
            let index = await frameIndex()
            guard reviewID == id, phase == .finalizing, let pendingCapture else { return }
            let export = FeedbackExportBuilder.build(
                source: source,
                capture: pendingCapture,
                frameIndex: index,
                exportedAt: now()
            )
            exportData = try export.encoded()
            phase = .readyToSave
            await write(mode: .createNew, for: id)
        } catch {
            guard reviewID == id else { return }
            Self.logger.error("Finalizing failed: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public)")
            isTranscribing = false
            transcriptionError = Self.describe(error)
            if phase == .finalizing { phase = .paused }
        }
    }

    // MARK: Saving

    /// Saves next to the video, asking first if a file with the same name is there.
    func save() {
        guard canSave else { return }
        startSave(mode: .createNew)
    }

    /// Answers the Replace / Keep Both question.
    func resolveSaveConflict(replace: Bool) {
        guard saveConflict != nil else { return }
        saveConflict = nil
        startSave(mode: replace ? .replace : .keepBoth)
    }

    /// Closes the question without saving. The banner keeps the feedback available.
    func dismissSaveConflict() {
        saveConflict = nil
    }

    private func startSave(mode: FeedbackFileWriter.Mode) {
        saveTask?.cancel()
        saveTask = Task { await write(mode: mode, for: reviewID) }
    }

    private func write(mode: FeedbackFileWriter.Mode, for id: UUID) async {
        guard let exportData, reviewID == id else { return }
        if isSaveFailure { phase = .readyToSave }
        isSaving = true
        defer { if reviewID == id { isSaving = false } }
        let directory = saveDirectory
        let fileName = exportFilename
        do {
            let url = try await FeedbackFileWriter.write(exportData, named: fileName, in: directory, mode: mode)
            guard reviewID == id else { return }
            Self.logger.info("Feedback saved")
            clearCapture()
            lastSavedURL = url
        } catch CocoaError.fileWriteFileExists where mode == .createNew {
            guard reviewID == id else { return }
            saveConflict = SaveConflict(
                fileName: fileName,
                keepBothName: FeedbackFileWriter.keepBothName(for: fileName, in: directory)
            )
        } catch {
            guard reviewID == id else { return }
            Self.logger.error("Saving failed: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public)")
            phase = .saveFailed(Self.describe(error))
        }
    }

    /// Throws away the paused, finalizing, or unsaved review so a fresh recording can start.
    func discard() {
        guard canDiscard else { return }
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
        clearCapture()
    }

    private func clearCapture() {
        finalizeTask?.cancel()
        finalizeTask = nil
        reviewID = UUID()
        for take in takes { CaptureStorage.remove(take.audio) }
        takes = []
        timeline = nil
        isTranscribing = false
        transcriptionError = nil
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
