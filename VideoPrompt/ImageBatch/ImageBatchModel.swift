import Foundation
import Observation

/// One window, one review. The current microphone and the queue of completed takes
/// are independent, so resuming never has to wait for speech recognition.
@MainActor @Observable
final class ImageBatchModel: RecordingSession {
    let images: [BatchImage]
    private(set) var progress: BatchProgress
    private(set) var transcripts: [UUID: TranscriptionOutput]
    private(set) var isRequestingPermission = false
    private(set) var isTranscribing = false
    private(set) var isFinishing = false
    private(set) var transcriptionError: String?
    private(set) var saveError: String?
    private(set) var exportError: String?
    private(set) var exportedFolder: URL?
    var recordingError: String?

    private let store: BatchStore
    private let makeRecorder: (URL) -> any AudioRecording
    private let factory: any TranscriptionServiceFactory
    private var recorder: (any AudioRecording)?
    @ObservationIgnored private var startTask: Task<Void, Never>?
    @ObservationIgnored private var workTask: Task<Void, Never>?
    @ObservationIgnored private var closed = false
    @ObservationIgnored private var saveNumber = 0

    init(snapshot: BatchSnapshot, makeRecorder: @escaping (URL) -> any AudioRecording,
         factory: any TranscriptionServiceFactory) {
        images = snapshot.images
        progress = snapshot.progress
        transcripts = snapshot.transcripts
        store = snapshot.store
        self.makeRecorder = makeRecorder
        self.factory = factory
    }

    private var snapshot: BatchSnapshot {
        BatchSnapshot(store: store, images: images, progress: progress, transcripts: transcripts)
    }

    var index: Int { progress.selection }
    var selectedImage: BatchImage { images[index] }
    var isApproved: Bool { progress.approved.contains(index) }
    var isExcluded: Bool { progress.excluded.contains(index) }
    var isRecording: Bool { recorder != nil }
    var canRecord: Bool { !isRequestingPermission && !isFinishing && !closed }
    var canFinish: Bool { canRecord && transcriptionError == nil && saveError == nil }
    var hasTakes: Bool { !progress.takes.isEmpty }
    var elapsed: Double { progress.takes.reduce(0) { $0 + ($1.duration ?? 0) } + (recorder?.currentTime ?? 0) }
    var microphoneLevel: Double { recorder?.level ?? 0 }

    var selection: Int? {
        get { index }
        set { if let newValue { select(newValue) } }
    }

    func select(_ next: Int) {
        guard !closed, !isFinishing, images.indices.contains(next), next != index else { return }
        if let recorder {
            let time = recorder.currentTime
            progress.takes[progress.takes.count - 1].visits.append(.init(image: next, time: time))
        }
        progress.selection = next
        autosave()
    }

    func toggleApproval() { toggleDecision(\.approved) }
    func toggleExclusion() { toggleDecision(\.excluded) }

    private func toggleDecision(_ decision: WritableKeyPath<BatchProgress, Set<Int>>) {
        guard !closed, !isFinishing else { return }
        exportedFolder = nil
        let current = index
        let revoke = progress[keyPath: decision].contains(current)
        progress.approved.remove(current)
        progress.excluded.remove(current)
        if !revoke {
            progress[keyPath: decision].insert(current)
            if images.indices.contains(current + 1) {
                select(current + 1)
                return
            }
        }
        autosave()
    }

    func marks(for image: Int) -> [Mark] {
        progress.takes.flatMap { take in
            take.marks.compactMap { $0.image == image ? $0.mark : nil }
        }
    }

    func beginMark() -> MarkAnchor? {
        guard let recorder else { return nil }
        return MarkAnchor(recordingTime: recorder.currentTime, sourceTime: 0)
    }

    @discardableResult
    func commitMark(_ shape: MarkShape, anchor: MarkAnchor, image: Int, takeID: UUID?) -> Mark? {
        guard isRecording, images.indices.contains(image), progress.takes.last?.id == takeID else { return nil }
        let mark = Mark(shape: shape, anchor: anchor)
        progress.takes[progress.takes.count - 1].marks.append(.init(image: image, mark: mark))
        autosave()
        return mark
    }

    func toggleRecording() {
        guard canRecord else { return }
        if isRecording {
            pause()
        } else {
            isRequestingPermission = true
            startTask = Task { await beginRecording() }
        }
    }

    func beginRecording() async {
        guard !closed, !isRecording, !isFinishing else { return }
        isRequestingPermission = true
        defer { isRequestingPermission = false }
        let id = UUID()
        let microphone = makeRecorder(store.audioURL(id))
        let granted = await microphone.requestPermission()
        guard !closed, !Task.isCancelled else { return }
        do {
            guard granted else { throw AudioRecordingError.permissionDenied }
            microphone.onInterruption = { [weak self] error in
                guard let self, isRecording else { return }
                pause()
                recordingError = [error.errorDescription, error.recoverySuggestion].compactMap { $0 }.joined(separator: " ")
            }
            try microphone.start()
            recorder = microphone
            exportedFolder = nil
            exportError = nil
            progress.takes.append(.init(id: id, startedAt: .now, visits: [.init(image: index, time: 0)]))
            autosave()
        } catch {
            recordingError = [error.localizedDescription, (error as NSError).localizedRecoverySuggestion]
                .compactMap { $0 }.joined(separator: " ")
        }
    }

    @discardableResult
    func pause() -> Bool {
        guard let recorder else { return true }
        do {
            let audio = try recorder.stop()
            self.recorder = nil
            progress.takes[progress.takes.count - 1].duration = audio.duration
            autosave()
            processPendingTakes()
            return true
        } catch {
            self.recorder = nil
            progress.takes.removeLast()
            autosave()
            recordingError = error.localizedDescription
            return false
        }
    }

    func retryTranscription() {
        transcriptionError = nil
        processPendingTakes()
    }

    private var pendingTake: BatchProgress.Take? {
        progress.takes.first { $0.duration != nil && transcripts[$0.id] == nil }
    }

    /// Also drains any take whose transcription was interrupted by closing the window.
    func processPendingTakes() {
        guard !closed, !isTranscribing, transcriptionError == nil else { return }
        guard pendingTake != nil else {
            if isFinishing { startExport(in: images[0].url.deletingLastPathComponent()) }
            return
        }
        isTranscribing = true
        workTask = Task {
            defer { isTranscribing = false }
            do {
                while let take = pendingTake, let duration = take.duration {
                    try Task.checkCancellation()
                    let audio = RecordedAudio(url: store.audioURL(take.id), duration: duration)
                    let output = try await factory.makeService().transcribe(audio)
                    try Task.checkCancellation()
                    try await store.saveTranscript(output, for: take.id)
                    try Task.checkCancellation()
                    transcripts[take.id] = output
                }
                if isFinishing { startExport(in: images[0].url.deletingLastPathComponent()) }
            } catch {
                guard !Task.isCancelled else { return }
                isFinishing = false
                transcriptionError = error.localizedDescription
            }
        }
    }

    func finishReview() {
        guard canFinish, pause() else { return }
        isFinishing = true
        exportedFolder = nil
        exportError = nil
        processPendingTakes()
    }

    func retryExport(in directory: URL) {
        guard canFinish, !isRecording, !isTranscribing, exportError != nil else { return }
        isFinishing = true
        exportError = nil
        startExport(in: directory)
    }

    private func startExport(in directory: URL) {
        let review = snapshot
        workTask = Task {
            defer { isFinishing = false }
            do {
                let result = try await BatchExport.write(review, in: directory)
                guard !Task.isCancelled else { return }
                exportedFolder = result
            } catch {
                guard !Task.isCancelled else { return }
                exportError = error.localizedDescription
            }
        }
    }

    func autosave() {
        guard !closed else { return }
        saveNumber += 1
        store.autosave(progress) { [weak self, saveNumber] error in
            guard let self, !closed, self.saveNumber == saveNumber else { return }
            saveError = error
        }
    }

    func close() {
        guard !closed else { return }
        closed = true
        startTask?.cancel()
        workTask?.cancel()
        pause()
        do {
            try store.flush(progress)
        } catch {
            saveError = error.localizedDescription
        }
    }

    isolated deinit { close() }
}
