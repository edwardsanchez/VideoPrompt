import Foundation

/// Review.json includes the whole review. Each individual file is also readable as a
/// normal still-image FeedbackExport, with the review decision alongside it.
nonisolated struct BatchExport: Encodable, Sendable {
    let schemaVersion = 1
    let exportedAt: Date
    let recordings: [FeedbackExport.Recording]
    let images: [Item]

    struct Item: Encodable, Sendable {
        let feedbackFile: String
        let approved: Bool
        let excluded: Bool
        var feedback: FeedbackExport

        private enum Keys: CodingKey { case feedbackFile, approved, excluded }

        func encode(to encoder: Encoder) throws {
            try feedback.encode(to: encoder)
            var fields = encoder.container(keyedBy: Keys.self)
            try fields.encode(feedbackFile, forKey: .feedbackFile)
            try fields.encode(approved, forKey: .approved)
            try fields.encode(excluded, forKey: .excluded)
        }
    }

    private static let position = FeedbackExport.SourcePosition(seconds: 0, timestamp: Timecode.string(for: 0), frame: 1)

    private static func span(_ start: Double, _ end: Double) -> FeedbackExport.SourceSpan {
        .init(audioStartSeconds: (start * 1000).rounded() / 1000, audioEndSeconds: (end * 1000).rounded() / 1000,
              start: position, end: position)
    }

    init(snapshot: BatchSnapshot, exportedAt: Date = .now) throws {
        self.exportedAt = exportedAt
        let takes = snapshot.progress.takes
        let recordings = try takes.map { take in
            guard let duration = take.duration, let output = snapshot.transcripts[take.id] else {
                throw BatchError.pendingTranscription
            }
            return FeedbackExport.Recording(startedAt: take.startedAt, durationSeconds: duration,
                                            locale: output.locale, transcriber: output.transcriber)
        }
        self.recordings = recordings
        let recording = FeedbackExport.Recording(
            startedAt: [recordings.first?.startedAt, snapshot.progress.startedAt].compactMap(\.self).min() ?? exportedAt,
            durationSeconds: recordings.reduce(0) { $0 + $1.durationSeconds },
            locale: Set(recordings.map(\.locale)).count == 1 ? recordings.first?.locale : nil,
            transcriber: Set(recordings.map(\.transcriber)).count == 1 ? recordings.first?.transcriber : nil
        )
        let generator = FeedbackExportBuilder.defaultGenerator
        let notes = snapshot.store.isSingleImage ? Self.imageNotes(takeCount: takes.count) : Self.batchNotes
        var items = try snapshot.images.enumerated().map { index, saved in
            try Task.checkCancellation()
            // Refresh even unvisited images. Keep feedback exportable if the original is offline.
            let image = autoreleasepool { (try? BatchImage(url: saved.url)) ?? saved }
            let source = FeedbackExport.Source(
                mediaType: "image", fileName: image.name, path: image.url.path(percentEncoded: false),
                durationSeconds: 0, duration: Self.position.timestamp, frameCount: 1, width: image.width, height: image.height
            )
            let name = image.url.deletingPathExtension().lastPathComponent.prefix(40)
            return Item(
                feedbackFile: String(format: "%03d", index + 1) + " \(name) Feedback.json",
                approved: snapshot.progress.approved.contains(index),
                excluded: snapshot.progress.excluded.contains(index),
                feedback: FeedbackExport(
                    schemaVersion: FeedbackExport.currentSchemaVersion, generator: generator, exportedAt: exportedAt,
                    notes: notes,
                    source: source, recording: recording, transcript: [], marks: [], navigation: [],
                    writtenNote: snapshot.progress.imageNotes[index].flatMap(Self.exportNote)
                )
            )
        }

        var offsets: [Double] = []
        var offset = 0.0
        for (take, info) in zip(takes, recordings) {
            offsets.append(offset)
            let duration = info.durationSeconds
            let visits = take.visits
            for (i, visit) in visits.enumerated() {
                let end = i + 1 < visits.count ? visits[i + 1].time : duration
                items[visit.image].feedback.navigation.append(Self.span(offset + min(visit.time, duration), offset + min(end, duration)))
            }
            for segment in snapshot.transcripts[take.id]?.segments ?? [] {
                for part in take.split(segment, offset: offset) {
                    let index = items[part.image].feedback.transcript.count
                    let span = Self.span(part.segment.start, part.segment.end)
                    items[part.image].feedback.transcript.append(
                        FeedbackExportBuilder.exportSegment(part.segment, index: index, spans: [span])
                    )
                    if part.uncertain {
                        items[part.image].feedback.notes.append(
                            "Segment \(index) spans multiple images without word timings. Its midpoint was on this image. Verify the assignment."
                        )
                    }
                }
            }
            offset += duration
        }

        for ordered in snapshot.progress.orderedMarks {
            let entry = ordered.entry
            let index = items[entry.image].feedback.marks.count
            var mark = entry.mark
            if let take = ordered.take { mark.anchor.recordingTime += offsets[take] }
            var exported = FeedbackExportBuilder.exportMark(mark, index: index, position: Self.position)
            if ordered.take == nil { exported.audioTimeSeconds = nil }
            exported.number = index + 1
            exported.note = entry.note.flatMap(Self.exportNote)
            items[entry.image].feedback.marks.append(exported)
        }
        images = items
    }

    private static func exportNote(_ note: TypedNote) -> FeedbackExport.WrittenNote? {
        guard !note.isBlank else { return nil }
        return .init(text: note.text.trimmingCharacters(in: .whitespacesAndNewlines),
                     audioTimeSeconds: (note.audioTime * 1000).rounded() / 1000)
    }

    private static let writtenNotes = [
        "writtenNote is what the person typed about the whole image. A mark's note is what they typed about that spot.",
        "A typed note's audioTimeSeconds is how much had been recorded when it was last edited. If typed and spoken feedback disagree, the later one wins.",
        "Marks without audioTimeSeconds were made while the microphone was off. number is the mark's number in the app.",
    ]

    private static let batchNotes = [
        "Excluded images should be left out of the library, whatever other feedback they have.",
        "Approval overrides spoken feedback and marks without a note. If an approved image has typed notes, keep it and act on those notes.",
        "Audio time runs across the batch, excluding pauses. Navigation lists visits to this image.",
        "Each word belongs to the image selected at its midpoint. Marks use the image at mouse-down.",
        "Marks use coordinates from 0 to 1 relative to the oriented image, starting at top left.",
    ] + writtenNotes

    private static func imageNotes(takeCount: Int) -> [String] {
        [
            "audio*Seconds values are elapsed time in the feedback recording.",
            "The source is a static image; every source position is frame 1 at time zero.",
            "words time each spoken word in recording time. confidence, from 0 to 1, is the speech engine's certainty; treat low-confidence words, especially negations, as possibly misheard.",
            "Mark coordinates are normalized to the image: x and y run from 0 to 1 with the origin at the top left.",
            "Draw the marks directly on the original image (respecting its EXIF orientation). The videoprompt-feedback agent skill does this for you, if you have it.",
        ] + writtenNotes + (takeCount > 1
            ? ["The recording was paused and resumed. Audio times run across all \(takeCount) takes, excluding the pauses."] : [])
    }

    /// Writes a single image's feedback as one file next to it.
    @concurrent
    static func writeImage(_ snapshot: BatchSnapshot, mode: FeedbackFileWriter.Mode) async throws -> URL {
        let data = try Self(snapshot: snapshot).images[0].feedback.encoded()
        try Task.checkCancellation()
        let source = snapshot.images[0].url
        return try await FeedbackFileWriter.write(data, named: FeedbackExportBuilder.defaultFilename(for: source),
                                                  in: source.deletingLastPathComponent(), mode: mode)
    }

    /// Stage the files together so an interrupted export never looks like a finished batch.
    @concurrent
    static func write(_ snapshot: BatchSnapshot, in directory: URL) async throws -> URL {
        let export = try Self(snapshot: snapshot)
        let manager = FileManager.default
        let staging = directory.appending(path: ".\(UUID()).tmp", directoryHint: .isDirectory)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: staging) }
        let encoder = FeedbackExport.encoder()
        try encoder.encode(export).write(to: staging.appending(path: "Review.json"))
        for item in export.images {
            try Task.checkCancellation()
            try encoder.encode(item).write(to: staging.appending(component: item.feedbackFile))
        }
        var number = 1
        while true {
            try Task.checkCancellation()
            let name = number == 1 ? "Image Batch Feedback" : "Image Batch Feedback \(number)"
            let target = directory.appending(path: name, directoryHint: .isDirectory)
            do {
                try manager.moveItem(at: staging, to: target)
                return target
            } catch CocoaError.fileWriteFileExists {
                number += 1
            }
        }
    }
}

nonisolated extension BatchProgress.Take {
    /// Search the visit starts, treating a word exactly on a boundary as part of the new visit.
    private func visit(at time: Double) -> Int {
        var low = 0
        var high = visits.count
        while low + 1 < high {
            let mid = (low + high) / 2
            if visits[mid].time <= time { low = mid } else { high = mid }
        }
        return low
    }

    func split(_ segment: TranscribedSegment, offset: Double) -> [(image: Int, segment: TranscribedSegment, uncertain: Bool)] {
        guard !segment.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        // An engine can time the last word slightly past the audio. Keep it out of the next take.
        func shift(_ time: Double) -> Double { offset + min(time, duration ?? .infinity) }
        if segment.words.isEmpty {
            let i = visit(at: (segment.start + segment.end) / 2)
            let uncertain = visit(at: segment.start) != visit(at: segment.end.nextDown)
            return [(visits[i].image, TranscribedSegment(text: segment.text, start: shift(segment.start),
                                                          end: shift(segment.end)), uncertain)]
        }
        var groups: [(visit: Int, words: [TranscribedWord])] = []
        for var word in segment.words {
            let i = visit(at: (word.start + word.end) / 2)
            if groups.last?.visit != i { groups.append((i, [])) }
            word.start = shift(word.start)
            word.end = shift(word.end)
            groups[groups.count - 1].words.append(word)
        }
        return groups.compactMap { i, words in
            guard let first = words.first, let last = words.last else { return nil }
            let text = groups.count == 1 ? segment.text : words.map(\.text).joined(separator: " ")
            return (visits[i].image, TranscribedSegment(text: text, start: first.start, end: last.end, words: words), false)
        }
    }
}

nonisolated enum BatchError: LocalizedError {
    case pendingTranscription

    var errorDescription: String? { "Some recordings still need to be transcribed." }
}
