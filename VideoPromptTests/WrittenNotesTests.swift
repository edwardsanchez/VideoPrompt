import AppKit
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import VideoPrompt

@MainActor
struct WrittenNotesTests {
    private func makeImage(_ url: URL) throws {
        let context = try #require(CGContext(data: nil, width: 120, height: 80, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(destination))
    }

    private func batch(in root: URL) async throws -> URL {
        let urls = ["One.png", "Two.png"].map { root.appending(path: $0) }
        try urls.forEach(makeImage)
        return try await BatchStore.create(urls: urls, in: root)
    }

    private func window(_ snapshot: BatchSnapshot, mic: ManualClockRecorder = ManualClockRecorder(),
                        factory: any TranscriptionServiceFactory = StubTranscription(.failure(StubTranscriptionError()))) -> ImageBatchModel {
        ImageBatchModel(snapshot: snapshot, makeRecorder: { url in
            mic.destination = url
            return mic
        }, factory: factory)
    }

    private func point(_ x: Double) -> MarkShape { .point(.init(x: x, y: 0.5)) }

    @discardableResult
    private func place(_ x: Double, on model: ImageBatchModel, note: String? = nil) throws -> UUID {
        let anchor = try #require(model.beginMark())
        let mark = try #require(model.commitMark(point(x), anchor: anchor, image: model.index, takeID: model.liveTakeID))
        if let note { model.setNote(note, forMark: mark.id) }
        return mark.id
    }

    private func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
    }

    private func export(_ url: URL) throws -> FeedbackExport {
        try FeedbackExport.decoder().decode(FeedbackExport.self, from: Data(contentsOf: url))
    }

    // MARK: Notes and marks

    @Test func writtenAndSpokenMarksKeepTheirOrderAndClock() async throws {
        let media = try TestMedia()
        let doc = try await batch(in: media.directory)
        let mic = ManualClockRecorder()
        let model = window(try await BatchStore.open(doc, in: media.directory), mic: mic,
                           factory: StubTranscription(.success(.init(locale: "en", segments: [.init(text: "This one.", start: 0, end: 1)]))))
        try place(0.1, on: model, note: "  First\nline  ")
        await model.beginRecording()
        mic.currentTime = 2
        let spoken = try place(0.2, on: model)
        mic.currentTime = 3
        model.setNote("Typed while talking", forMark: spoken)
        mic.currentTime = 4
        model.pause()
        try place(0.3, on: model, note: "Between takes")
        await model.beginRecording()
        // Exactly when the second take starts, the audio clock alone can't order these marks.
        try place(0.4, on: model)
        mic.currentTime = 1
        model.pause()
        model.setImageNote("Too heavy", for: 0)
        #expect(model.reviewMarks(for: 0).map(\.number) == [1, 2, 3, 4])
        #expect(model.reviewMarks(for: 0).map(\.isSpoken) == [false, true, false, true])
        try #require(await waitUntil { model.transcripts.count == 2 })
        #expect(model.spokenText(for: 0) == ["This one.", "This one."])
        #expect(model.imagesWithNotes == [0])

        model.close()
        let restored = try await BatchStore.open(doc, in: media.directory)
        let item = try BatchExport(snapshot: restored).images[0].feedback
        #expect(item.schemaVersion == 4)
        #expect(item.writtenNote == .init(text: "Too heavy", audioTimeSeconds: 5))
        #expect(item.marks.map(\.number) == [1, 2, 3, 4])
        #expect(item.marks.map(\.index) == [0, 1, 2, 3])
        #expect(item.marks.map(\.point?.x) == [0.1, 0.2, 0.3, 0.4])
        #expect(item.marks.map(\.audioTimeSeconds) == [nil, 2, nil, 4])
        #expect(item.marks.map(\.note) == [
            .init(text: "First\nline", audioTimeSeconds: 0), .init(text: "Typed while talking", audioTimeSeconds: 3),
            .init(text: "Between takes", audioTimeSeconds: 4), nil
        ])
        #expect(try BatchExport(snapshot: restored).images[1].feedback.writtenNote == nil)
    }

    @Test func blankMarksVanishAndNotesStayWithTheirImage() async throws {
        let media = try TestMedia()
        let doc = try await batch(in: media.directory)
        let model = window(try await BatchStore.open(doc, in: media.directory))
        let first = try place(0.1, on: model)
        #expect(model.markToEdit == first)
        model.beginEditing(mark: first)
        model.finishEditing(mark: first)
        #expect(model.marks(for: 0).isEmpty)

        // A new mark replaces one that was never written.
        try place(0.2, on: model)
        let kept = try place(0.3, on: model, note: "Keep")
        #expect(model.marks(for: 0).map(\.id) == [kept])
        try place(0.4, on: model, note: "  \n")
        model.setImageNote("Image one", for: 0)
        model.select(1)
        #expect(model.marks(for: 0).map(\.id) == [kept])
        #expect(model.imageNote(for: 1).isEmpty)
        // A late edit from the field that just lost focus belongs to its own image.
        model.setImageNote("Image one, edited", for: 0)
        #expect(model.imageNote(for: 1).isEmpty)

        try place(0.5, on: model)
        model.close()
        let restored = try await BatchStore.open(doc, in: media.directory).progress
        #expect(restored.imageNotes.mapValues(\.text) == [0: "Image one, edited"])
        #expect(restored.orderedMarks.map(\.entry.mark.id) == [kept])
    }

    @Test func clearingAndDeletingCanBeUndoneButSpokenMarksStay() async throws {
        let media = try TestMedia()
        let doc = try await batch(in: media.directory)
        let mic = ManualClockRecorder()
        let model = window(try await BatchStore.open(doc, in: media.directory), mic: mic)
        defer { model.close() }
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo
        func grouped(_ change: () -> Void) {
            undo.beginUndoGrouping()
            change()
            undo.endUndoGrouping()
        }
        let first = try place(0.1, on: model, note: "One")
        let second = try place(0.2, on: model, note: "Two")
        model.beginEditing(mark: first)
        model.setNote("", forMark: first)
        // Clicking the image to place another mark ends the edit too.
        grouped { model.commitMark(point(0.9), anchor: model.beginMark()!, image: 0, takeID: nil) }
        #expect(model.reviewMarks(for: 0).map(\.note) == ["Two", ""])
        model.finishEditing(mark: try #require(model.markToEdit))
        undo.undo()
        #expect(model.reviewMarks(for: 0).map(\.note) == ["One", "Two"])
        grouped { model.deleteMark(second) }
        #expect(model.marks(for: 0).map(\.id) == [first])
        undo.undo()
        #expect(model.marks(for: 0).map(\.id) == [first, second])
        undo.redo()
        #expect(model.marks(for: 0).map(\.id) == [first])

        await model.beginRecording()
        model.undoManager = nil
        let spoken = try place(0.3, on: model)
        model.setNote("Extra", forMark: spoken)
        model.beginEditing(mark: spoken)
        model.setNote("", forMark: spoken)
        model.finishEditing(mark: spoken)
        model.deleteMark(spoken)
        #expect(model.marks(for: 0).map(\.id) == [first, spoken])
        #expect(model.markToEdit != spoken)
    }

    @Test func aGestureCannotCrossAPauseOrResume() async throws {
        let media = try TestMedia()
        let doc = try await batch(in: media.directory)
        let model = window(try await BatchStore.open(doc, in: media.directory))
        defer { model.close() }
        // The same path the image uses.
        let target = ImageAnnotationTarget(model: model, index: 0, imageSize: CGSize(width: 120, height: 80), showsNotes: true)
        let idle = try #require(target.beginMark())
        await model.beginRecording()
        #expect(target.commitMark(point(0.1), anchor: idle) == nil)
        let anchor = try #require(target.beginMark())
        model.pause()
        #expect(target.commitMark(point(0.1), anchor: anchor) == nil)
        #expect(model.marks(for: 0).isEmpty)
    }

    @Test func notesSurviveARecordingThatCannotBeSaved() async throws {
        let media = try TestMedia()
        let doc = try await batch(in: media.directory)
        let mic = ManualClockRecorder()
        let model = window(try await BatchStore.open(doc, in: media.directory), mic: mic,
                           factory: StubTranscription(.success(.init(locale: "en", segments: []))))
        await model.beginRecording()
        mic.currentTime = 5
        model.pause()
        try place(0.1, on: model, note: "Before")
        await model.beginRecording()
        mic.currentTime = 3
        let noted = try place(0.2, on: model, note: "Typed while talking")
        try place(0.3, on: model)
        model.setImageNote("Overall", for: 0)
        // Now stopping throws, as it does when the audio couldn't be written.
        mic.cancel()
        model.close()

        let restored = try await BatchStore.open(doc, in: media.directory)
        #expect(restored.progress.takes.count == 1)
        let marks = restored.progress.orderedMarks
        #expect(marks.map(\.entry.note?.text) == ["Before", "Typed while talking"])
        #expect(marks.last?.entry.mark.id == noted && marks.last?.take == nil)
        // The lost audio is no longer part of the clock.
        #expect(marks.map(\.entry.note?.audioTime) == [5, 5])
        #expect(restored.progress.imageNotes[0] == TypedNote(text: "Overall", audioTime: 5))
    }

    @Test func wordsTimedPastTheAudioStayInTheirTake() {
        let take = BatchProgress.Take(id: UUID(), startedAt: .now, visits: [.init(image: 0, time: 0)], duration: 10)
        let words = [TranscribedWord(text: "Last", start: 9.5, end: 10.2, confidence: nil)]
        let parts = take.split(.init(text: "Last", start: 9.5, end: 10.2, words: words), offset: 20)
            + take.split(.init(text: "Last", start: 9.5, end: 10.2), offset: 20)
        #expect(parts.map(\.segment.end) == [30, 30])
        #expect(parts[0].segment.words.map(\.end) == [30])
    }

    @Test func typingInTheMiddleOfANoteKeepsTheCursorThere() async throws {
        let media = try TestMedia()
        let doc = try await batch(in: media.directory)
        let model = window(try await BatchStore.open(doc, in: media.directory))
        defer { model.close() }
        model.setImageNote("image", for: 0)
        try place(0.1, on: model, note: "first")
        try place(0.2, on: model, note: "second")
        model.markToEdit = nil

        let host = NSWindow(contentRect: CGRect(x: -5000, y: 0, width: 300, height: 600), styleMask: [.borderless],
                            backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        defer { host.close() }
        let view = NSHostingView(rootView: NotesSidebar(model: model))
        host.contentView = view
        host.orderFrontRegardless()
        func editors(in view: NSView) -> [NSTextView] {
            view.subviews.flatMap { ($0 as? NSTextView).map { [$0] } ?? editors(in: $0) }.filter(\.isEditable)
        }
        try #require(await waitUntil { editors(in: view).count == 3 })

        for original in ["image", "first", "second"] {
            let editor = try #require(editors(in: view).first { $0.string == original })
            host.makeFirstResponder(editor)
            try await Task.sleep(for: .milliseconds(50))
            editor.setSelectedRange(NSRange(location: 2, length: 0))
            for (offset, letter) in ["X", "Y", "Z"].enumerated() {
                editor.insertText(letter, replacementRange: NSRange(location: NSNotFound, length: 0))
                // Let SwiftUI pass the change around.
                try await Task.sleep(for: .milliseconds(50))
                #expect(editor.selectedRange() == NSRange(location: 3 + offset, length: 0), "\(original), \(letter)")
            }
            #expect(editor.string == original.prefix(2) + "XYZ" + original.dropFirst(2))
        }
        #expect(model.imageNote(for: 0) == "imXYZage")
        #expect(model.reviewMarks(for: 0).map(\.note) == ["fiXYZrst", "seXYZcond"])
    }

    // MARK: Single images

    private func openImage(_ url: URL, in media: TestMedia) async throws -> BatchSnapshot {
        try await BatchStore.openImage(url, in: media.directory.appending(path: "Reviews"))
    }

    @Test func singleImageSavesOnlyOnceThereIsSomethingToKeep() async throws {
        let media = try TestMedia()
        let url = media.directory.appending(path: "Icon.png")
        try makeImage(url)
        let snapshot = try await openImage(url, in: media)
        let untouched = window(snapshot)
        #expect(untouched.isSingleImage && !untouched.canFinish && !untouched.canDiscard)
        untouched.close()
        #expect(!exists(snapshot.store.directory))

        let model = window(try await openImage(url, in: media))
        model.setImageNote("Rounder", for: 0)
        try place(0.2, on: model, note: "Here")
        #expect(model.canFinish && model.canDiscard)
        // Autosaved without closing the window.
        try #require(await waitUntil { exists(snapshot.store.directory) })
        model.close()

        let reopened = window(try await openImage(url, in: media))
        #expect(reopened.imageNote(for: 0) == "Rounder")
        #expect(reopened.reviewMarks(for: 0).map(\.note) == ["Here"])
        reopened.discard()
        #expect(reopened.progress.isEmpty)
        try #require(await waitUntil { !exists(snapshot.store.directory) })
        reopened.close()
        #expect(!exists(snapshot.store.directory))
    }

    @Test func notesOnlyFinishSavesOneFileThenStartsFresh() async throws {
        let media = try TestMedia()
        let url = media.directory.appending(path: "Icon.png")
        try makeImage(url)
        let snapshot = try await openImage(url, in: media)
        let model = window(snapshot)
        defer { model.close() }
        let target = media.directory.appending(path: "Icon Feedback.json")

        model.setImageNote("Rounder", for: 0)
        model.finishReview()
        try #require(await waitUntil { model.savedFile != nil })
        #expect(model.savedFile?.lastPathComponent == "Icon Feedback.json")
        let first = try export(target)
        #expect(first.writtenNote == .init(text: "Rounder", audioTimeSeconds: 0))
        #expect(first.recording.durationSeconds == 0 && first.recording.transcriber == nil)
        #expect(first.transcript.isEmpty && first.navigation.isEmpty && first.marks.isEmpty)
        #expect(first.source.mediaType == "image" && first.source.width == 120)
        #expect(model.progress.isEmpty && !model.canFinish && !model.isFinishing)
        try #require(await waitUntil { !exists(snapshot.store.directory) })

        // The name is taken: put it off, then keep both, then replace.
        model.setImageNote("Second", for: 0)
        #expect(model.savedFile == nil)
        model.finishReview()
        try #require(await waitUntil { model.saveConflict != nil })
        #expect(model.saveConflict?.keepBothName == "Icon Feedback 2.json")
        #expect(!model.canRecord)
        model.dismissSaveConflict()
        #expect(model.isUnsaved && model.canFinish && model.imageNote(for: 0) == "Second")
        model.finishReview()
        try #require(await waitUntil { model.saveConflict != nil })
        model.resolveSaveConflict(replace: false)
        try #require(await waitUntil { model.savedFile != nil })
        #expect(try export(media.directory.appending(path: "Icon Feedback 2.json")).writtenNote?.text == "Second")
        #expect(try export(target).writtenNote?.text == "Rounder")
        model.setImageNote("Third", for: 0)
        model.finishReview()
        try #require(await waitUntil { model.saveConflict != nil })
        model.resolveSaveConflict(replace: true)
        try #require(await waitUntil { model.savedFile != nil })
        #expect(try export(target).writtenNote?.text == "Third")
    }

    @Test func failedSaveKeepsTheReviewToTryAgain() async throws {
        let media = try TestMedia()
        let folder = media.directory.appending(path: "Art", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "Icon.png")
        try makeImage(url)
        let model = window(try await openImage(url, in: media))
        defer { model.close() }
        model.setImageNote("Rounder", for: 0)
        let moved = media.directory.appending(path: "Moved")
        try FileManager.default.moveItem(at: folder, to: moved)
        model.finishReview()
        try #require(await waitUntil { model.exportError != nil })
        #expect(model.canFinish && model.imageNote(for: 0) == "Rounder")
        try FileManager.default.moveItem(at: moved, to: folder)
        model.finishReview()
        try #require(await waitUntil { model.savedFile != nil })
        #expect(model.exportError == nil)
    }

    @Test func discardIgnoresLateTranscriptAndNextTakeStillTranscribes() async throws {
        let media = try TestMedia()
        let url = media.directory.appending(path: "Icon.png")
        try makeImage(url)
        let snapshot = try await openImage(url, in: media)
        let mic = ManualClockRecorder()
        let factory = HeldTranscription()
        let model = window(snapshot, mic: mic, factory: factory)
        await model.beginRecording()
        mic.currentTime = 1
        model.pause()
        try #require(await waitUntil { factory.waiting.count == 1 })
        model.discard()
        #expect(!model.isTranscribing && model.progress.isEmpty)
        await model.beginRecording()
        mic.currentTime = 2
        model.pause()
        try #require(await waitUntil { factory.waiting.count == 2 })
        factory.complete("Late")
        try await Task.sleep(for: .milliseconds(50))
        #expect(model.isTranscribing && model.transcripts.isEmpty)
        factory.complete("Current")
        try #require(await waitUntil { model.transcripts.count == 1 })
        #expect(model.spokenText(for: 0) == ["Current"])
        model.close()

        let restored = try await openImage(url, in: media)
        #expect(restored.transcripts.values.first?.segments.first?.text == "Current")
    }

    @Test func damagedReviewIsReportedAndKept() async throws {
        let media = try TestMedia()
        let root = media.directory.appending(path: "Reviews")
        let url = media.directory.appending(path: "Icon.png")
        try makeImage(url)
        let directory = try await openImage(url, in: media).store.directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let damaged = Data("not a review".utf8)
        try damaged.write(to: directory.appending(path: "Progress.json"))
        await #expect(throws: (any Error).self) { try await openImage(url, in: media) }
        #expect(try Data(contentsOf: directory.appending(path: "Progress.json")) == damaged)
        try BatchStore.setAside(url, in: root)
        #expect(try await openImage(url, in: media).progress.isEmpty)
        let kept = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        try #require(kept.count == 1)
        #expect(try Data(contentsOf: kept[0].appending(path: "Progress.json")) == damaged)
    }
}

/// Holds every request until the test completes it, oldest first, even after cancellation.
@MainActor
private final class HeldTranscription: TranscriptionServiceFactory, TranscriptionService {
    private(set) var waiting: [CheckedContinuation<TranscriptionOutput, Never>] = []
    private var next = 0

    func makeService() throws -> any TranscriptionService { self }

    func transcribe(_ audio: RecordedAudio) async throws -> TranscriptionOutput {
        await withCheckedContinuation { waiting.append($0) }
    }

    func complete(_ text: String) {
        waiting[next].resume(returning: TranscriptionOutput(locale: "en", segments: [.init(text: text, start: 0, end: 1)]))
        next += 1
    }
}
