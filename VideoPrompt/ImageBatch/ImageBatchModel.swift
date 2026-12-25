import Foundation
import Observation

/// One window, one review, of a batch or a single image. The current microphone and the queue of completed takes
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

    /// The saved feedback file of a single image. Its review starts over once it's saved.
    private(set) var savedFile: URL?
    /// Set while asking whether to replace an existing file or keep both.
    private(set) var saveConflict: SaveConflict?
    /// The person closed that question without choosing.
    private(set) var isUnsaved = false
    var isConfirmingDiscard = false

    /// A mark that was just placed and is waiting for the sidebar to move the cursor to its note.
    var markToEdit: UUID?
    /// The mark highlighted on the image.
    var selectedMark: UUID?
    /// The window's undo manager.
    @ObservationIgnored weak var undoManager: UndoManager?
    /// The mark whose note has the cursor, and its text when editing began.
    @ObservationIgnored private var editing: (mark: UUID, text: String)?

    private let store: BatchStore
    private let makeRecorder: (URL) -> any AudioRecording
    private let factory: any TranscriptionServiceFactory
    private var recorder: (any AudioRecording)?
    @ObservationIgnored private var startTask: Task<Void, Never>?
    @ObservationIgnored private var workTask: Task<Void, Never>?
    @ObservationIgnored private var closed = false
    @ObservationIgnored private var saveNumber = 0
    /// Changes when the review starts over, so late results from the earlier one are ignored.
    @ObservationIgnored private var reviewID = UUID()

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
    var canRecord: Bool { !isRequestingPermission && !isFinishing && !closed && saveConflict == nil }
    var canFinish: Bool {
        canRecord && transcriptionError == nil && saveError == nil && (!isSingleImage || hasFeedback)
    }
    var isSingleImage: Bool { store.isSingleImage }
    var canDiscard: Bool { isSingleImage && hasFeedback && !isRecording && !isRequestingPermission && !closed }
    private var hasFeedback: Bool { hasTakes || !imagesWithNotes.isEmpty }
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
        selectedMark = nil
        dropBlankMarks()
        autosave()
    }

    func toggleApproval() { toggleDecision(\.approved) }
    func toggleExclusion() { toggleDecision(\.excluded) }

    private func toggleDecision(_ decision: WritableKeyPath<BatchProgress, Set<Int>>) {
        guard !closed, !isFinishing else { return }
        clearExportStatus()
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

    // MARK: Marks

    struct ReviewMark: Identifiable, Equatable {
        let mark: Mark
        /// Its place among the image's marks, from 1.
        let number: Int
        let note: String
        /// Made while recording, so something said may refer to it.
        let isSpoken: Bool

        var id: UUID { mark.id }
    }

    /// An image's marks in the order they were made.
    func reviewMarks(for image: Int) -> [ReviewMark] {
        progress.orderedMarks.filter { $0.entry.image == image }.enumerated().map { offset, item in
            ReviewMark(mark: item.entry.mark, number: offset + 1, note: item.entry.note?.text ?? "", isSpoken: item.take != nil)
        }
    }

    func marks(for image: Int) -> [Mark] {
        progress.orderedMarks.compactMap { $0.entry.image == image ? $0.entry.mark : nil }
    }

    var liveTakeID: UUID? { isRecording ? progress.takes.last?.id : nil }
    /// The take that was live when the current gesture began. In any other take, the gesture is stale.
    @ObservationIgnored private(set) var gestureTakeID: UUID?
    var canAnnotate: Bool { canEdit && !isRequestingPermission }
    var canEdit: Bool { !closed && !isFinishing && saveConflict == nil }

    func beginMark() -> MarkAnchor? {
        guard canAnnotate else { return nil }
        gestureTakeID = liveTakeID
        return MarkAnchor(recordingTime: recorder?.currentTime ?? elapsed, sourceTime: 0)
    }

    /// Adds a mark to the live take. With the microphone off, it adds one to write a note for.
    @discardableResult
    func commitMark(_ shape: MarkShape, anchor: MarkAnchor, image: Int, takeID: UUID?) -> Mark? {
        guard canAnnotate, images.indices.contains(image), takeID == liveTakeID else { return nil }
        let mark = Mark(shape: shape, anchor: anchor)
        let entry = BatchProgress.ImageMark(image: image, mark: mark)
        if isRecording {
            progress.takes[progress.takes.count - 1].marks.append(entry)
        } else {
            dropBlankMarks()
            progress.placedMarks.append(.init(entry: entry, afterTake: progress.takes.count))
            markToEdit = mark.id
            selectedMark = mark.id
        }
        didEdit()
        return mark
    }

    // MARK: Typed notes

    func imageNote(for image: Int) -> String { progress.imageNotes[image]?.text ?? "" }

    func setImageNote(_ text: String, for image: Int) {
        guard canEdit, images.indices.contains(image), text != imageNote(for: image) else { return }
        progress.imageNotes[image] = text.isEmpty ? nil : TypedNote(text: text, audioTime: elapsed)
        didEdit()
    }

    func note(forMark id: UUID) -> String { entry(forMark: id)?.note?.text ?? "" }

    func setNote(_ text: String, forMark id: UUID) {
        guard canEdit else { return }
        let note = text.isEmpty ? nil : TypedNote(text: text, audioTime: elapsed)
        if let index = placedIndex(id) {
            guard progress.placedMarks[index].entry.note?.text != note?.text else { return }
            progress.placedMarks[index].entry.note = note
        } else if let (take, index) = spokenIndex(id) {
            guard progress.takes[take].marks[index].note?.text != note?.text else { return }
            progress.takes[take].marks[index].note = note
        } else {
            return
        }
        didEdit()
    }

    func beginEditing(mark id: UUID) {
        guard let entry = entry(forMark: id) else { return }
        editing = (id, entry.note?.text ?? "")
        selectedMark = id
    }

    /// Call when a mark's field loses focus. A placed mark means nothing without its note, so a
    /// blank one goes away. Undo brings back one that had text when editing began.
    func finishEditing(mark id: UUID) {
        if selectedMark == id { selectedMark = nil }
        if canEdit, let index = placedIndex(id), progress.placedMarks[index].isBlank { removePlacedMark(at: index) }
        if editing?.mark == id { editing = nil }
    }

    /// Only marks placed with the microphone off can be deleted. Speech may refer to the others.
    func deleteMark(_ id: UUID) {
        guard canEdit, let index = placedIndex(id) else { return }
        removePlacedMark(at: index)
    }

    private func dropBlankMarks() {
        while let index = progress.placedMarks.firstIndex(where: \.isBlank) { removePlacedMark(at: index) }
    }

    private func removePlacedMark(at index: Int) {
        var removed = progress.placedMarks.remove(at: index)
        let id = removed.entry.mark.id
        if removed.isBlank, let editing, editing.mark == id {
            removed.entry.note = TypedNote(text: editing.text, audioTime: elapsed)
        }
        if editing?.mark == id { editing = nil }
        if selectedMark == id { selectedMark = nil }
        if markToEdit == id { markToEdit = nil }
        didEdit()
        guard !removed.isBlank, let undoManager else { return }
        let review = reviewID
        undoManager.registerUndo(withTarget: self) { [removed] model in
            guard model.canEdit, model.reviewID == review else { return }
            model.progress.placedMarks.insert(removed, at: min(index, model.progress.placedMarks.count))
            model.didEdit()
            model.undoManager?.registerUndo(withTarget: model) { $0.deleteMark(id) }
        }
        undoManager.setActionName("Delete Note")
    }

    private func entry(forMark id: UUID) -> BatchProgress.ImageMark? {
        placedIndex(id).map { progress.placedMarks[$0].entry }
            ?? spokenIndex(id).map { progress.takes[$0.take].marks[$0.mark] }
    }

    private func placedIndex(_ id: UUID) -> Int? { progress.placedMarks.firstIndex { $0.entry.mark.id == id } }

    private func spokenIndex(_ id: UUID) -> (take: Int, mark: Int)? {
        for (take, value) in progress.takes.enumerated() {
            if let mark = value.marks.firstIndex(where: { $0.mark.id == id }) { return (take, mark) }
        }
        return nil
    }

    private func didEdit() {
        if progress.startedAt == nil { progress.startedAt = .now }
        clearExportStatus()
        autosave()
    }

    private func clearExportStatus() {
        exportedFolder = nil
        exportError = nil
        savedFile = nil
        isUnsaved = false
    }

    var imagesWithNotes: Set<Int> {
        var result = Set(progress.imageNotes.filter { !$0.value.isBlank }.keys)
        for item in progress.orderedMarks where item.entry.note?.isBlank == false { result.insert(item.entry.image) }
        return result
    }

    /// What was said about an image, by the same rule the export uses.
    func spokenText(for image: Int) -> [String] {
        progress.takes.flatMap { take in
            (transcripts[take.id]?.segments ?? []).flatMap { take.split($0, offset: 0) }
                .filter { $0.image == image }
                .map { $0.segment.text.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
    }

    // MARK: Recording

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
            try store.prepareForRecording()
            try microphone.start()
            recorder = microphone
            clearExportStatus()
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
            progress.dropLastTake()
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
            if isFinishing { export() }
            return
        }
        isTranscribing = true
        let review = reviewID
        workTask = Task {
            defer { if reviewID == review { isTranscribing = false } }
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
                if isFinishing { export() }
            } catch {
                guard !Task.isCancelled else { return }
                isFinishing = false
                transcriptionError = error.localizedDescription
            }
        }
    }

    // MARK: Finishing

    func finishReview() {
        guard canFinish, pause() else { return }
        dropBlankMarks()
        isFinishing = true
        clearExportStatus()
        processPendingTakes()
    }

    func retryExport(in directory: URL) {
        guard canFinish, !isRecording, !isTranscribing, exportError != nil else { return }
        isFinishing = true
        exportError = nil
        export(in: directory)
    }

    /// Answers the Replace / Keep Both question.
    func resolveSaveConflict(replace: Bool) {
        guard saveConflict != nil else { return }
        saveConflict = nil
        isFinishing = true
        exportImage(mode: replace ? .replace : .keepBoth)
    }

    /// Closes the question without saving. The review stays available.
    func dismissSaveConflict() {
        guard saveConflict != nil else { return }
        saveConflict = nil
        isUnsaved = true
    }

    private func export(in directory: URL? = nil) {
        if isSingleImage {
            exportImage(mode: .createNew)
        } else {
            exportBatch(in: directory ?? images[0].url.deletingLastPathComponent())
        }
    }

    private func exportBatch(in directory: URL) {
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

    private func exportImage(mode: FeedbackFileWriter.Mode) {
        let review = snapshot
        workTask = Task {
            do {
                let result = try await BatchExport.writeImage(review, mode: mode)
                guard !Task.isCancelled else { return }
                startOver()
                savedFile = result
            } catch {
                guard !Task.isCancelled else { return }
                isFinishing = false
                if case CocoaError.fileWriteFileExists = error {
                    let name = FeedbackExportBuilder.defaultFilename(for: images[0].url)
                    saveConflict = SaveConflict(fileName: name, keepBothName: FeedbackFileWriter.keepBothName(
                        for: name, in: images[0].url.deletingLastPathComponent()))
                } else {
                    exportError = error.localizedDescription
                }
            }
        }
    }

    func requestDiscard() {
        if canDiscard { isConfirmingDiscard = true }
    }

    /// Throws away a single image's unsaved feedback.
    func discard() {
        guard canDiscard else { return }
        workTask?.cancel()
        startOver()
    }

    private func startOver() {
        reviewID = UUID()
        progress = BatchProgress()
        transcripts = [:]
        editing = nil
        undoManager?.removeAllActions(withTarget: self)
        isTranscribing = false
        isFinishing = false
        transcriptionError = nil
        saveConflict = nil
        markToEdit = nil
        selectedMark = nil
        clearExportStatus()
        autosave()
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
        progress.placedMarks.removeAll(where: \.isBlank)
        pause()
        do {
            try store.flush(progress)
        } catch {
            saveError = error.localizedDescription
        }
    }

    isolated deinit { close() }
}
